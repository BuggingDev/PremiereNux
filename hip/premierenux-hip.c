// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2027 PremiereNux contributors
//
// amdhip64_6.dll for Wine: hands the HIP calls that Boris FX Sapphire makes to the Linux HIP runtime.
// AMD's own Windows DLL loads under Wine but finds no device, and Sapphire then renders on the CPU.
// Without a Linux HIP runtime every call reports hipErrorNoDevice, which leaves Sapphire on the CPU as before. The same
// goes for a missing hipFFT: with a GPU but no transforms, S_Convolve fails on the GPU first, then does not finish in 40 s.
//
// The list holds what sapphire_ae.dll 2027 imports, and what it asks GetProcAddress for: one name missing there, and
// Sapphire gives up on the GPU. Everything but the two structures is a pointer or an integer of the same size in both
// ABIs, so the handles and the structures behind pointers pass through as they are.
#include <dlfcn.h>
#include <stddef.h>
#include <stdio.h>

#define WIN __attribute__((ms_abi))
#define NO_DEVICE 100  // hipErrorNoDevice

typedef struct { unsigned x, y, z; } dim3;
typedef struct { int x, y, z, w, kind; } channel_desc;
typedef void *ptr;
typedef const void *cptr;

#define CALLS(X) \
    X(hipInit, (unsigned a), (a)) \
    X(hipDriverGetVersion, (ptr a), (a)) \
    X(hipRuntimeGetVersion, (ptr a), (a)) \
    X(hipGetDeviceCount, (ptr a), (a)) \
    X(hipGetDevice, (ptr a), (a)) \
    X(hipSetDevice, (int a), (a)) \
    X(hipDeviceGet, (ptr a, int b), (a, b)) \
    X(hipGetDevicePropertiesR0600, (ptr a, int b), (a, b)) \
    X(hipDeviceSynchronize, (void), ()) \
    X(hipCtxCreate, (ptr a, unsigned b, int c), (a, b, c)) \
    X(hipCtxDestroy, (ptr a), (a)) \
    X(hipCtxPushCurrent, (ptr a), (a)) \
    X(hipCtxPopCurrent, (ptr a), (a)) \
    X(hipCtxSynchronize, (void), ()) \
    X(hipStreamSynchronize, (ptr a), (a)) \
    X(hipGetLastError, (void), ()) \
    X(hipPeekAtLastError, (void), ()) \
    X(hipModuleLoadData, (ptr a, cptr b), (a, b)) \
    X(hipModuleLoadDataEx, (ptr a, cptr b, unsigned c, ptr d, ptr e), (a, b, c, d, e)) \
    X(hipModuleGetFunction, (ptr a, ptr b, cptr c), (a, b, c)) \
    X(hipModuleUnload, (ptr a), (a)) \
    X(hipMalloc, (ptr a, size_t b), (a, b)) \
    X(hipFree, (ptr a), (a)) \
    X(hipMallocPitch, (ptr a, ptr b, size_t c, size_t d), (a, b, c, d)) \
    X(hipMallocHost, (ptr a, size_t b), (a, b)) \
    X(hipFreeHost, (ptr a), (a)) \
    X(hipMallocArray, (ptr a, cptr b, size_t c, size_t d, unsigned e), (a, b, c, d, e)) \
    X(hipFreeArray, (ptr a), (a)) \
    X(hipMemcpy, (ptr a, cptr b, size_t c, int d), (a, b, c, d)) \
    X(hipMemcpyAsync, (ptr a, cptr b, size_t c, int d, ptr e), (a, b, c, d, e)) \
    X(hipMemcpyWithStream, (ptr a, cptr b, size_t c, int d, ptr e), (a, b, c, d, e)) \
    X(hipMemcpy2D, (ptr a, size_t b, cptr c, size_t d, size_t e, size_t f, int g), (a, b, c, d, e, f, g)) \
    X(hipMemcpy2DToArray, (ptr a, size_t b, size_t c, cptr d, size_t e, size_t f, size_t g, int h), \
      (a, b, c, d, e, f, g, h)) \
    X(hipMemcpyToSymbol, (cptr a, cptr b, size_t c, size_t d, int e), (a, b, c, d, e)) \
    X(hipMemset, (ptr a, int b, size_t c), (a, b, c)) \
    X(hipMemset2D, (ptr a, size_t b, int c, size_t d, size_t e), (a, b, c, d, e)) \
    X(hipCreateTextureObject, (ptr a, cptr b, cptr c, cptr d), (a, b, c, d)) \
    X(hipDestroyTextureObject, (ptr a), (a)) \
    X(hipLaunchKernel, (cptr a, dim3 b, dim3 c, ptr d, size_t e, ptr f), (a, b, c, d, e, f)) \
    X(__hipPushCallConfiguration, (dim3 a, dim3 b, size_t c, ptr d), (a, b, c, d)) \
    X(__hipPopCallConfiguration, (ptr a, ptr b, ptr c, ptr d), (a, b, c, d))

#define WRAP(name, params, args) \
    static int (*p_##name) params; \
    int WIN w_##name params { return p_##name ? p_##name args : NO_DEVICE; }
CALLS(WRAP)

static const char *(*p_hipGetErrorName)(int);
static const char *(*p_hipGetErrorString)(int);
static channel_desc (*p_hipCreateChannelDesc)(int, int, int, int, int);
static ptr (*p___hipRegisterFatBinary)(cptr);
static void (*p___hipUnregisterFatBinary)(ptr);
static void (*p___hipRegisterFunction)(ptr, cptr, ptr, cptr, unsigned, ptr, ptr, ptr, ptr, ptr);
static void (*p___hipRegisterVar)(ptr, ptr, ptr, ptr, int, size_t, int, int);

const char *WIN w_hipGetErrorName(int error) { return p_hipGetErrorName ? p_hipGetErrorName(error) : "hipErrorNoDevice"; }

const char *WIN w_hipGetErrorString(int error) { return p_hipGetErrorString ? p_hipGetErrorString(error) : "no HIP runtime"; }

channel_desc WIN w_hipCreateChannelDesc(int x, int y, int z, int w, int kind) {
    channel_desc desc = {x, y, z, w, kind};
    return p_hipCreateChannelDesc ? p_hipCreateChannelDesc(x, y, z, w, kind) : desc;
}

ptr WIN w___hipRegisterFatBinary(cptr data) {
    static ptr none;
    return p___hipRegisterFatBinary ? p___hipRegisterFatBinary(data) : &none;
}

void WIN w___hipUnregisterFatBinary(ptr modules) {
    if (p___hipUnregisterFatBinary)
        p___hipUnregisterFatBinary(modules);
}

void WIN w___hipRegisterFunction(ptr modules, cptr host, ptr device, cptr name, unsigned threads, ptr tid, ptr bid,
                                 ptr block, ptr grid, ptr wsize) {
    if (p___hipRegisterFunction)
        p___hipRegisterFunction(modules, host, device, name, threads, tid, bid, block, grid, wsize);
}

void WIN w___hipRegisterVar(ptr modules, ptr var, ptr host, ptr device, int external, size_t size, int constant,
                            int global) {
    if (p___hipRegisterVar)
        p___hipRegisterVar(modules, var, host, device, external, size, constant, global);
}

static void load(void) {
    static const char *const names[] = {"libamdhip64.so.7", "/opt/rocm/lib/libamdhip64.so.7",
                                        "libamdhip64.so.6", "/opt/rocm/lib/libamdhip64.so.6"};
    void *lib = NULL;
    for (unsigned i = 0; !lib && i < sizeof names / sizeof *names; i++)
        lib = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        fprintf(stderr, "premierenux-hip: no Linux HIP runtime, Sapphire renders on the CPU: %s\n", dlerror());
        return;
    }
    if (!dlopen("libhipfft.so.0", RTLD_NOW | RTLD_LOCAL) && !dlopen("/opt/rocm/lib/libhipfft.so.0", RTLD_NOW | RTLD_LOCAL)) {
        fprintf(stderr, "premierenux-hip: no Linux hipFFT, Sapphire renders on the CPU: %s\n", dlerror());
        return;
    }
#define FIND(name, ...) p_##name = (__typeof__(p_##name))dlsym(lib, #name);
    CALLS(FIND)
    FIND(hipGetErrorName)
    FIND(hipGetErrorString)
    FIND(hipCreateChannelDesc)
    FIND(__hipRegisterFatBinary)
    FIND(__hipUnregisterFatBinary)
    FIND(__hipRegisterFunction)
    FIND(__hipRegisterVar)
    fprintf(stderr, "premierenux-hip: Sapphire uses the Linux HIP runtime\n");
}

int WIN DllMain(void *module, unsigned why, void *reserved) {
    (void)module;
    (void)reserved;
    if (why == 1)  // DLL_PROCESS_ATTACH
        load();
    return 1;
}
