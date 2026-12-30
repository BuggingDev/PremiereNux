/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * premierenux_opencl.so makes Mesa's Rusticl OpenCL platform look like AMD's OpenCL 2.0 platform to Premiere Pro.
 * GPUSniffer.exe, and with it Premiere's "Mercury Playback Engine GPU Acceleration (OpenCL)" renderer, rejects a
 * platform whose vendor is not AMD/NVIDIA/Intel ("GetCLInfo CL_PLATFORM_VENDOR check failed!"). Rusticl's platform
 * strings are "Mesa/X.org", "OpenCL 3.1 ..." and "rusticl", while the device under them is the real AMD GPU.
 * Loaded with LD_PRELOAD by launch_premiere.sh on an AMD GPU only; PRNUX_OPENCL=0 leaves it out.
 * Wine loads OpenCL with its own lookup, so dlsym(RTLD_NEXT) finds no real clGetPlatformInfo here; the platform
 * strings are answered directly, and other queries (extensions, profile) go to it when a driver exports it.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

typedef int cl_int;
typedef unsigned int cl_uint;
typedef void *cl_platform_id;
typedef cl_int (*get_platform_info_fn)(cl_platform_id, cl_uint, size_t, void *, size_t *);

enum {
    CL_PLATFORM_VERSION = 0x0901,
    CL_PLATFORM_NAME = 0x0902,
    CL_PLATFORM_VENDOR = 0x0903,
    CL_INVALID_VALUE = -30
};

static get_platform_info_fn real_get_platform_info(void) {
    static get_platform_info_fn fn;
    if (!fn) fn = (get_platform_info_fn)dlsym(RTLD_NEXT, "clGetPlatformInfo");
    return fn;
}

static cl_int put_string(void *value, size_t size, size_t *ret, const char *s) {
    size_t n = strlen(s) + 1;
    if (ret) *ret = n;
    if (value) {
        if (size < n) return CL_INVALID_VALUE;
        memcpy(value, s, n);
    }
    return 0;
}

__attribute__((visibility("default")))
cl_int clGetPlatformInfo(cl_platform_id platform, cl_uint name, size_t size, void *value, size_t *ret) {
    if (name == CL_PLATFORM_VENDOR || name == CL_PLATFORM_VERSION || name == CL_PLATFORM_NAME) {
        static int logged;
        if (!__atomic_exchange_n(&logged, 1, __ATOMIC_RELAXED)) {
            fprintf(stderr, "premierenux_opencl: OpenCL platform reported as AMD (OpenCL 2.0) for the OpenCL renderer\n");
        }
        if (name == CL_PLATFORM_VERSION) return put_string(value, size, ret, "OpenCL 2.0 AMD-APP (3110.6)");
        if (name == CL_PLATFORM_NAME) return put_string(value, size, ret, "AMD Accelerated Parallel Processing");
        return put_string(value, size, ret, "Advanced Micro Devices, Inc.");
    }
    get_platform_info_fn real = real_get_platform_info();
    if (!real) return -1001; /* CL_PLATFORM_NOT_FOUND_KHR */
    return real(platform, name, size, value, ret);
}
