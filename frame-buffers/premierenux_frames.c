/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * premierenux_frames.so takes two slow steps out of showing a large frame in Premiere's monitors.
 *
 * Pinned buffers (PRNUX_CUDA_CACHE=0 leaves this out). Premiere takes one from CUDA for each frame that it shows and
 * gives it back at once. The kernel then clears and pins every page of it again: at 7680x4320 that took about 60 ms per
 * frame, most of the display thread's time. nvcuda.dll (nvidia-libs) looks up the functions of libcuda.so with dlsym;
 * for that caller alone, the lookups of the four functions below end here. CUDA leaves the contents of a new pinned
 * buffer undefined, so an old one will do. Work that was queued before the buffer was freed may still write to it: an
 * event marks the end of that work, and the buffer is handed out again only after it.
 *
 * Texture uploads (PRNUX_GL_UPLOAD=0 leaves this out). Premiere uploads the frame with glTexSubImage2D from its own
 * memory. NVIDIA's driver then reorders the pixels with the CPU before the call returns. From a buffer object the GPU
 * does that, with the same result, and the call returns at once. Wine asks EGL or GLX for the function's address.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define LARGE (16u << 20)       /* smaller buffers are cheap to pin */
#define KEEP_BYTES (512u << 20) /* unused buffers that stay pinned */
#define SLOTS 128
#define ANY_FLAGS (~0u) /* cuMemAllocHost takes no flags */
#define OK 0
#define INVALID_VALUE 1

typedef void *(*lookup)(void *, const char *);
__attribute__((visibility("hidden"))) lookup prnux_real_dlsym;
static struct { void *data, *ctx, *event; size_t size; unsigned flags, age; int used, pending; } slot[SLOTS];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static unsigned clock_age;
static struct {
    int (*alloc)(void **, size_t), (*host_alloc)(void **, size_t, unsigned), (*release)(void *), (*destroy)(void *);
    int (*current)(void **), (*sync)(void), (*event_new)(void **, unsigned), (*event_wait)(void *);
    int (*event_ready)(void *), (*record)(void *, void *);
} cuda;

/* The buffer that has been unused for longest, of one context. */
static int oldest(const void *ctx, size_t *bytes) {
    int found = -1;
    *bytes = 0;
    for (int i = 0; i < SLOTS; i++) {
        if (!slot[i].data || slot[i].used) continue;
        *bytes += slot[i].size;
        if (slot[i].ctx == ctx && (found < 0 || slot[i].age < slot[found].age)) found = i;
    }
    return found;
}
/* cuMemFreeHost itself waits for work on the buffer. */
static int drop_oldest(const void *ctx) {
    size_t bytes;
    int i = oldest(ctx, &bytes);
    if (i < 0) return 0;
    cuda.release(slot[i].data);
    slot[i].data = NULL;
    return 1;
}

static int take(void **data, size_t size, unsigned flags) {
    void *ctx = NULL;
    int best = -1;
    if (size < LARGE || !data) return -1;
    if (cuda.current(&ctx) != OK || !ctx) return -1;
    pthread_mutex_lock(&lock);
    for (int i = 0; i < SLOTS; i++) {
        if (!slot[i].data || slot[i].used || slot[i].size != size || slot[i].ctx != ctx || slot[i].flags != flags) continue;
        if (best < 0 || slot[i].age < slot[best].age) best = i;
        if (!slot[i].pending || cuda.event_ready(slot[i].event) == OK) { best = i; break; }
    }
    if (best >= 0) slot[best].used = 1;
    pthread_mutex_unlock(&lock);
    if (best < 0) return -1;
    if (slot[best].pending && cuda.event_wait(slot[best].event) != OK) cuda.sync();
    slot[best].pending = 0;
    *data = slot[best].data;
    return best;
}
static void remember(void *data, size_t size, unsigned flags) {
    void *ctx = NULL;
    if (size < LARGE || cuda.current(&ctx) != OK || !ctx) return;
    pthread_mutex_lock(&lock);
    for (int i = 0; i < SLOTS; i++) {
        if (slot[i].data) continue;
        /* an event belongs to the context it was made in */
        if (slot[i].ctx != ctx) slot[i].event = NULL;
        slot[i].data = data;
        slot[i].ctx = ctx;
        slot[i].size = size;
        slot[i].flags = flags;
        slot[i].used = 1;
        slot[i].pending = 0;
        break;
    }
    pthread_mutex_unlock(&lock);
}
/* Kept buffers must not be why an allocation fails. */
static int make_room(void) {
    void *ctx = NULL;
    int dropped = 0;
    if (cuda.current(&ctx) != OK || !ctx) return 0;
    pthread_mutex_lock(&lock);
    while (drop_oldest(ctx)) dropped = 1;
    pthread_mutex_unlock(&lock);
    return dropped;
}
static int alloc(void **data, size_t size) {
    if (take(data, size, ANY_FLAGS) >= 0) return OK;
    int err = cuda.alloc(data, size);
    if (err != OK && data && make_room()) err = cuda.alloc(data, size);
    if (err == OK) remember(*data, size, ANY_FLAGS);
    return err;
}
static int host_alloc(void **data, size_t size, unsigned flags) {
    if (take(data, size, flags) >= 0) return OK;
    int err = cuda.host_alloc(data, size, flags);
    if (err != OK && data && make_room()) err = cuda.host_alloc(data, size, flags);
    if (err == OK) remember(*data, size, flags);
    return err;
}
static int release(void *data) {
    void *ctx = NULL;
    size_t bytes;
    int i = -1;
    pthread_mutex_lock(&lock);
    for (int j = 0; data && j < SLOTS; j++)
        if (slot[j].data == data) i = j;
    if (i < 0) {
        pthread_mutex_unlock(&lock);
        return cuda.release(data);
    }
    if (!slot[i].used) { /* freed twice */
        pthread_mutex_unlock(&lock);
        return INVALID_VALUE;
    }
    int keep = slot[i].size <= KEEP_BYTES && cuda.current(&ctx) == OK && ctx == slot[i].ctx;
    while (keep && (oldest(ctx, &bytes), bytes + slot[i].size > KEEP_BYTES))
        keep = drop_oldest(ctx);
    if (keep && !slot[i].event && cuda.event_new(&slot[i].event, 2 /* no timing */) != OK) slot[i].event = NULL;
    if (keep && slot[i].event && cuda.record && cuda.record(ctx, slot[i].event) == OK) slot[i].pending = 1;
    else if (keep) keep = cuda.sync() == OK;
    if (keep) {
        slot[i].age = ++clock_age;
        slot[i].used = 0;
    } else {
        slot[i].data = NULL;
    }
    pthread_mutex_unlock(&lock);
    return keep ? OK : cuda.release(data);
}
/* CUDA frees a context's buffers and events with it. */
static int destroy(void *ctx) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < SLOTS; i++)
        if (slot[i].ctx == ctx) memset(&slot[i], 0, sizeof slot[i]);
    pthread_mutex_unlock(&lock);
    return cuda.destroy(ctx);
}

static const struct { const char *name; void *ours; void **real; } hook[] = {
    {"cuMemAllocHost_v2", (void *)alloc, (void **)&cuda.alloc},
    {"cuMemHostAlloc", (void *)host_alloc, (void **)&cuda.host_alloc},
    {"cuMemFreeHost", (void *)release, (void **)&cuda.release},
    {"cuCtxDestroy_v2", (void *)destroy, (void **)&cuda.destroy},
};
#define HOOKS (sizeof hook / sizeof *hook)

/* All or nothing: a buffer from here must come back here. */
static int ready(void *handle) {
    static int state;
    static pthread_mutex_t once = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&once);
    if (!state) {
        int found = 1;
        for (unsigned i = 0; i < HOOKS; i++) found &= (*hook[i].real = prnux_real_dlsym(handle, hook[i].name)) != NULL;
        const struct { const char *name; void **real; } need[] = {
            {"cuCtxGetCurrent", (void **)&cuda.current}, {"cuCtxSynchronize", (void **)&cuda.sync},
            {"cuEventCreate", (void **)&cuda.event_new}, {"cuEventSynchronize", (void **)&cuda.event_wait},
            {"cuEventQuery", (void **)&cuda.event_ready}};
        for (unsigned i = 0; i < sizeof need / sizeof *need; i++)
            found &= (*need[i].real = prnux_real_dlsym(handle, need[i].name)) != NULL;
        *(void **)&cuda.record = prnux_real_dlsym(handle, "cuCtxRecordEvent"); /* newer drivers */
        state = found ? 1 : -1;
        fprintf(stderr, "premierenux_frames: %s\n", found ? "large pinned buffers are kept between frames"
                                                        : "off, libcuda.so lacks a function");
    }
    pthread_mutex_unlock(&once);
    return state > 0;
}

/* ---- texture uploads ---- */
#define GL_TEXTURE_2D 0x0DE1
#define GL_UNSIGNED_BYTE 0x1401
#define GL_BGRA 0x80E1
#define GL_UNPACK_SWAP_BYTES 0x0CF0
#define GL_UNPACK_ROW_LENGTH 0x0CF2
#define GL_UNPACK_SKIP_ROWS 0x0CF3
#define GL_UNPACK_SKIP_PIXELS 0x0CF4
#define GL_UNPACK_BUFFER 0x88EC
#define GL_UNPACK_BUFFER_BINDING 0x88EF
#define GL_BUFFER_MAP_POINTER 0x88BD
#define GL_WRITE_PERSISTENT_COHERENT 0xC2
#define GL_SYNC_COMPLETE 0x9117
#define GL_TIMEOUT_EXPIRED 0x911B
#define GL_WAIT_FAILED 0x911D
#define RING 3
/* 4K frames. Smaller ones are quick anyway, and at 8K the time goes elsewhere while the buffers would take 400 MB. */
#define UPLOAD_MIN 4000000
#define UPLOAD_MAX 10000000
typedef void *(*address)(const char *);
typedef void (*sub_image)(unsigned, int, int, int, int, int, unsigned, unsigned, const void *);
static address egl_address, glx_address;
static struct {
    sub_image upload;
    void (*get)(unsigned, int *), (*gen)(int, unsigned *), (*bind)(unsigned, unsigned), (*del)(int, const unsigned *);
    void (*storage)(unsigned, long, const void *, unsigned), *(*map)(unsigned, long, long, unsigned);
    void (*pointer)(unsigned, unsigned, void **), *(*fence)(unsigned, unsigned), (*unfence)(void *);
    unsigned (*wait)(void *, unsigned, uint64_t);
    unsigned char (*is_buffer)(unsigned);
    void *(*context)(void);
} gl;
/* One ring for each context. A context is current in one thread at a time, so only the search needs the lock. */
static struct ring { void *ctx, *map[RING], *fence[RING]; unsigned name[RING]; size_t size; int next; } rings[8];

static struct ring *ring_of(void *ctx) {
    struct ring *found = NULL;
    pthread_mutex_lock(&lock);
    for (unsigned i = 0; i < sizeof rings / sizeof *rings && !found; i++)
        if (rings[i].ctx == ctx) found = &rings[i];
    for (unsigned i = 0; i < sizeof rings / sizeof *rings && !found; i++)
        if (!rings[i].ctx) (found = &rings[i])->ctx = ctx;
    pthread_mutex_unlock(&lock);
    return found;
}
/* A new context can have the address of one that is gone, and with it our buffers. */
static int still_ours(const struct ring *r, int i) {
    void *map = NULL;
    if (!gl.is_buffer(r->name[i])) return 0;
    gl.bind(GL_UNPACK_BUFFER, r->name[i]);
    gl.pointer(GL_UNPACK_BUFFER, GL_BUFFER_MAP_POINTER, &map);
    gl.bind(GL_UNPACK_BUFFER, 0);
    return map && map == r->map[i];
}
static int fill(struct ring *r, size_t size) {
    if (r->size && still_ours(r, 0)) {
        for (int i = 0; i < RING; i++)
            if (r->fence[i]) gl.unfence(r->fence[i]);
        gl.del(RING, r->name);
    }
    memset(r->fence, 0, sizeof r->fence);
    r->next = 0;
    r->size = size;
    gl.gen(RING, r->name);
    int ok = 1;
    for (int i = 0; i < RING; i++) {
        gl.bind(GL_UNPACK_BUFFER, r->name[i]);
        gl.storage(GL_UNPACK_BUFFER, (long)size, NULL, GL_WRITE_PERSISTENT_COHERENT);
        r->map[i] = gl.map(GL_UNPACK_BUFFER, 0, (long)size, GL_WRITE_PERSISTENT_COHERENT);
        ok &= r->map[i] != NULL;
    }
    gl.bind(GL_UNPACK_BUFFER, 0);
    return ok;
}
static int setting(unsigned name) {
    int value = 0;
    gl.get(name, &value);
    return value;
}
static int through_buffer(int level, int x, int y, int w, int h, const void *pixels) {
    static _Atomic int off;
    void *ctx;
    int row = setting(GL_UNPACK_ROW_LENGTH);
    if (off || (row && row != w) || (w & 1) || setting(GL_UNPACK_BUFFER_BINDING) || setting(GL_UNPACK_SWAP_BYTES) ||
        setting(GL_UNPACK_SKIP_ROWS) || setting(GL_UNPACK_SKIP_PIXELS) || !(ctx = gl.context())) return 0;
    struct ring *r = ring_of(ctx);
    size_t size = (size_t)w * h * 4;
    if (!r) return 0;
    if ((r->size < size || !still_ours(r, r->next)) && !fill(r, size)) {
        off = 1;
        fprintf(stderr, "premierenux_frames: uploads stay as they are, no mapped buffer\n");
        return 0;
    }
    int i = r->next;
    if (r->fence[i]) {
        unsigned state = gl.wait(r->fence[i], 1 /* flush */, 1000000000);
        if (state == GL_TIMEOUT_EXPIRED || state == GL_WAIT_FAILED) return 0;
        gl.unfence(r->fence[i]);
    }
    memcpy(r->map[i], pixels, size);
    gl.bind(GL_UNPACK_BUFFER, r->name[i]);
    gl.upload(GL_TEXTURE_2D, level, x, y, w, h, GL_BGRA, GL_UNSIGNED_BYTE, NULL);
    r->fence[i] = gl.fence(GL_SYNC_COMPLETE, 0);
    gl.bind(GL_UNPACK_BUFFER, 0);
    r->next = (i + 1) % RING;
    return 1;
}
static void upload(unsigned target, int level, int x, int y, int w, int h, unsigned format, unsigned type,
                   const void *pixels) {
    if (target == GL_TEXTURE_2D && format == GL_BGRA && type == GL_UNSIGNED_BYTE && pixels && w > 0 && h > 0 &&
        (int64_t)w * h >= UPLOAD_MIN && (int64_t)w * h <= UPLOAD_MAX && through_buffer(level, x, y, w, h, pixels)) return;
    gl.upload(target, level, x, y, w, h, format, type, pixels);
}
static void *our_upload(address find, const char *context, void *real) {
    static pthread_mutex_t once = PTHREAD_MUTEX_INITIALIZER;
    static int state;
    if (!real) return real;
    pthread_mutex_lock(&once);
    if (!state) {
        const struct { const char *name; void **real; } need[] = {
            {"glGetIntegerv", (void **)&gl.get}, {"glGenBuffers", (void **)&gl.gen}, {"glBindBuffer", (void **)&gl.bind},
            {"glDeleteBuffers", (void **)&gl.del}, {"glBufferStorage", (void **)&gl.storage},
            {"glMapBufferRange", (void **)&gl.map}, {"glGetBufferPointerv", (void **)&gl.pointer},
            {"glFenceSync", (void **)&gl.fence}, {"glDeleteSync", (void **)&gl.unfence},
            {"glClientWaitSync", (void **)&gl.wait}, {"glIsBuffer", (void **)&gl.is_buffer},
            {context, (void **)&gl.context}};
        state = 1;
        for (unsigned i = 0; i < sizeof need / sizeof *need; i++)
            if (!(*need[i].real = find(need[i].name))) state = -1;
        *(void **)&gl.upload = real;
        if (state > 0) fprintf(stderr, "premierenux_frames: 4K frames reach OpenGL through buffer objects\n");
    }
    void *result = state > 0 && real == *(void **)&gl.upload ? (void *)upload : real;
    pthread_mutex_unlock(&once);
    return result;
}
static void *egl_find(const char *name) {
    void *real = egl_address(name);
    return name && !strcmp(name, "glTexSubImage2D") ? our_upload(egl_address, "eglGetCurrentContext", real) : real;
}
static void *glx_find(const char *name) {
    void *real = glx_address(name);
    return name && !strcmp(name, "glTexSubImage2D") ? our_upload(glx_address, "glXGetCurrentContext", real) : real;
}

/* ---- lookups ---- */
static int called_from(const void *caller, const char *const *names) {
    Dl_info info;
    if (!dladdr(caller, &info) || !info.dli_fname) return 0;
    const char *name = strrchr(info.dli_fname, '/');
    name = name ? name + 1 : info.dli_fname;
    for (; *names; names++)
        if (!strcmp(name, *names)) return 1;
    return 0;
}
static int enabled(const char *name) {
    const char *value = getenv(name);
    return !value || strcmp(value, "0");
}
__attribute__((visibility("hidden"), used)) void *prnux_pick(void *handle, const char *name, const void *caller) {
    static const char *const bridge[] = {"nvcuda.dll", NULL};
    static const char *const wine[] = {"win32u.so", "winex11.so", "winewayland.so", "opengl32.so", NULL};
    if (!prnux_real_dlsym) {
        lookup real = (lookup)dlvsym(RTLD_NEXT, "dlsym", "GLIBC_2.34");
        if (!real) real = (lookup)dlvsym(RTLD_NEXT, "dlsym", "GLIBC_2.2.5");
        if (!real) abort();
        prnux_real_dlsym = real;
    }
    if (!name) return NULL;
    if (name[0] == 'c' && name[1] == 'u') {
        for (unsigned i = 0; i < HOOKS; i++)
            if (!strcmp(name, hook[i].name))
                return called_from(caller, bridge) && enabled("PRNUX_CUDA_CACHE") && ready(handle) ? hook[i].ours : NULL;
        return NULL;
    }
    int egl = !strcmp(name, "eglGetProcAddress"), glx = !strncmp(name, "glXGetProcAddress", 17);
    if ((!egl && !glx) || !called_from(caller, wine) || !enabled("PRNUX_GL_UPLOAD")) return NULL;
    void *real = prnux_real_dlsym(handle, name);
    if (!real) return NULL;
    if (egl) *(void **)&egl_address = real;
    else *(void **)&glx_address = real;
    return egl ? (void *)egl_find : (void *)glx_find;
}
/* dlsym(RTLD_NEXT) depends on its return address, so every other lookup must jump to the real one, not call it. */
__asm__(".text\n.globl dlsym\n.type dlsym, @function\ndlsym:\n"
        "\t.cfi_startproc\n\tendbr64\n"
        "\tpush %rdi\n\t.cfi_adjust_cfa_offset 8\n\tpush %rsi\n\t.cfi_adjust_cfa_offset 8\n"
        "\tsub $8, %rsp\n\t.cfi_adjust_cfa_offset 8\n"
        "\tmov 24(%rsp), %rdx\n\tcall prnux_pick\n"
        "\tadd $8, %rsp\n\t.cfi_adjust_cfa_offset -8\n\tpop %rsi\n\t.cfi_adjust_cfa_offset -8\n"
        "\tpop %rdi\n\t.cfi_adjust_cfa_offset -8\n"
        "\ttest %rax, %rax\n\tjz 1f\n\tret\n1:\tjmp *prnux_real_dlsym(%rip)\n"
        "\t.cfi_endproc\n.size dlsym, .-dlsym\n");
