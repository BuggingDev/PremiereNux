/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * premierenux_drop.so lets a dialog that Premiere opens for dropped files take clicks and keys under Wine's X11 driver.
 * launch_premiere.sh loads it into Wine with LD_PRELOAD.
 *
 * When a file manager drops files on a window, Wine's X11 driver passes the drop to the program from inside its handler
 * for the XdndDrop message. While a handler runs, the thread reads no further X events (dlls/winex11.drv/event.c,
 * X11DRV_ProcessEvents: "don't process nested events"). Premiere imports the files in IDropTarget::Drop and can open a
 * modal dialog there, such as "File Import Failure". That dialog gets no clicks or keys and does not answer the window
 * manager's ping, so the desktop reports Premiere as not responding until it is killed. A dialog opened in Drop works
 * on Windows.
 *
 * This library wraps the call that delivers the drop: NtUserMessageCall with NtUserDragDropCall and WINE_DRAG_DROP_DROP.
 * For the length of that call it clears the driver's record of the event being handled, so the dialog's message loop
 * reads X events again, and then puts the record back. The record is in winex11's per-thread data, which is reached
 * through a pthread key. The library takes the key whose data holds this thread's display and, as the event being
 * handled, an XdndDrop message for that display. If no key passes these checks, the drop is left as it is.
 *
 * Checked with Wine 11.17 (staging-tkg). Wine's own calls pass through unchanged.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <limits.h>
#include <link.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/uio.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))

/* include/ntuser.h (Wine 11.17) */
#define NT_USER_DRAG_DROP_CALL 0x0307
#define WINE_DRAG_DROP_DROP 3

/* X11/X.h, and the first members of XClientMessageEvent in X11/Xlib.h */
#define X_CLIENT_MESSAGE 33
struct client_message
{
    int type;
    unsigned long serial;
    int send_event;
    void *display;
    unsigned long window;
    unsigned long message_type;
    int format;
};

#include "media_drop.h"

/* the first members of struct x11drv_thread_data in dlls/winex11.drv/x11drv.h */
struct thread_data
{
    void *display;
    void *current_event;
};

typedef intptr_t (*message_call_fn)(void *hwnd, unsigned int msg, uintptr_t wparam, intptr_t lparam,
                                    void *result_info, unsigned int type, int ansi);
typedef unsigned long (*intern_atom_fn)(void *display, const char *name, int only_if_exists);

static message_call_fn real_message_call;
static intern_atom_fn intern_atom;
static int data_key = -1;
static int reported_missing, reported_unknown, reported_used;

/* one line per process and kind, for the launcher's log */
static void report(int *done, const char *text)
{
    if (!__atomic_exchange_n(done, 1, __ATOMIC_RELAXED)) fprintf(stderr, "premierenux_drop: %s\n", text);
}

/* reads memory that may not be mapped, without a fault */
static int read_memory(void *dst, const void *src, size_t size)
{
    struct iovec local = {dst, size}, remote = {(void *)src, size};
    return process_vm_readv(getpid(), &local, 1, &remote, 1, 0) == (ssize_t)size;
}

struct lookup
{
    const char *base;
    const char *path;
};

static int match_base(struct dl_phdr_info *info, size_t size, void *arg)
{
    struct lookup *lookup = arg;
    const char *slash = strrchr(info->dlpi_name, '/');
    (void)size;
    if (!slash || strcmp(slash + 1, lookup->base)) return 0;
    lookup->path = info->dlpi_name;
    return 1;
}

/* a symbol of a library that is already loaded; Wine loads its own libraries outside the global scope */
static void *loaded_symbol(const char *base, const char *name)
{
    struct lookup lookup = {base, NULL};
    void *lib, *sym = NULL;

    if (!dl_iterate_phdr(match_base, &lookup) || !(lib = dlopen(lookup.path, RTLD_NOW | RTLD_NOLOAD))) return NULL;
    sym = dlsym(lib, name);
    dlclose(lib);
    return sym;
}

static message_call_fn message_call(void)
{
    message_call_fn fn = __atomic_load_n(&real_message_call, __ATOMIC_ACQUIRE);

    if (fn) return fn;
    if (!(fn = (message_call_fn)dlsym(RTLD_NEXT, "NtUserMessageCall")))
        fn = (message_call_fn)loaded_symbol("win32u.so", "NtUserMessageCall");
    if (fn) __atomic_store_n(&real_message_call, fn, __ATOMIC_RELEASE);
    return fn;
}

/* the winex11 data of this thread if it is handling an XdndDrop message, else NULL */
static struct thread_data *drop_data(int key)
{
    struct thread_data *data = pthread_getspecific((pthread_key_t)key), copy;
    struct client_message event;
    intern_atom_fn intern;

    if (!data || ((uintptr_t)data & (sizeof(void *) - 1)) || !read_memory(&copy, data, sizeof(copy))) return NULL;
    if (!copy.display || !copy.current_event || !read_memory(&event, copy.current_event, sizeof(event))) return NULL;
    if (event.type != X_CLIENT_MESSAGE || event.display != copy.display || event.format != 32) return NULL;
    if (!(intern = __atomic_load_n(&intern_atom, __ATOMIC_ACQUIRE)))
    {
        if (!(intern = (intern_atom_fn)loaded_symbol("libX11.so.6", "XInternAtom"))) return NULL;
        __atomic_store_n(&intern_atom, intern, __ATOMIC_RELEASE);
    }
    if (event.message_type != intern(copy.display, "XdndDrop", 1)) return NULL;
    return data;
}

static struct thread_data *find_drop_data(void)
{
    struct thread_data *data;
    int key = __atomic_load_n(&data_key, __ATOMIC_RELAXED);

    if (key >= 0 && (data = drop_data(key))) return data;
    for (key = 0; key < PTHREAD_KEYS_MAX; key++)
    {
        if (!(data = drop_data(key))) continue;
        __atomic_store_n(&data_key, key, __ATOMIC_RELAXED);
        return data;
    }
    return NULL;
}

EXPORT intptr_t NtUserMessageCall(void *hwnd, unsigned int msg, uintptr_t wparam, intptr_t lparam, void *result_info,
                                  unsigned int type, int ansi)
{
    message_call_fn call = message_call();
    struct thread_data *data;
    void *event;
    intptr_t ret;

    if (!call)
    {
        report(&reported_missing, "NtUserMessageCall of win32u.so not found");
        return 0;
    }
    if (type == NT_USER_DRAG_DROP_CALL && msg != WINE_DRAG_DROP_DROP)
        remember_media(msg, wparam, lparam);
    if (type != NT_USER_DRAG_DROP_CALL || msg != WINE_DRAG_DROP_DROP)
        return call(hwnd, msg, wparam, lparam, result_info, type, ansi);
    if (!(data = find_drop_data()))
    {
        clear_media();
        report(&reported_unknown, "drop left as it is: the X11 driver's data was not recognized");
        return call(hwnd, msg, wparam, lparam, result_info, type, ansi);
    }
    report(&reported_used, "a dialog opened by a file drop gets input");
    event = data->current_event;
    data->current_event = NULL;
    int queued = queue_media(event);
    clear_media();
    if (queued)
    {
        call(NULL, 1, 0, 0, NULL, type, 0); /* Wine releases the original drag object on LEAVE */
        ret = 1; /* DROPEFFECT_COPY */
    }
    else ret = call(hwnd, msg, wparam, lparam, result_info, type, ansi);
    data->current_event = event;
    return ret;
}
