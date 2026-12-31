// SPDX-License-Identifier: GPL-3.0-or-later
// Local XDND media worker for a private Wine sandbox. No access outside it.
// premierenux_drop.so offers each drop on Premiere here. A file that needs
// an editing copy gets one from prepare_media.py, which runs only then, and
// the result goes to the same window and panel as a drop of its own.
//
//     premierenux-media PREMIERE_PID PREPARE_MEDIA_PY
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <xcb/xcb.h>
#include "copies.h"

enum { JOBS = 16, WORKERS = 3, TITLE = 512, PACKET = 131084 };

// The window as it was at the drop. A drag can outlive the preparation.
struct target {
    char title[TITLE];
    int width, height, x, y;
};

struct files { size_t count; char **path; };

struct job {
    xcb_window_t window;
    uint16_t x, y;
    struct target project;
    struct files files;
};

struct client {
    xcb_connection_t *conn;
    xcb_window_t root;
    xcb_atom_t pid, selection, aware, enter, position, drop, leave, status, finished, copy, uri, targets;
};

static uint32_t premiere;
static const char *script, *output;
static char index_path[PATH_MAX];

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static struct job jobs[JOBS];
static unsigned job_first, job_count;
static char (*known)[25]; // files that Premiere takes as they are
static size_t known_count;
static _Atomic xcb_window_t replaying;

static int64_t now_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static void sleep_ms(int ms)
{
    struct timespec t = {ms / 1000, ms % 1000 * 1000000L};
    nanosleep(&t, NULL);
}

static void status(const char *code)
{
    puts(code);
    const char *fifo = getenv("PRNUX_MEDIA_STATUS");
    int fd = fifo && *fifo ? open(fifo, O_WRONLY | O_NONBLOCK | O_CLOEXEC) : -1;
    if (fd < 0) return;
    if (dprintf(fd, "%s\n", code) < 0) perror(fifo);
    close(fd);
}

static void free_files(struct files *files)
{
    for (size_t i = 0; i < files->count; i++) free(files->path[i]);
    free(files->path);
    *files = (struct files){0};
}

// Files known to Premiere

static int is_known(const char *id)
{
    int found = 0;
    pthread_mutex_lock(&lock);
    for (size_t i = 0; i < known_count && !found; i++) found = !memcmp(known[i], id, 24);
    pthread_mutex_unlock(&lock);
    return found;
}

static void add_known(const char *id)
{
    pthread_mutex_lock(&lock);
    void *more = known_count % 256 ? known : reallocarray(known, known_count + 256, sizeof(*known));
    if (more) {
        known = more;
        memcpy(known[known_count], id, 24);
        known[known_count++][24] = 0;
    }
    pthread_mutex_unlock(&lock);
}

static void load_known(void)
{
    char line[64];
    FILE *f = fopen(index_path, "re");
    if (!f) return;
    while (fgets(line, sizeof(line), f)) if (strspn(line, "0123456789abcdef") == 24) add_known(line);
    fclose(f);
}

static void remember(const char *id)
{
    FILE *f = fopen(index_path, "ae");
    if (!f || fprintf(f, "%s\n", id) < 0) perror(index_path);
    if (f) fclose(f);
    add_known(id);
}

// Preparation: at most three converters, each asked for one file at a time

struct converter { pid_t pid; int fd; size_t file, used; char reply[PATH_MAX]; };

static int start_converter(struct converter *c)
{
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, pair)) return 0;
    c->pid = fork();
    if (!c->pid) {
        prctl(PR_SET_PDEATHSIG, SIGTERM);
        dup2(pair[1], 0);
        dup2(pair[1], 1);
        execlp("python3", "python3", "-I", script, "--serve", output, (char *)NULL);
        _exit(127);
    }
    close(pair[1]);
    c->fd = pair[0];
    if (c->pid > 0) return 1;
    close(pair[0]);
    return 0;
}

static void stop_converter(struct converter *c)
{
    close(c->fd);
    while (waitpid(c->pid, NULL, 0) < 0 && errno == EINTR) {}
    c->fd = -1;
}

static int ask(struct converter *c, const struct files *files, size_t file)
{
    const char *path = files->path[file];
    size_t left = strlen(path) + 1;
    c->file = file;
    c->used = 0;
    while (left) {
        ssize_t n = send(c->fd, path, left, MSG_NOSIGNAL);
        if (n <= 0) return 0;
        path += n;
        left -= n;
    }
    return 1;
}

// 1 with the answer (empty for a failure), 0 when more must come, -1 when the converter is gone.
static int answer(struct converter *c)
{
    ssize_t n = recv(c->fd, c->reply + c->used, sizeof(c->reply) - c->used, 0);
    if (n <= 0) return -1;
    c->used += n;
    if (!c->reply[c->used - 1]) return 1;
    return c->used == sizeof(c->reply) ? -1 : 0;
}

static size_t next_open(const struct files *files, char **ready, size_t next)
{
    while (next < files->count && ready[next]) next++;
    return next;
}

static void convert(const struct files *files, char **ready)
{
    static struct converter work[WORKERS];
    int started = 0, running;
    size_t next = next_open(files, ready, 0);
    while (started < WORKERS && next < files->count && start_converter(&work[started])) {
        ask(&work[started++], files, next); // poll reports a converter that is gone
        next = next_open(files, ready, next + 1);
    }
    running = started;
    while (running) {
        struct pollfd fds[WORKERS];
        for (int i = 0; i < started; i++) fds[i] = (struct pollfd){work[i].fd, POLLIN, 0};
        if (poll(fds, started, -1) < 0) continue;
        for (int i = 0; i < started; i++) {
            struct converter *c = &work[i];
            int got = c->fd >= 0 && fds[i].revents ? answer(c) : 0;
            if (!got) continue;
            if (got > 0) {
                if (c->reply[0]) ready[c->file] = strdup(c->reply);
                if (next < files->count && ask(c, files, next)) {
                    next = next_open(files, ready, next + 1);
                    continue;
                }
            }
            stop_converter(c);
            running--;
        }
    }
}

// The files to drop, in the order of the original drop.
static struct files prepare(const struct files *files)
{
    struct files result = {0};
    char **ready = calloc(files->count, sizeof(*ready));
    char (*ids)[25] = calloc(files->count, sizeof(*ids));
    result.path = calloc(files->count, sizeof(*result.path));
    if (ready && ids && result.path) {
        for (size_t i = 0; i < files->count; i++) {
            char copy[PATH_MAX];
            const char *path = files->path[i];
            enum copy_state state = identity(path, ids[i]) && is_known(ids[i]) ? COPY_SAME
                                                                              : find_copy(output, path, copy);
            if (state != COPY_UNKNOWN) ready[i] = strdup(state == COPY_SAME ? path : copy);
        }
        convert(files, ready);
        for (size_t i = 0; i < files->count; i++) {
            if (!ready[i]) {
                status("failed");
                continue;
            }
            if (*ids[i] && !strcmp(ready[i], files->path[i]) && !is_known(ids[i])) remember(ids[i]);
            result.path[result.count++] = ready[i];
        }
    }
    free(ready);
    free(ids);
    return result;
}

// X11

static xcb_atom_t atom(xcb_connection_t *conn, const char *name)
{
    xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(conn, xcb_intern_atom(conn, 0, strlen(name), name), NULL);
    xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;
    free(r);
    return a;
}

static int open_display(struct client *c)
{
    int screen;
    c->conn = xcb_connect(NULL, &screen);
    if (xcb_connection_has_error(c->conn)) return 0;
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(c->conn));
    while (it.rem && screen-- > 0) xcb_screen_next(&it);
    if (!it.rem) return 0;
    c->root = it.data->root;
    c->pid = atom(c->conn, "_NET_WM_PID");
    c->selection = atom(c->conn, "XdndSelection");
    c->aware = atom(c->conn, "XdndAware");
    c->enter = atom(c->conn, "XdndEnter");
    c->position = atom(c->conn, "XdndPosition");
    c->drop = atom(c->conn, "XdndDrop");
    c->leave = atom(c->conn, "XdndLeave");
    c->status = atom(c->conn, "XdndStatus");
    c->finished = atom(c->conn, "XdndFinished");
    c->copy = atom(c->conn, "XdndActionCopy");
    c->uri = atom(c->conn, "text/uri-list");
    c->targets = atom(c->conn, "TARGETS");
    return !xcb_connection_has_error(c->conn);
}

static xcb_get_property_reply_t *property(struct client *c, xcb_window_t w, xcb_atom_t name, xcb_atom_t type)
{
    return xcb_get_property_reply(c->conn, xcb_get_property(c->conn, 0, w, name, type, 0, TITLE / 4), NULL);
}

// Only the main window of this Premiere with a saved project.
static int read_target(struct client *c, xcb_window_t w, struct target *t)
{
    const char instance[] = "adobe premiere pro.exe", start[] = "Adobe Premiere - ";
    memset(t, 0, sizeof(*t));
    xcb_get_property_reply_t *pid = property(c, w, c->pid, XCB_ATOM_CARDINAL);
    xcb_get_property_reply_t *cls = property(c, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING);
    xcb_get_property_reply_t *name = property(c, w, XCB_ATOM_WM_NAME, XCB_ATOM_ANY);
    int ok = pid && pid->format == 32 && pid->value_len && !memcmp(xcb_get_property_value(pid), &premiere, 4) &&
             cls && cls->format == 8 && cls->value_len >= sizeof(instance) &&
             !strncasecmp(xcb_get_property_value(cls), instance, sizeof(instance)) && name && name->format == 8;
    if (ok) {
        int n = name->value_len < TITLE - 1 ? (int)name->value_len : TITLE - 1;
        memcpy(t->title, xcb_get_property_value(name), n);
        while (n && (t->title[n - 1] == ' ' || t->title[n - 1] == '*')) t->title[--n] = 0;
        ok = !strncmp(t->title, start, sizeof(start) - 1) && strcasestr(t->title, ".prproj");
    }
    free(pid);
    free(cls);
    free(name);
    if (!ok) return 0;
    xcb_get_geometry_cookie_t size = xcb_get_geometry(c->conn, w);
    xcb_translate_coordinates_cookie_t place = xcb_translate_coordinates(c->conn, w, c->root, 0, 0);
    xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(c->conn, size, NULL);
    xcb_translate_coordinates_reply_t *o = xcb_translate_coordinates_reply(c->conn, place, NULL);
    if (g && o) {
        t->width = g->width;
        t->height = g->height;
        t->x = o->dst_x;
        t->y = o->dst_y;
    } else ok = 0;
    free(g);
    free(o);
    return ok;
}

static xcb_window_t owner(struct client *c)
{
    xcb_get_selection_owner_reply_t *r = xcb_get_selection_owner_reply(c->conn,
        xcb_get_selection_owner(c->conn, c->selection), NULL);
    xcb_window_t w = r ? r->owner : XCB_NONE;
    free(r);
    return w;
}

static void message(struct client *c, xcb_window_t to, xcb_window_t from, xcb_atom_t type,
                    uint32_t a, uint32_t b, uint32_t d, uint32_t e)
{
    xcb_client_message_event_t event = {.response_type = XCB_CLIENT_MESSAGE, .format = 32, .window = to,
                                        .type = type, .data.data32 = {from, a, b, d, e}};
    xcb_send_event(c->conn, 0, to, XCB_EVENT_MASK_NO_EVENT, (const char *)&event);
    xcb_flush(c->conn);
}

static char *uri_list(const struct files *files, size_t *length)
{
    char *text = NULL;
    FILE *f = open_memstream(&text, length);
    if (!f) return NULL;
    for (size_t i = 0; i < files->count; i++) {
        fputs("file://", f);
        for (const unsigned char *p = (const unsigned char *)files->path[i]; *p; p++) {
            if ((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') || (*p >= '0' && *p <= '9') ||
                strchr("/_.-~", *p)) fputc(*p, f);
            else fprintf(f, "%%%02X", *p);
        }
        fputs("\r\n", f);
    }
    fclose(f);
    return text;
}

static void answer_request(struct client *c, const xcb_selection_request_event_t *e, const char *body, size_t length)
{
    xcb_atom_t prop = e->property ? e->property : e->target;
    if (e->target == c->uri)
        xcb_change_property(c->conn, XCB_PROP_MODE_REPLACE, e->requestor, prop, c->uri, 8, length, body);
    else if (e->target == c->targets)
        xcb_change_property(c->conn, XCB_PROP_MODE_REPLACE, e->requestor, prop, XCB_ATOM_ATOM, 32, 1, &c->uri);
    else prop = XCB_NONE;
    // XCB reads 32 bytes of the event, which is shorter.
    union { xcb_selection_notify_event_t event; char bytes[32]; } reply = {.bytes = {0}};
    reply.event = (xcb_selection_notify_event_t){.response_type = XCB_SELECTION_NOTIFY, .time = e->time,
        .requestor = e->requestor, .selection = e->selection, .target = e->target, .property = prop};
    xcb_send_event(c->conn, 0, e->requestor, XCB_EVENT_MASK_NO_EVENT, reply.bytes);
    xcb_flush(c->conn);
}

// The next event before the deadline, or NULL.
static xcb_generic_event_t *next_event(struct client *c, int64_t end)
{
    struct pollfd fd = {xcb_get_file_descriptor(c->conn), POLLIN, 0};
    for (;;) {
        xcb_generic_event_t *event = xcb_poll_for_event(c->conn);
        int64_t left = end - now_ms();
        if (event || left <= 0 || xcb_connection_has_error(c->conn)) return event;
        poll(&fd, 1, left);
    }
}

static int converse(struct client *c, xcb_window_t w, const struct job *job, const char *body, size_t length)
{
    const uint32_t to = job->window, x = job->x, y = job->y, version = 5;
    xcb_change_property(c->conn, XCB_PROP_MODE_REPLACE, w, c->aware, XCB_ATOM_ATOM, 32, 1, &version);
    xcb_set_selection_owner(c->conn, w, c->selection, XCB_CURRENT_TIME);
    if (owner(c) != w) return 0;
    message(c, to, w, c->enter, version << 24, c->uri, 0, 0);
    message(c, to, w, c->position, 0, x << 16 | y, 0, c->copy);
    int sent = 0, moves = 0;
    int64_t end = now_ms() + 5000;
    xcb_generic_event_t *event;
    while ((event = next_event(c, end))) {
        int type = event->response_type & 127, accepted = 0;
        xcb_atom_t kind = XCB_ATOM_NONE;
        if (type == XCB_SELECTION_REQUEST) {
            const xcb_selection_request_event_t *request = (void *)event;
            if (request->selection == c->selection) answer_request(c, request, body, length);
        } else if (type == XCB_CLIENT_MESSAGE) {
            const xcb_client_message_event_t *reply = (void *)event;
            if (reply->format == 32 && reply->data.data32[0] == to) kind = reply->type;
            accepted = reply->data.data32[1] & 1;
        }
        free(event);
        if (!kind) continue;
        if (kind == c->finished) return accepted;
        if (kind != c->status || sent) continue;
        // Wine can reject the first position while it fetches the URIs.
        // A retry nudges the pointer one pixel. Always return to the original
        // position before dropping so the timeline insertion point stays exact.
        if (owner(c) != w || (!accepted && moves == 2)) {
            message(c, to, w, c->leave, 0, 0, 0, 0);
            return 0;
        }
        if (accepted && moves != 1) {
            message(c, to, w, c->drop, 0, XCB_CURRENT_TIME, 0, 0);
            sent = 1;
        } else {
            moves++;
            if (!accepted) sleep_ms(moves == 1 ? 10 : 40);
            message(c, to, w, c->position, 0, (x + moves % 2) << 16 | y, 0, c->copy);
        }
    }
    return sent;
}

// Offer the prepared files to the same window and panel, as a copy only.
static int deliver(struct client *c, const struct job *job, const struct files *files)
{
    struct target now;
    int64_t end = now_ms() + 1500;
    while (owner(c)) {
        if (now_ms() >= end) return 0;
        sleep_ms(10);
    }
    xcb_get_input_focus_reply_t *focus = xcb_get_input_focus_reply(c->conn, xcb_get_input_focus(c->conn), NULL);
    int same = focus && focus->focus == job->window && read_target(c, job->window, &now) &&
               !memcmp(&now, &job->project, sizeof(now));
    free(focus);
    if (!same) return 0;
    size_t length;
    char *body = uri_list(files, &length);
    if (!body) return 0;
    xcb_window_t w = xcb_generate_id(c->conn);
    replaying = w;
    xcb_create_window(c->conn, XCB_COPY_FROM_PARENT, w, c->root, 0, 0, 1, 1, 0, XCB_WINDOW_CLASS_INPUT_OUTPUT,
                      XCB_COPY_FROM_PARENT, 0, NULL);
    int done = converse(c, w, job, body, length);
    replaying = XCB_NONE;
    xcb_destroy_window(c->conn, w);
    xcb_flush(c->conn);
    free(body);
    return done;
}

static void *worker(void *arg)
{
    struct client client = {0};
    (void)arg;
    // Lower conversion priority without changing Premiere's scheduling. On
    // Linux this is the nice value of this thread and of what it starts.
    setpriority(PRIO_PROCESS, 0, getpriority(PRIO_PROCESS, 0) + 8);
    if (!open_display(&client)) {
        fputs("media: no X display\n", stderr);
        exit(1);
    }
    for (;;) {
        pthread_mutex_lock(&lock);
        while (!job_count) pthread_cond_wait(&wake, &lock);
        struct job job = jobs[job_first];
        job_first = (job_first + 1) % JOBS;
        job_count--;
        pthread_mutex_unlock(&lock);
        struct files ready = prepare(&job.files);
        if (ready.count) status(deliver(&client, &job, &ready) ? "delivered" : "ready");
        if (xcb_connection_has_error(client.conn)) exit(1);
        free_files(&ready);
        free_files(&job.files);
    }
    return NULL;
}

// Requests of premierenux_drop.so

// UTF-16 as UTF-8 with / for \. Returns 0 for a broken or long name.
static int utf8(const uint16_t *name, size_t length, char text[PATH_MAX])
{
    size_t n = 0;
    for (size_t i = 0; i < length; i++) {
        uint32_t c = name[i];
        if (c >= 0xd800 && c < 0xe000) {
            if (c >= 0xdc00 || i + 1 == length || name[i + 1] < 0xdc00 || name[i + 1] >= 0xe000) return 0;
            c = 0x10000 + ((c - 0xd800) << 10) + (name[++i] - 0xdc00);
        }
        if (n + 5 > PATH_MAX) return 0;
        if (c == '\\') c = '/';
        if (c < 0x80) {
            text[n++] = (char)c;
            continue;
        }
        int more = c < 0x800 ? 1 : c < 0x10000 ? 2 : 3;
        text[n++] = (char)((0xff00 >> (more + 1) & 0xff) | c >> 6 * more);
        while (more--) text[n++] = (char)(0x80 | (c >> 6 * more & 0x3f));
    }
    text[n] = 0;
    return 1;
}

// C:\a\b as a Linux path. Returns NULL for anything but a path below a drive.
static char *unix_path(const uint16_t *name, size_t length)
{
    char text[PATH_MAX], drive[PATH_MAX], base[PATH_MAX], path[2 * PATH_MAX], *save;
    const char *prefix = getenv("WINEPREFIX");
    if (!prefix || length < 4 || name[1] != ':' || name[2] != '\\' || !utf8(name, length, text)) return NULL;
    int letter = text[0] | 32;
    if (letter < 'a' || letter > 'z' || text[3] == '/' ||
        snprintf(drive, sizeof(drive), "%s/dosdevices/%c:", prefix, letter) >= (int)sizeof(drive) ||
        !realpath(drive, base)) return NULL;
    size_t used = strcmp(base, "/") ? strlen(base) : 0;
    memcpy(path, base, used);
    for (char *part = strtok_r(text + 3, "/", &save); part; part = strtok_r(NULL, "/", &save)) {
        if (!strcmp(part, "..")) return NULL;
        if (strcmp(part, ".")) used += sprintf(path + used, "/%s", part);
    }
    path[used] = 0;
    return used && used < PATH_MAX ? strdup(path) : NULL;
}

// The media files of a request; none when a name is something else.
static struct files read_names(const uint16_t *names, size_t length)
{
    struct files files = {0};
    while (length && !names[length - 1]) length--;
    size_t count = 1;
    for (size_t i = 0; i < length; i++) count += !names[i];
    if (!length || !(files.path = calloc(count, sizeof(*files.path)))) return files;
    for (size_t start = 0, i = 0; i <= length; i++) {
        if (i < length && names[i]) continue;
        char *path = unix_path(names + start, i - start);
        const char *ext = path ? extension(path) : NULL;
        if (path) files.path[files.count++] = path;
        if (!ext || !contains(kinds, ext)) {
            free_files(&files);
            return files;
        }
        start = i + 1;
    }
    return files;
}

static int needs_no_copy(const struct files *files)
{
    if (files->count > 256) return 0;
    for (size_t i = 0; i < files->count; i++) {
        char id[25];
        if (contains(pictures, extension(files->path[i])) && strlen(files->path[i]) < 248) continue;
        if (!identity(files->path[i], id) || !is_known(id)) return 0;
    }
    return 1;
}

static int all_there(const struct files *files)
{
    struct stat st;
    for (size_t i = 0; i < files->count; i++) if (stat(files->path[i], &st)) return 0;
    return files->count > 0;
}

static void handle(int peer, struct client *client)
{
    static _Alignas(uint32_t) unsigned char packet[PACKET];
    struct timeval limit = {.tv_usec = 250000};
    struct job job = {0};
    uint32_t head[3];
    char reply = 0;
    setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
    ssize_t size = recv(peer, packet, sizeof(packet), 0);
    if (size < (ssize_t)sizeof(head)) return;
    memcpy(head, packet, sizeof(head));
    pthread_mutex_lock(&lock);
    int full = job_count == JOBS;
    pthread_mutex_unlock(&lock);
    if (full || (head[1] && head[1] == replaying)) return;
    job.window = head[0];
    job.x = head[2] & 0xffff;
    job.y = head[2] >> 16;
    job.files = read_names((const uint16_t *)(packet + sizeof(head)), (size - sizeof(head)) / 2);
    if (all_there(&job.files) && !needs_no_copy(&job.files) && read_target(client, job.window, &job.project) &&
        send(peer, "Q", 1, MSG_NOSIGNAL) == 1 && recv(peer, &reply, 1, 0) == 1 && reply == 'Y') {
        status("preparing");
        // Only this thread adds jobs, so the queue still has room.
        pthread_mutex_lock(&lock);
        jobs[(job_first + job_count++) % JOBS] = job;
        pthread_cond_signal(&wake);
        pthread_mutex_unlock(&lock);
    } else free_files(&job.files);
}

int main(int argc, char **argv)
{
    const char *path = getenv("PRNUX_MEDIA_SOCKET"), *home = getenv("PRNUX_HOME");
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    struct client client = {0};
    pthread_t thread;
    output = getenv("PRNUX_MEDIA_OUTPUT");
    if (argc != 3 || !path || !home || !output || *output != '/' || strlen(path) >= sizeof(address.sun_path) ||
        snprintf(index_path, sizeof(index_path), "%s/native-media", home) >= (int)sizeof(index_path)) return 2;
    premiere = strtoul(argv[1], NULL, 10);
    script = argv[2];
    strcpy(address.sun_path, path);
    setvbuf(stdout, NULL, _IOLBF, 0);
    load_known();
    int server = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (server < 0 || bind(server, (struct sockaddr *)&address, sizeof(address)) || listen(server, 8)) {
        perror(path);
        return 1;
    }
    if (!open_display(&client) || pthread_create(&thread, NULL, worker, NULL)) {
        fputs("media: no X display\n", stderr);
        return 1;
    }
    while (!xcb_connection_has_error(client.conn)) {
        int peer = accept4(server, NULL, NULL, SOCK_CLOEXEC);
        if (peer < 0) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            break;
        }
        handle(peer, &client);
        close(peer);
    }
    return 1;
}
