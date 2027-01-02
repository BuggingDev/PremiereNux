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
 *
 * Two more things stand between Premiere and the card once the platform is accepted:
 * - Premiere reads the graphics level of an AMD card (GFXIP, 10.3 for an RX 6700 XT) with cl_amd_device_attribute_query.
 *   Rusticl does not have that extension, the level stays unknown, and Premiere renders in software without a message
 *   (GPUSniffer.exe: "Not chosen because it isn't initialized"). The level comes from the kernel's list of compute
 *   devices here. A driver that has the extension answers by itself.
 * - Premiere makes its queue with clCreateCommandQueueWithProperties, which Wine's opencl.dll lacks.
 *   scripts/opencl_queue.py adds the name there and lets it call clCreateCommandQueue: the "flags" that arrive here are
 *   then the address of a property list.
 * Without that name in opencl.dll Premiere ends at the call, so the first point takes effect only when the launcher has
 * found it and set PRNUX_OPENCL_QUEUE=1.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <glob.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int cl_int;
typedef unsigned int cl_uint;
typedef void *cl_platform_id;
typedef cl_int (*get_platform_info_fn)(cl_platform_id, cl_uint, size_t, void *, size_t *);
typedef void *cl_device_id;
typedef cl_int (*get_device_info_fn)(cl_device_id, cl_uint, size_t, void *, size_t *);
typedef void *(*create_queue_fn)(void *, cl_device_id, uint64_t, cl_int *);
typedef void *(*create_program_fn)(void *, cl_uint, const char **, const size_t *, cl_int *);
typedef void *(*create_queue_list_fn)(void *, cl_device_id, const uint64_t *, cl_int *);

enum {
    CL_PLATFORM_VERSION = 0x0901,
    CL_PLATFORM_NAME = 0x0902,
    CL_PLATFORM_VENDOR = 0x0903,
    CL_DEVICE_VENDOR_ID = 0x1001,
    CL_DEVICE_EXTENSIONS = 0x1030,
    CL_DEVICE_SIMD_INSTRUCTION_WIDTH_AMD = 0x4042,
    CL_DEVICE_GFXIP_MAJOR_AMD = 0x404a,
    CL_DEVICE_GFXIP_MINOR_AMD = 0x404b,
    CL_DEVICE_PCI_BUS_INFO_KHR = 0x410f,
    CL_INVALID_VALUE = -30,
    CL_PLATFORM_NOT_FOUND_KHR = -1001
};
#define AMD_QUERY "cl_amd_device_attribute_query"

/* the function of the system's OpenCL loader, which Wine has opened outside the reach of RTLD_NEXT */
static void *real(const char *name) {
    void *lib = dlopen("libOpenCL.so.1", RTLD_LAZY);
    return lib ? dlsym(lib, name) : dlsym(RTLD_NEXT, name);
}

static get_platform_info_fn real_get_platform_info(void) {
    static get_platform_info_fn fn;
    if (!fn) fn = (get_platform_info_fn)real("clGetPlatformInfo");
    return fn;
}

static get_device_info_fn real_get_device_info(void) {
    static get_device_info_fn fn;
    if (!fn) fn = (get_device_info_fn)real("clGetDeviceInfo");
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
    if (!real) return CL_PLATFORM_NOT_FOUND_KHR;
    return real(platform, name, size, value, ret);
}

/* The extensions of an AMD device that lacks cl_amd_device_attribute_query, with room for its name; NULL for others */
static char *extensions_without_amd_query(get_device_info_fn info, cl_device_id device) {
    cl_uint vendor = 0;
    size_t size = 0;
    const char *queue = getenv("PRNUX_OPENCL_QUEUE");
    if (!queue || strcmp(queue, "1")) return NULL;
    if (info(device, CL_DEVICE_VENDOR_ID, sizeof vendor, &vendor, NULL) || vendor != 0x1002) return NULL;
    if (info(device, CL_DEVICE_EXTENSIONS, 0, NULL, &size) || !size) return NULL;
    char *list = calloc(1, size + sizeof " " AMD_QUERY);
    if (list && (info(device, CL_DEVICE_EXTENSIONS, size, list, NULL) || strstr(list, AMD_QUERY))) {
        free(list);
        list = NULL;
    }
    return list;
}

/* gfx_target_version of the kernel's compute device at the same PCI place, or of the first AMD one: 100301 is gfx1031 */
static unsigned graphics_level(get_device_info_fn info, cl_device_id device) {
    cl_uint pci[4]; /* domain, bus, device, function */
    int known = !info(device, CL_DEVICE_PCI_BUS_INFO_KHR, sizeof pci, pci, NULL);
    unsigned first = 0, found = 0;
    glob_t nodes;
    if (glob("/sys/class/kfd/kfd/topology/nodes/*/properties", 0, NULL, &nodes)) return 0;
    for (size_t i = 0; i < nodes.gl_pathc && !found; i++) {
        FILE *f = fopen(nodes.gl_pathv[i], "r");
        char key[64];
        unsigned long long value, level = 0, place = 0, domain = 0, vendor = 0;
        if (!f) continue;
        while (fscanf(f, "%63s %llu", key, &value) == 2) {
            if (!strcmp(key, "gfx_target_version")) level = value;
            else if (!strcmp(key, "location_id")) place = value;
            else if (!strcmp(key, "domain")) domain = value;
            else if (!strcmp(key, "vendor_id")) vendor = value;
        }
        fclose(f);
        if (!level || vendor != 0x1002) continue;
        if (!first) first = (unsigned)level;
        if (known && domain == pci[0] && place == (pci[1] << 8 | pci[2] << 3 | pci[3])) found = (unsigned)level;
    }
    globfree(&nodes);
    return found ? found : first;
}

__attribute__((visibility("default")))
cl_int clGetDeviceInfo(cl_device_id device, cl_uint name, size_t size, void *value, size_t *ret) {
    get_device_info_fn info = real_get_device_info();
    if (!info) return CL_PLATFORM_NOT_FOUND_KHR;
    if (name != CL_DEVICE_EXTENSIONS && name != CL_DEVICE_SIMD_INSTRUCTION_WIDTH_AMD &&
        name != CL_DEVICE_GFXIP_MAJOR_AMD && name != CL_DEVICE_GFXIP_MINOR_AMD)
        return info(device, name, size, value, ret);
    char *list = extensions_without_amd_query(info, device);
    unsigned level = list ? graphics_level(info, device) : 0;
    cl_int result;
    if (!level) {
        result = info(device, name, size, value, ret);
    } else if (name == CL_DEVICE_EXTENSIONS) {
        size_t n = strlen(list);
        strcpy(list + n, n && list[n - 1] != ' ' ? " " AMD_QUERY : AMD_QUERY);
        result = put_string(value, size, ret, list);
    } else {
        cl_uint number = name == CL_DEVICE_GFXIP_MAJOR_AMD ? level / 10000 :
                         name == CL_DEVICE_GFXIP_MINOR_AMD ? level / 100 % 100 : 1;
        if (ret) *ret = sizeof number;
        result = value && size < sizeof number ? CL_INVALID_VALUE : 0;
        if (value && !result) memcpy(value, &number, sizeof number);
    }
    free(list);
    return result;
}

/* Flags are single low bits; no address of a Windows program is below 0x10000. */
__attribute__((visibility("default")))
void *clCreateCommandQueue(void *context, cl_device_id device, uint64_t flags, cl_int *error) {
    if (flags >= 0x10000) {
        create_queue_list_fn with_list = (create_queue_list_fn)real("clCreateCommandQueueWithProperties");
        if (with_list) return with_list(context, device, (const uint64_t *)(uintptr_t)flags, error);
    } else {
        create_queue_fn with_flags = (create_queue_fn)real("clCreateCommandQueue");
        if (with_flags) return with_flags(context, device, flags, error);
    }
    if (error) *error = CL_INVALID_VALUE;
    return NULL;
}

/* One of Premiere's programs (GPUFoundation's memory copies, CopyMemory2DKernel) hands an int pointer to a function that
 * takes a float pointer. AMD's compiler accepts that, clang 20 and later stop with an error, and without these copies no
 * frame is finished: the Program monitor stays black. Rusticl refuses -Wno options, so the source gets a line for it. */
#define RELAX "#pragma clang diagnostic ignored \"-Wincompatible-pointer-types\"\n#line 1\n"

__attribute__((visibility("default")))
void *clCreateProgramWithSource(void *context, cl_uint count, const char **strings, const size_t *lengths, cl_int *error) {
    create_program_fn create = (create_program_fn)real("clCreateProgramWithSource");
    const char **text = NULL;
    size_t *sizes = NULL;
    void *program = NULL;
    if (!create) {
        if (error) *error = CL_INVALID_VALUE;
        return NULL;
    }
    if (count && strings && (text = malloc((count + 1) * sizeof *text)) && (sizes = malloc((count + 1) * sizeof *sizes))) {
        text[0] = RELAX;
        sizes[0] = sizeof RELAX - 1;
        for (cl_uint i = 0; i < count; i++) {
            text[i + 1] = strings[i];
            sizes[i + 1] = lengths ? lengths[i] : 0; /* 0: the string ends with a NUL */
        }
        program = create(context, count + 1, text, sizes, error);
    } else {
        program = create(context, count, strings, lengths, error);
    }
    free(text);
    free(sizes);
    return program;
}
