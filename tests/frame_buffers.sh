#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Checks frame-buffers/premierenux_frames.so without a GPU: stand-ins for libcuda.so.1 and the
# bridge (nvcuda.dll), and for libEGL and the part of Wine that asks it for OpenGL functions (win32u.so).
set -eu
cd "$(dirname "$0")/.."
CC=${CC:-cc}
command -v "$CC" > /dev/null || { echo "frame_buffers: skipped (no C compiler)"; exit 0; }
t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
CC=$CC bash frame-buffers/build.sh "$t/premierenux_frames.so" > /dev/null
cat > "$t/cuda.c" <<'E'
#include <stdlib.h>
int allocs, frees, syncs, waits, records, fail, busy; void *context = (void *)16;
int cuMemHostAlloc(void **p, size_t n, unsigned f) { (void)f; if (fail) { fail--; return 2; } allocs++; *p = malloc(n); return 0; }
int cuMemAllocHost_v2(void **p, size_t n) { return cuMemHostAlloc(p, n, 0); }
int cuMemFreeHost(void *p) { frees++; free(p); return 0; }
int cuCtxDestroy_v2(void *c) { (void)c; return 0; }
int cuCtxGetCurrent(void **c) { *c = context; return 0; }
int cuCtxSynchronize(void) { syncs++; return 0; }
int cuEventCreate(void **e, unsigned f) { (void)f; *e = malloc(1); return 0; }
int cuEventSynchronize(void *e) { (void)e; waits++; busy = 0; return 0; }
int cuEventQuery(void *e) { (void)e; return busy ? 600 : 0; }
#ifndef OLD
int cuCtxRecordEvent(void *c, void *e) { (void)c; (void)e; records++; return 0; }
#endif
E
cat > "$t/bridge.c" <<'E'
#define _GNU_SOURCE
#include <dlfcn.h>
void *bridge_find(void *lib, const char *name) { void *p = dlsym(lib, name); return p; }
E
# dlsym(RTLD_NEXT) has to look behind the library that asks, not behind ours
cat > "$t/next.c" <<'E'
#define _GNU_SOURCE
#include <dlfcn.h>
int which(void) { return 1; }
int behind(void) { int (*f)(void) = (int (*)(void))dlsym(RTLD_NEXT, "which"); return f ? f() : 0; }
E
echo 'int which(void) { return 2; }' > "$t/last.c"
cat > "$t/main.c" <<'E'
#include <assert.h>
#include <dlfcn.h>
#include <stddef.h>
#include <stdlib.h>
void *bridge_find(void *, const char *); int behind(void);
#define MB ((size_t)1 << 20)
int main(void) {
    void *lib = dlopen(getenv("CUDA"), RTLD_NOW); assert(lib);
#define VAR(n) int *n = dlsym(lib, #n); assert(n)
    VAR(allocs); VAR(frees); VAR(syncs); VAR(waits); VAR(records); VAR(fail); VAR(busy);
    void **context = dlsym(lib, "context");
    int old = !dlsym(lib, "cuCtxRecordEvent");
    int (*alloc)(void **, size_t, unsigned) = bridge_find(lib, "cuMemHostAlloc");
    int (*plain)(void **, size_t) = bridge_find(lib, "cuMemAllocHost_v2");
    int (*release)(void *) = bridge_find(lib, "cuMemFreeHost");
    int (*destroy)(void *) = bridge_find(lib, "cuCtxDestroy_v2");
    /* only the bridge gets ours */
    assert((void *)alloc != dlsym(lib, "cuMemHostAlloc") && !bridge_find(lib, "cuNoSuchFunction"));
    assert(bridge_find(lib, "cuCtxSynchronize") == dlsym(lib, "cuCtxSynchronize") && behind() == 2);
    void *a, *b, *c, *d;
    /* small ones pass through */
    assert(!alloc(&a, MB, 0) && !release(a) && *frees == 1);
    /* the same buffer comes back, once the work on it is done */
    *allocs = *frees = 0;
    assert(!alloc(&a, 100 * MB, 0) && !release(a) && *frees == 0);
    *busy = !old;
    assert(!alloc(&b, 100 * MB, 0) && b == a && *allocs == 1);
    assert(old ? *syncs == 1 && !*waits : *records == 1 && *waits == 1 && !*syncs);
    /* never one in use, nor one of another kind */
    assert(!alloc(&c, 100 * MB, 0) && c != b && *allocs == 2);
    assert(!release(b) && release(b) == 1 && *frees == 0);
    assert(!alloc(&d, 100 * MB, 4) && d != b && *allocs == 3 && !release(d));
    assert(!plain(&d, 100 * MB) && *allocs == 4 && !release(d));
    assert(!alloc(&d, 99 * MB, 0) && *allocs == 5 && !release(d));
    *context = (void *)32;
    assert(!alloc(&d, 100 * MB, 0) && d != b && *allocs == 6 && !release(d));
    assert(!destroy(*context));
    *context = (void *)16;
    /* at most 512 MiB stay, and the oldest goes first: 100 + 100 + 100 + 99 are unused */
    void *e[2];
    assert(!alloc(&e[0], 110 * MB, 0) && !alloc(&e[1], 110 * MB, 0) && !release(e[0]) && *frees == 0);
    assert(!release(e[1]) && *frees == 2);
    assert(!alloc(&d, 100 * MB, 0) && *allocs == 9 && !release(d)); /* b had gone */
    assert(!release(c));
    /* a failed allocation is tried again without the unused ones */
    int before = *frees;
    *fail = 1;
    assert(!alloc(&d, 300 * MB, 0) && *frees >= before + 4 && !release(d));
    *fail = 2;
    assert(alloc(&d, 200 * MB, 0) == 2);
    /* freed from another context: not kept */
    assert(!alloc(&d, 64 * MB, 0));
    *context = NULL;
    before = *frees;
    assert(!release(d) && *frees == before + 1);
    return 0;
}
E
"$CC" -shared -fPIC -o "$t/libcuda.so.1" "$t/cuda.c"
"$CC" -shared -fPIC -DOLD -o "$t/libcuda-old.so.1" "$t/cuda.c"
"$CC" -shared -fPIC -o "$t/nvcuda.dll" "$t/bridge.c" -ldl
"$CC" -shared -fPIC -o "$t/liblast.so" "$t/last.c"
"$CC" -shared -fPIC -o "$t/libnext.so" "$t/next.c" -ldl
"$CC" -Wall -Wextra -o "$t/main" "$t/main.c" "$t/nvcuda.dll" -L"$t" -Wl,--no-as-needed -lnext -llast -Wl,-rpath,"$t" -ldl
for lib in libcuda.so.1 libcuda-old.so.1; do
    LD_LIBRARY_PATH="$t" CUDA="$t/$lib" LD_PRELOAD="$t/premierenux_frames.so" "$t/main" 2> "$t/err" || { cat "$t/err"; exit 1; }
    grep -qx 'premierenux_frames: large pinned buffers are kept between frames' "$t/err"
done
# without one of the functions that it needs, CUDA stays as it is
sed '/^int cuEventQuery/d' "$t/cuda.c" > "$t/less.c"
"$CC" -shared -fPIC -o "$t/libless.so" "$t/less.c"
cat > "$t/off.c" <<'E'
#include <assert.h>
#include <dlfcn.h>
#include <stdlib.h>
void *bridge_find(void *, const char *);
int main(void) { void *lib = dlopen(getenv("CUDA"), RTLD_NOW); assert(lib && bridge_find(lib, "cuMemFreeHost") == dlsym(lib, "cuMemFreeHost")); }
E
"$CC" -o "$t/off" "$t/off.c" "$t/nvcuda.dll" -Wl,-rpath,"$t" -ldl
CUDA="$t/libless.so" LD_LIBRARY_PATH="$t" LD_PRELOAD="$t/premierenux_frames.so" "$t/off" 2>&1 | grep -q 'off, libcuda.so lacks a function'
# ---- waits between kernels ----
cat > "$t/queue.c" <<'E'
#include <stdint.h>
#include <string.h>
int syncs, flags, kernels, frees; static int names;
int cuCtxSynchronize(void) { syncs++; return 0; }
int cuCtxPushCurrent_v2(void *c) { (void)c; return 0; }
int cuCtxPopCurrent_v2(void **c) { (void)c; return 0; }
int cuModuleGetFunction(void **f, void *m, const char *n) { (void)n; *f = m ? m : (void *)(uintptr_t)(4096 + 16 * ++names); return 0; }
int cuLaunchKernel(void *f, unsigned a, unsigned b, unsigned c, unsigned d, unsigned e, unsigned g, unsigned h, void *s, void **p, void **x) {
    kernels += f && a == 1 && b == 2 && c == 3 && d == 4 && e == 5 && g == 6 && h == 7 && s && p == (void **)8 && x == (void **)9; return 0; }
int cuLaunchGridAsync(void *f, int w, int h, void *s) { (void)f; (void)w; (void)h; (void)s; return 0; }
int cuStreamGetFlags(void *s, unsigned *f) { (void)s; *f = flags; return 0; }
/* addresses from 1000 are the GPU's, from 500 pinned */
int cuPointerGetAttribute(void *v, int a, uint64_t p) { if (a != 2 || p < 500) return 1; *(unsigned *)v = p < 1000 ? 1 : 2; return 0; }
int cuMemcpyAsync(uint64_t a, uint64_t b, size_t n, void *s) { (void)a; (void)b; (void)n; (void)s; return 0; }
#define NONE(name) int name(void) { return 0; }
NONE(cuMemcpyDtoHAsync_v2) NONE(cuMemcpyHtoDAsync_v2) NONE(cuMemcpy2DAsync_v2) NONE(cuMemcpy3DAsync_v2)
NONE(cuMemcpyAtoHAsync_v2) NONE(cuMemcpyHtoAAsync_v2) NONE(cuLaunchHostFunc) NONE(cuStreamAddCallback)
int cuMemFree_v2(uint64_t p) { (void)p; frees++; return 0; }
NONE(cuArrayDestroy) NONE(cuMipmappedArrayDestroy) NONE(cuModuleUnload)
E
cat > "$t/waits.c" <<'E'
#include <assert.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
void *bridge_find(void *, const char *);
static int *syncs, *flags, *kernels, *frees;
static int (*sync)(void), (*push)(void *), (*pop)(void **), (*function)(void **, void *, const char *), (*release)(uint64_t);
static int (*launch)(void *, unsigned, unsigned, unsigned, unsigned, unsigned, unsigned, unsigned, void *, void **, void **);
static int (*copy)(uint64_t, uint64_t, size_t, void *), (*to_host)(void *, uint64_t, size_t, void *), (*grid)(void *, int, int, void *);
static void *a, *b, *foreign, *S = (void *)4096, *T = (void *)8192;
#define RUN(f, s) assert(!launch(f, 1, 2, 3, 4, 5, 6, 7, s, (void **)8, (void **)9))
/* how many of the waits reach CUDA */
#define WAITS(n) do { int was = *syncs; assert(!sync() && *syncs - was == (n)); } while (0)
static void *other_thread(void *x) { WAITS(1); return x; }
int main(int argc, char **argv) {
    (void)argv;
    void *lib = dlopen(getenv("CUDA"), RTLD_NOW), *ctx;
    assert(lib);
    syncs = dlsym(lib, "syncs"); flags = dlsym(lib, "flags"); kernels = dlsym(lib, "kernels"); frees = dlsym(lib, "frees");
    *(void **)&sync = bridge_find(lib, "cuCtxSynchronize");
    if (argc > 1) return sync != dlsym(lib, "cuCtxSynchronize");
#define GET(v, n) assert((*(void **)&v = bridge_find(lib, n)))
    GET(push, "cuCtxPushCurrent_v2"); GET(pop, "cuCtxPopCurrent_v2"); GET(function, "cuModuleGetFunction");
    GET(launch, "cuLaunchKernel"); GET(copy, "cuMemcpyAsync"); GET(to_host, "cuMemcpyDtoHAsync_v2");
    GET(grid, "cuLaunchGridAsync"); GET(release, "cuMemFree_v2");
    assert(!function(&a, 0, "PreProcessKernel32f") && !function(&b, 0, "GlowKernel16f") && !function(&foreign, 0, "blur"));
    /* outside a push, or with nothing launched, every wait is real */
    RUN(a, S); WAITS(1); WAITS(1);
    push(0); WAITS(1);
    /* the pattern of the effects */
    for (int i = 0; i < 5; i++) { assert(!copy(1000, 100, 304, S)); RUN(i & 1 ? a : b, S); WAITS(0); }
    assert(*kernels == 6);
    /* another thread's wait is its own */
    pthread_t id; pthread_create(&id, 0, other_thread, 0); pthread_join(id, 0);
    RUN(a, S); WAITS(0);
    /* freeing memory catches up, once */
    int was = *syncs; release(1000); assert(*syncs == was + 1 && *frees == 1); release(1000); assert(*syncs == was + 1);
    /* something for the CPU to read, until a real wait */
    to_host(0, 1000, 8, S); RUN(a, S); WAITS(1); RUN(a, S); WAITS(0);
    /* copies: pinned source, large source, host target; on the GPU alone they are fine */
    copy(1000, 500, 8, S); RUN(a, S); WAITS(1);
    copy(1000, 100, 1 << 20, S); RUN(a, S); WAITS(1);
    copy(100, 1000, 8, S); RUN(a, S); WAITS(1);
    copy(1000, 2000, 1 << 20, S); RUN(a, S); WAITS(0);
    /* kernels of someone else, another stream, the default stream, a stream that is not ordered with it */
    RUN(foreign, S); WAITS(1);
    grid(foreign, 1, 1, S); RUN(a, S); WAITS(1);
    RUN(a, S); RUN(a, T); WAITS(1);
    RUN(a, (void *)2); WAITS(1);
    *flags = 1; RUN(a, S); WAITS(1); *flags = 0;
    /* what came before the push belongs to the caller, which keeps it after the pop */
    to_host(0, 1000, 8, S); push(0); RUN(a, S); WAITS(0); pop(&ctx); RUN(a, S); WAITS(1);
    /* deeper than we count: real */
    for (int i = 0; i < 12; i++) push(0);
    RUN(a, S); WAITS(1);
    for (int i = 0; i < 12; i++) pop(&ctx);
    RUN(a, S); WAITS(0);
    /* the handle comes back for another kernel */
    void *again = a; assert(!function(&again, a, "other") && again == a); RUN(a, S); WAITS(1);
    assert(!function(&again, a, "PreProcessKernel32f")); RUN(a, S); WAITS(0);
    return 0;
}
E
"$CC" -shared -fPIC -o "$t/libqueue.so" "$t/queue.c"
"$CC" -Wall -Wextra -o "$t/waits" "$t/waits.c" "$t/nvcuda.dll" -Wl,-rpath,"$t" -ldl -pthread
CUDA="$t/libqueue.so" LD_PRELOAD="$t/premierenux_frames.so" "$t/waits" 2> "$t/err" || { cat "$t/err"; exit 1; }
CUDA="$t/libqueue.so" PRNUX_GPU_QUEUE=0 LD_PRELOAD="$t/premierenux_frames.so" "$t/waits" off
# ---- texture uploads ----
cat > "$t/egl.c" <<'E'
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#define COUNT 64
void *current = (void *)8, *data[COUNT];
int bound, row, last, nomap, stuck, direct, buffered;
size_t bytes[COUNT];
uint32_t sum;
static void get(unsigned n, int *v) { *v = n == 0x88EF ? bound : n == 0x0CF2 ? row : 0; }
static void gen(int n, unsigned *b) { while (n--) *b++ = ++last; assert(last < COUNT); }
static void bind(unsigned t, unsigned b) { assert(t == 0x88EC); bound = b; }
static void del(int n, const unsigned *b) { for (; n--; b++) { free(data[*b]); data[*b] = 0; } }
static void storage(unsigned t, long n, const void *p, unsigned f) {
    assert(t == 0x88EC && !p && f == 0xC2);
    data[bound] = malloc(bytes[bound] = n);
}
static void *map(unsigned t, long o, long n, unsigned f) { (void)t; (void)o; (void)n; (void)f; return nomap ? 0 : data[bound]; }
static void pointer(unsigned t, unsigned n, void **p) { (void)t; assert(n == 0x88BD); *p = data[bound]; }
static void *fence(unsigned a, unsigned b) { (void)a; (void)b; return malloc(1); }
static void unfence(void *f) { free(f); }
static unsigned wait_(void *f, unsigned g, uint64_t n) { (void)f; (void)g; (void)n; return stuck ? 0x911B : 0x911A; }
static unsigned char is(unsigned b) { return b < COUNT && data[b]; }
static void *ctx(void) { return current; }
static void up(unsigned t, int l, int x, int y, int w, int h, unsigned f, unsigned ty, const void *p) {
    (void)t; (void)l; (void)x; (void)y; (void)f; (void)ty;
    const uint32_t *q = bound && !p ? data[bound] : p;
    if (bound && !p) buffered++; else direct++;
    sum = 0;
    for (long i = 0; i < (long)w * h; i++) sum = sum * 31 + q[i];
}
void *eglGetProcAddress(const char *n) {
    const struct { const char *n; void *f; } all[] = {{"glGetIntegerv", get}, {"glGenBuffers", gen}, {"glBindBuffer", bind},
        {"glDeleteBuffers", del}, {"glBufferStorage", storage}, {"glMapBufferRange", map}, {"glGetBufferPointerv", pointer},
        {"glFenceSync", fence}, {"glDeleteSync", unfence}, {"glClientWaitSync", wait_}, {"glIsBuffer", is},
        {"eglGetCurrentContext", ctx}, {"glTexSubImage2D", up}};
    for (unsigned i = 0; i < sizeof all / sizeof *all; i++) if (!strcmp(all[i].n, n)) return all[i].f;
    return 0;
}
E
cat > "$t/gl.c" <<'E'
#include <assert.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
void *bridge_find(void *, const char *);
typedef void (*upload)(unsigned, int, int, int, int, int, unsigned, unsigned, const void *);
int main(int argc, char **argv) {
    void *lib = dlopen(getenv("EGL"), RTLD_NOW);
    assert(lib && argc == 2);
    int on = argv[1][0] == '1';
#define VAR(n) int *n = dlsym(lib, #n); assert(n)
    VAR(bound); VAR(row); VAR(direct); VAR(buffered); VAR(nomap); VAR(stuck);
    uint32_t *sum = dlsym(lib, "sum");
    void **current = dlsym(lib, "current"), **data = dlsym(lib, "data");
    void *(*plain)(const char *) = (void *(*)(const char *))dlsym(lib, "eglGetProcAddress");
    void *(*find)(const char *) = (void *(*)(const char *))bridge_find(lib, "eglGetProcAddress");
    assert((find != plain) == on && find("glGetIntegerv") == plain("glGetIntegerv") && !find("glNone"));
    upload ours = (upload)find("glTexSubImage2D"), real = (upload)plain("glTexSubImage2D");
    assert((ours != real) == on);
    if (!on) return 0;
    int w = 3840, h = 2160;
    uint32_t *p = malloc((size_t)w * h * 4);
#define SEND(w, h, format) ours(0x0DE1, 0, 0, 0, w, h, format, 0x1401, p)
#define SAME(w, h) do { uint32_t got = *sum; real(0x0DE1, 0, 0, 0, w, h, 0x80E1, 0x1401, p); assert(got == *sum && !*bound); --*direct; } while (0)
    for (int k = 0; k < 7; k++) {
        for (long i = 0; i < (long)w * h; i++) p[i] = (uint32_t)i * 2654435761u + k;
        SEND(w, h, 0x80E1);
        SAME(w, h);
    }
    /* a smaller frame in the same buffers */
    SEND(2560, 1600, 0x80E1);
    SAME(2560, 1600);
    assert(*buffered == 8 && *direct == 0);
    /* 1080p, another format and spaced rows are left alone */
    SEND(1920, 1080, 0x80E1);
    SEND(w, h, 0x1908);
    *row = 4000;
    SEND(3830, h, 0x80E1);
    *row = w;
    assert(*buffered == 8 && *direct == 3);
    SEND(w, h, 0x80E1);
    assert(*buffered == 9 && !*bound);
    /* so is a caller with a buffer of its own, where the pointer is an offset */
    *bound = 1;
    SEND(w, h, 0x80E1);
    assert(*buffered == 9 && *direct == 4 && *bound == 1);
    *bound = 0;
    /* the context is gone, and a new one has its address */
    memset(data, 0, 64 * sizeof *data);
    SEND(w, h, 0x80E1);
    SAME(w, h);
    assert(*buffered == 10 && *direct == 4);
    /* another context gets its own buffers */
    *current = (void *)24;
    for (int k = 0; k < 3; k++) SEND(w, h, 0x80E1);
    assert(*buffered == 13);
    /* the GPU hangs on to a buffer */
    *stuck = 1;
    SEND(w, h, 0x80E1);
    *stuck = 0;
    assert(*buffered == 13 && *direct == 5);
    /* no mapped memory: off from then on */
    *nomap = 1;
    *current = (void *)40;
    SEND(w, h, 0x80E1);
    SAME(w, h);
    *nomap = 0;
    SEND(w, h, 0x80E1);
    assert(*buffered == 13 && *direct == 7);
}
E
"$CC" -shared -fPIC -o "$t/libEGL.so.1" "$t/egl.c"
"$CC" -shared -fPIC -o "$t/win32u.so" "$t/bridge.c" -ldl
"$CC" -Wall -Wextra -o "$t/gl" "$t/gl.c" "$t/win32u.so" -Wl,-rpath,"$t" -ldl
for on in 1 0; do
    LD_LIBRARY_PATH="$t" EGL="$t/libEGL.so.1" PRNUX_GL_UPLOAD=$on LD_PRELOAD="$t/premierenux_frames.so" "$t/gl" $on 2> "$t/err" ||
        { cat "$t/err"; exit 1; }
done
echo "frame_buffers: passed"
