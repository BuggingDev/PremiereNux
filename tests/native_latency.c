// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise worker handoff without changing priorities on the build machine.
#define _GNU_SOURCE
#include <assert.h>
#include <sched.h>
#include <sys/resource.h>
static int priorities[8], policies[8];
static int policy(int tid) { return policies[tid]; }
static int priority(int tid) { return priorities[tid]; }
static int change(int tid, int value) { priorities[tid] = value; return 0; }
#define sched_getscheduler(tid) policy(tid)
#define getpriority(which, tid) priority(tid)
#define setpriority(which, tid, value) change(tid, value)
#include <unistd.h>
static long no_syscall(long op, ...) { (void)op; return -1L; }
#define syscall no_syscall
#define main latency_main
#include "../latency/latency.c"
#undef main

int main(void)
{
    int active;
    struct task tasks[] = {
        {.tid = 1, .name = "Adobe Premiere"},
        {.tid = 2, .name = "ML::PlayModuleT"},
        {.tid = 3, .name = "ML::PlayModuleT"},
        {.tid = 4, .name = "DispatchQueueWi"},
        {.tid = 5, .name = "wine_threadpool"},
        {.tid = 6, .name = "Display Thread"},
        {.tid = 7, .name = "prnux-video"}
    };
    struct snapshot s = {.tasks = tasks, .count = 6};
    policies[6] = SCHED_FIFO;
    assert(prioritize(&s, 1, 0, 1, &active) == 2 && !active);
    assert(priorities[1] == -5 && priorities[2] == -6 && priorities[3] == 0);
    s.count++;
    assert(prioritize(&s, 1, 2, 1, &active) == 2 && active);
    assert(priorities[1] == -9 && priorities[2] == -11 && priorities[3] == 0);
    assert(priorities[4] == -9 && priorities[5] == -9 && priorities[6] == 0 && priorities[7] == -11);
    priorities[4] = -6;
    s.count--;
    assert(prioritize(&s, 1, 2, 1, &active) == 2 && !active);
    assert(priorities[1] == -5 && priorities[2] == -6 && priorities[3] == 0);
    assert(priorities[4] == -6 && priorities[5] == 0);
    memmove(tasks + 1, tasks + 2, (s.count - 2) * sizeof(*tasks));
    s.count--;
    assert(prioritize(&s, 1, 2, 1, &active) == 3 && !active);
    assert(priorities[3] == -6);
    return 0;
}
