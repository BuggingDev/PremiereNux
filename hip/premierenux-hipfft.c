// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2027 PremiereNux contributors
//
// hipfft.dll for Wine: the three hipFFT calls of Boris FX Sapphire, on the Linux hipFFT library.
// Sapphire makes and destroys a plan for every transform, several hundred in one S_Convolve frame. A plan takes about
// 50 ms here and its transform far less than 1 ms, so a destroyed plan waits here for the next one of its size.
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

#define WIN __attribute__((ms_abi))
#define HIPFFT_SETUP_FAILED 7
static int (*plan2d)(void **, int, int, int), (*exec_c2c)(void *, void *, void *, int), (*destroy)(void *);

// Idle plans hold GPU memory for their work buffers: at most this many plans, and points (8 bytes each) in all of them
#define IDLE_PLANS 32
#define IDLE_POINTS (32L << 20)

struct plan {
    struct plan *next;
    void *handle;
    int nx, ny, type, busy;
};
static struct plan *plans;  // the last used one first
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void to_front(struct plan **at) {
    struct plan *p = *at;
    *at = p->next;
    p->next = plans;
    plans = p;
}

int WIN w_hipfftPlan2d(void **plan, int nx, int ny, int type) {
    if (!plan2d || !exec_c2c || !destroy)
        return HIPFFT_SETUP_FAILED;
    pthread_mutex_lock(&lock);
    for (struct plan **at = &plans; *at; at = &(*at)->next) {
        struct plan *p = *at;
        if (p->busy || p->nx != nx || p->ny != ny || p->type != type)
            continue;
        p->busy = 1;
        *plan = p->handle;
        to_front(at);
        pthread_mutex_unlock(&lock);
        return 0;
    }
    pthread_mutex_unlock(&lock);
    int result = plan2d(plan, nx, ny, type);
    struct plan *p = result ? NULL : malloc(sizeof *p);
    if (p) {  // a plan without an entry is destroyed for real
        pthread_mutex_lock(&lock);
        *p = (struct plan){plans, *plan, nx, ny, type, 1};
        plans = p;
        pthread_mutex_unlock(&lock);
    }
    return result;
}

int WIN w_hipfftExecC2C(void *plan, void *in, void *out, int direction) {
    return exec_c2c ? exec_c2c(plan, in, out, direction) : HIPFFT_SETUP_FAILED;
}

int WIN w_hipfftDestroy(void *plan) {
    if (!destroy)
        return HIPFFT_SETUP_FAILED;
    struct plan **at, *old = NULL;
    long points = 0;
    int count = 0;
    pthread_mutex_lock(&lock);
    for (at = &plans; *at && (*at)->handle != plan; at = &(*at)->next) {}
    if (!*at) {
        pthread_mutex_unlock(&lock);
        return destroy(plan);
    }
    (*at)->busy = 0;
    to_front(at);
    for (at = &plans; *at;) {
        struct plan *p = *at;
        if (!p->busy && (++count > IDLE_PLANS || (points += (long)p->nx * p->ny) > IDLE_POINTS)) {
            *at = p->next;
            p->next = old;
            old = p;
        } else {
            at = &p->next;
        }
    }
    pthread_mutex_unlock(&lock);
    while (old) {
        struct plan *p = old;
        old = p->next;
        destroy(p->handle);
        free(p);
    }
    return 0;
}

int WIN DllMain(void *module, unsigned why, void *reserved) {
    (void)module;
    (void)reserved;
    if (why != 1)
        return 1;
    void *lib = dlopen("libhipfft.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!lib)
        lib = dlopen("/opt/rocm/lib/libhipfft.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        fprintf(stderr, "premierenux-hip: no Linux hipFFT: %s\n", dlerror());
        return 1;
    }
    plan2d = (__typeof__(plan2d))dlsym(lib, "hipfftPlan2d");
    exec_c2c = (__typeof__(exec_c2c))dlsym(lib, "hipfftExecC2C");
    destroy = (__typeof__(destroy))dlsym(lib, "hipfftDestroy");
    return 1;
}
