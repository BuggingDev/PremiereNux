// SPDX-License-Identifier: GPL-3.0-or-later
// Run outside Wine. The same process holds the idle-state request and watches Premiere.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <limits.h>
#include <poll.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t stopping;

static void stop(int sig)
{
    (void)sig;
    stopping = 1;
}

static int number(const char *s)
{
    char *end;
    errno = 0;
    long value = strtol(s, &end, 10);
    return (*s >= '0' && *s <= '9' && !*end && !errno && value <= INT_MAX) ? (int)value : -1;
}

static int64_t now_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static int request_idle(int32_t us)
{
    const char *dev = "/dev/cpu_dma_latency";
    int fd = open(dev, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        int error = errno;
        struct stat st;
        fprintf(stderr, "cpu: %s: %s, the CPUs keep their deep idle states", dev, strerror(error));
        if (error == EACCES && !stat(dev, &st) && st.st_gid && (st.st_mode & S_IWGRP)) {
            struct group *group = getgrgid(st.st_gid);
            if (group) fprintf(stderr, " (the group %s may write it)", group->gr_name);
        }
        fputc('\n', stderr);
        return -1;
    }
    if (write(fd, &us, sizeof(us)) != sizeof(us)) {
        fprintf(stderr, "cpu: cannot request %d us on %s\n", us, dev);
        close(fd);
        return -1;
    }
    fprintf(stderr, "cpu: idle states that wake up in more than %d us are off while Premiere runs (%s)\n", us, dev);
    return fd;
}

// Linux sched_attr v1. Use the syscalls on older libc versions too.
struct attrs {
    uint32_t size, policy;
    uint64_t flags;
    int32_t nice;
    uint32_t priority;
    uint64_t runtime, deadline, period;
    uint32_t util_min, util_max;
};

static int read_attrs(int tid, struct attrs *a)
{
    memset(a, 0, sizeof(*a));
    return syscall(SYS_sched_getattr, tid, a, sizeof(*a), 0) == 0;
}

static void set_hints(int tid, int util)
{
    struct attrs a;
    if (!read_attrs(tid, &a) || a.policy != SCHED_OTHER || a.size != sizeof(a)) return;
    // KEEP_POLICY and UTIL_CLAMP_MIN preserve policy and the utilization ceiling.
    a.flags |= 0x08 | 0x20;
    a.runtime = 500000;
    a.util_min = util;
    if (syscall(SYS_sched_setattr, tid, &a, 0) && errno == EINVAL) {
        // A kernel built without utilization clamps may still support the slice.
        a.flags &= ~0x20ULL;
        syscall(SYS_sched_setattr, tid, &a, 0);
    }
}

struct rule { const char *name; int nice, util; };
static const struct rule main_rule = {"Adobe Premiere", -5, 640};
static const struct rule rules[] = {
    {"ML::PlayModuleT", -6, 768}, {"Display Thread", -7, 768}, {"AR::AudioPrefet", -6, 512},
    {"AsyncDisplaySur", -7, 512}, {"dxvk-cs", -6, 768}, {"dxvk-submit", -7, 512},
    {"dxvk-queue", -7, 512}, {"vkd3d_queue", -7, 512}, {"vkd3d_fence", -7, 512},
    {"radv_queue", -7, 512}, {"gdiplus_flush", -7, 512}, {"audio_client_ti", -11, 512}, {"audio_client_ma", -11, 512},
    {"winmm_devices", -11, 512}, {NULL, 0, 0}
};

static const struct rule *lookup(const char *name)
{
    for (const struct rule *r = rules; r->name; r++)
        if (!strcmp(name, r->name)) return r;
    return NULL;
}

struct task {
    int tid;
    int64_t born;
    char name[17];
    const struct rule *hint;
    int previous, boost;
};

static int read_line(int dir, const char *path, char *buf, size_t len)
{
    int fd = openat(dir, path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    ssize_t n = read(fd, buf, len - 1);
    close(fd);
    if (n <= 0) return 0;
    buf[n] = 0;
    buf[strcspn(buf, "\n")] = 0;
    return 1;
}

static int task_name(int proc, int tid, char *buf)
{
    char path[48];
    snprintf(path, sizeof(path), "task/%d/comm", tid);
    if (!read_line(proc, path, buf, sizeof(((struct task *)0)->name))) return 0;
    // The kernel truncates "Adobe Premiere Pro.exe" immediately after a space.
    size_t n = strlen(buf);
    while (n && buf[n - 1] == ' ') buf[--n] = 0;
    return 1;
}

static void apply_rule(struct task *t, const struct rule *rule)
{
    if (sched_getscheduler(t->tid) != SCHED_OTHER) return;
    if (!t->hint) set_hints(t->tid, rule->util);
    errno = 0;
    int current = getpriority(PRIO_PROCESS, t->tid);
    if (errno) return;
    if (current > rule->nice && !setpriority(PRIO_PROCESS, t->tid, rule->nice)) current = rule->nice;
    if (!t->hint) {
        struct attrs a;
        read_attrs(t->tid, &a);
        printf("%d %s: nice %d, slice %llu ns, util_min %u\n", t->tid, t->name, current,
               (unsigned long long)a.runtime, a.util_min);
        t->hint = rule;
    }
}

// Temporary NVDEC priorities belong to the current worker lifetime. Respect
// priority changes made independently while the worker was running.
static void video_priority(struct task *t, int target)
{
    if (!target && !t->boost) return;
    if (sched_getscheduler(t->tid) != SCHED_OTHER) return;
    errno = 0;
    int current = getpriority(PRIO_PROCESS, t->tid);
    if (errno) return;
    if (!target) {
        if (current == t->boost) setpriority(PRIO_PROCESS, t->tid, t->previous);
        t->boost = 0;
    } else if (current > target && !setpriority(PRIO_PROCESS, t->tid, target)) {
        if (!t->boost) t->previous = current;
        t->boost = target;
    }
}

static int video_target(const struct task *t)
{
    if (!strcmp(t->name, "DispatchQueueWi") || !strcmp(t->name, "wine_threadpool") ||
        t->hint == &main_rule) return -9;
    if (t->hint || !strcmp(t->name, "prnux-video")) return -11;
    return 0;
}

// Restrict wineserver discovery to this launcher's systemd scope and prefix.
// Keep the proc directory open so PID reuse cannot redirect later checks.
static int same_prefix(int dir, const char *prefix)
{
    int fd = openat(dir, "environ", O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    FILE *f = fdopen(fd, "r");
    if (!f) { close(fd); return 0; }
    size_t size = 0;
    char *var = NULL;
    int found = 0;
    while (getdelim(&var, &size, 0, f) > 0) {
        if (!strncmp(var, "WINEPREFIX=", 11)) {
            found = !strcmp(var + 11, prefix);
            break;
        }
    }
    free(var);
    fclose(f);
    return found;
}

// Match pgrep -f across argument boundaries, including paths with spaces.
// Only inspect the environment after matching the requested command line.
static int editor_command(int dir, const char *name)
{
    int fd = openat(dir, "cmdline", O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    const size_t length = strlen(name);
    char buf[4096];
    size_t keep = 0;
    ssize_t n;
    int match = 0;
    while ((n = read(fd, buf + keep, sizeof(buf) - keep)) > 0) {
        size_t size = keep + n;
        for (size_t i = keep; i < size; i++) if (!buf[i]) buf[i] = ' ';
        if (memmem(buf, size, name, length)) { match = 1; break; }
        keep = size < length ? size : length - 1;
        memmove(buf, buf + size - keep, keep);
    }
    close(fd);
    return match;
}

// Wine's Adobe relaunch helper can outlive the editor with the editor path
// in its arguments. Exclude only a confirmed helper, never a mapped editor.
static int relauncher(int dir, const char *name)
{
    int fd = openat(dir, "maps", O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    FILE *f = fdopen(fd, "r");
    if (!f) { close(fd); return 0; }
    size_t size = 0;
    char *line = NULL;
    int helper = 0;
    while (getline(&line, &size, f) > 0) {
        char *file = strrchr(line, '/');
        if (!file) continue;
        file++;
        file[strcspn(file, "\n")] = 0;
        if (!strcasecmp(file, name)) { helper = 0; break; }
        if (!strcasecmp(file, "dvaapprelauncher.exe")) helper = 1;
    }
    int skip = helper && feof(f);
    free(line);
    fclose(f);
    return skip;
}

static int prefix_pids(const char *name)
{
    const char *prefix = getenv("WINEPREFIX");
    if (!prefix || !*prefix) return 2;
    DIR *proc = opendir("/proc");
    if (!proc) return 2;
    struct dirent *entry;
    uid_t uid = geteuid();
    pid_t self = getpid();
    while ((entry = readdir(proc))) {
        int pid = number(entry->d_name);
        if (pid <= 0 || pid == self) continue;
        struct stat st;
        if (fstatat(dirfd(proc), entry->d_name, &st, 0) || st.st_uid != uid) continue;
        int dir = openat(dirfd(proc), entry->d_name, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (dir < 0) continue;
        if (!fstat(dir, &st) && st.st_uid == uid && (!name || editor_command(dir, name)) &&
            same_prefix(dir, prefix) && (!name || !relauncher(dir, name))) printf("%d\n", pid);
        close(dir);
    }
    closedir(proc);
    return 0;
}

static int find_server(int proc, struct task *server)
{
    const char *prefix = getenv("WINEPREFIX");
    char group[PATH_MAX], path[PATH_MAX + 32];
    if (!prefix || !*prefix || !read_line(proc, "cgroup", group, sizeof(group)) ||
        strncmp(group, "0::/", 4) || strstr(group, "/../") ||
        strncmp(strrchr(group, '/') + 1, "premierenux-", 12)) return -1;
    snprintf(path, sizeof(path), "/sys/fs/cgroup%s/cgroup.procs", group + 3);
    FILE *members = fopen(path, "r");
    if (!members) return -1;
    int pid, dir = -1;
    while (fscanf(members, "%d", &pid) == 1) {
        snprintf(path, sizeof(path), "/proc/%d", pid);
        dir = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (dir < 0) continue;
        if (read_line(dir, "comm", server->name, sizeof(server->name)) &&
            !strcmp(server->name, "wineserver") && same_prefix(dir, prefix)) {
            server->tid = pid;
            break;
        }
        close(dir);
        dir = -1;
    }
    fclose(members);
    return dir;
}

struct snapshot {
    struct task *tasks;
    size_t count, capacity;
};

static int compare_tid(const void *a, const void *b)
{
    const struct task *x = a, *y = b;
    return (x->tid > y->tid) - (x->tid < y->tid);
}

static struct task *find_task(struct snapshot *s, int tid)
{
    struct task key = {.tid = tid};
    return s->count ? bsearch(&key, s->tasks, s->count, sizeof(key), compare_tid) : NULL;
}

static int scan(int proc, struct snapshot *last, struct snapshot *next, int64_t now, int refresh)
{
    int fd = openat(proc, "task", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return 0;
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); return 0; }
    next->count = 0;
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        int tid = number(entry->d_name);
        if (tid <= 0) continue;
        if (next->count == next->capacity) {
            size_t capacity = next->capacity ? 2 * next->capacity : 128;
            struct task *tasks = reallocarray(next->tasks, capacity, sizeof(*tasks));
            if (!tasks) { closedir(dir); return 0; }
            next->tasks = tasks;
            next->capacity = capacity;
        }
        struct task *old = find_task(last, tid);
        struct task *t = &next->tasks[next->count];
        *t = old ? *old : (struct task){.tid = tid, .born = now};
        // Programs may name a thread after starting it. Always verify names
        // for threads we are about to prioritize, including mature workers.
        if (refresh || now - t->born <= 10000 || t->hint || t->boost || video_target(t) ||
            !strcmp(t->name, rules[0].name)) {
            if (!task_name(proc, tid, t->name)) continue;
            if (old && strcmp(old->name, t->name)) {
                t->hint = NULL;
                t->boost = 0;
            }
        }
        next->count++;
    }
    closedir(dir);
    if (next->count) qsort(next->tasks, next->count, sizeof(*next->tasks), compare_tid);
    return 1;
}

static int prioritize(struct snapshot *s, int pid, int playback, int nvdec, int *active)
{
    struct task *previous = find_task(s, playback);
    if (!previous || strcmp(previous->name, rules[0].name)) playback = 0;
    *active = 0;
    for (size_t i = 0; i < s->count; i++) {
        struct task *t = &s->tasks[i];
        const struct rule *rule = t->tid == pid ? &main_rule : lookup(t->name);
        // Premiere effects inherit the playback thread's name. Keep just one.
        if (rule == rules && playback && playback != t->tid) continue;
        if (rule) apply_rule(t, rule);
        if (t->hint == rules) playback = t->tid;
        if (!strcmp(t->name, "prnux-video")) *active = 1;
    }
    if (nvdec) {
        for (size_t i = 0; i < s->count; i++) {
            struct task *t = &s->tasks[i];
            video_priority(t, *active ? video_target(t) : 0);
        }
    }
    return playback;
}

static int watch(int pid, int hints, int us, int ae)
{
    char path[48], name[32];
    snprintf(path, sizeof(path), "/proc/%d", pid);
    int proc = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (proc < 0) return 0;
    struct pollfd lifetime = {.fd = -1, .events = POLLIN};
#ifdef SYS_pidfd_open
    lifetime.fd = syscall(SYS_pidfd_open, pid, 0);
#endif
    int idle = us >= 0 ? request_idle(us) : -1;
    int nvdec = !ae && getenv("PRNUX_NVDEC") && !strcmp(getenv("PRNUX_NVDEC"), "1");
    struct snapshot last = {0}, next = {0};
    struct task server = {0};
    int server_dir = -1, checked = 0, playback = 0;
    int64_t start = now_ms(), refresh = start;
    while (!stopping && (hints || idle >= 0)) {
        int delay = lifetime.fd >= 0 ? -1 : 2000;
        if (!read_line(proc, "comm", name, sizeof(name))) break;
        if (hints) {
            int64_t now = now_ms();
            delay = 200;
            // Only the editor spawned by this launcher can receive scheduling hints.
            // Premiere-specific decode and server adjustments stay off in AE.
            if (ae ? !strcasecmp(name, "AfterFX.exe") : !strncmp(name, "Adobe Premiere", 14)) {
                int active;
                if (!scan(proc, &last, &next, now, now >= refresh)) break;
                if (now >= refresh) refresh = now + 3000;
                playback = prioritize(&next, pid, playback, nvdec, &active);
                struct snapshot tmp = last;
                last = next;
                next = tmp;
                if (nvdec && !checked && now - start >= 5000) {
                    server_dir = find_server(proc, &server);
                    checked = 1;
                }
                if (server_dir >= 0 && (active || server.boost) &&
                    read_line(server_dir, "comm", name, sizeof(name)) && !strcmp(name, "wineserver"))
                    video_priority(&server, active ? -10 : 0);
                if (!nvdec && now - start >= 6000) delay = now - start < 30000 ? 1000 : 3000;
            }
        }
        if (stopping || poll(&lifetime, 1, delay) != 0) break;
    }
    for (size_t i = 0; i < last.count; i++) {
        struct task *t = &last.tasks[i];
        if (t->boost && task_name(proc, t->tid, name) && !strcmp(t->name, name)) video_priority(t, 0);
    }
    if (server_dir >= 0) {
        if (read_line(server_dir, "comm", name, sizeof(name)) && !strcmp(name, "wineserver"))
            video_priority(&server, 0);
        close(server_dir);
    }
    free(last.tasks);
    free(next.tasks);
    if (idle >= 0) close(idle);
    if (lifetime.fd >= 0) close(lifetime.fd);
    close(proc);
    return 0;
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "premiere-pids")) return prefix_pids("Adobe Premiere Pro.exe");
    if (argc == 2 && !strcmp(argv[1], "afterfx-pids")) return prefix_pids("AfterFX.exe");
    if (argc == 2 && !strcmp(argv[1], "prefix-pids")) return prefix_pids(NULL);
    if (argc == 2 && !strcmp(argv[1], "probe")) {
        set_hints(0, 512);
        struct attrs a;
        if (!read_attrs(0, &a)) return 1;
        printf("%llu %u\n", (unsigned long long)a.runtime, a.util_min);
        return 0;
    }
    if (argc < 4) return 2;
    int value = number(argv[2]);
    if (!strcmp(argv[1], "timer")) {
        if (value > 0 && prctl(PR_SET_TIMERSLACK, (unsigned long)value, 0L, 0L, 0L))
            perror("PR_SET_TIMERSLACK");
        execvp(argv[3], argv + 3);
        perror(argv[3]);
        return 1;
    }
    int ae = !strcmp(argv[1], "watch-ae");
    int hints = ae || !strcmp(argv[1], "watch");
    if ((!hints && strcmp(argv[1], "hold")) || value <= 0 || argc != 4) return 2;
    pid_t parent = getppid();
    if (hints) {
        signal(SIGTERM, stop);
        signal(SIGINT, stop);
    }
    if (prctl(PR_SET_PDEATHSIG, SIGTERM) == 0 && getppid() != parent) return 0;
    setvbuf(stdout, NULL, _IOLBF, 0);
    return watch(value, hints, ae ? -1 : number(argv[3]), ae);
}
