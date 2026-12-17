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
 * It also mends file lists whose lines end in LF alone, as Chromium and Electron programs send them. Wine's X11 driver
 * splits a text/uri-list only at CR LF (dlls/winex11.drv/clipboard.c, uri_list_to_drop_files) and makes one wrong file
 * name of such a list, so the library wraps XGetWindowProperty and gives the driver CR LF lines. Only a whole
 * text/uri-list read in one call, with no CR in it, is changed.
 *
 * On Xwayland it also has a read of the screen get the X windows on it (screen_read.h): Wine's X11 driver read the
 * screen as black there, and so did Premiere's eyedroppers.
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
#include <stdlib.h>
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
typedef int (*get_property_fn)(void *display, unsigned long window, unsigned long property, long offset, long length,
                               int delete, unsigned long req_type, unsigned long *type, int *format,
                               unsigned long *nitems, unsigned long *bytes_after, unsigned char **data);
typedef int (*x_free_fn)(void *data);

static message_call_fn real_message_call;
static get_property_fn real_get_property;
static x_free_fn x_free;
static intern_atom_fn intern_atom;
static int data_key = -1;
static int reported_missing, reported_unknown, reported_used, reported_property, reported_mended;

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

/* a function of libX11.so.6, looked up once */
static void *x11_function(void **cache, const char *name)
{
    void *fn = __atomic_load_n(cache, __ATOMIC_ACQUIRE);

    if (fn) return fn;
    if (!(fn = dlsym(RTLD_NEXT, name))) fn = loaded_symbol("libX11.so.6", name);
    if (fn) __atomic_store_n(cache, fn, __ATOMIC_RELEASE);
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
    if (!(intern = x11_function((void **)&intern_atom, "XInternAtom"))) return NULL;
    if (event.message_type != intern(copy.display, "XdndDrop", 1)) return NULL;
    return data;
}

/* Gives a text/uri-list with LF line ends CR LF ones. A list that has a CR, or that starts with LF (a piece of a
 * list sent in parts), stays as it is. */
static void mend_uri_list(void *display, unsigned long type, unsigned long *nitems, unsigned char **data)
{
    unsigned long size = *nitems, lines = 0, i, j;
    unsigned char *in = *data, *out;
    intern_atom_fn intern;
    x_free_fn free_data;

    if (in[0] == '\n' || memchr(in, '\r', size)) return;
    for (i = 0; i < size; i++) lines += in[i] == '\n';
    if (!lines) return;
    if (!(intern = x11_function((void **)&intern_atom, "XInternAtom")) || type != intern(display, "text/uri-list", 1))
        return;
    if (!(free_data = x11_function((void **)&x_free, "XFree")) || !(out = malloc(size + lines + 1))) return;
    for (i = j = 0; i < size; i++)
    {
        if (in[i] == '\n') out[j++] = '\r';
        out[j++] = in[i];
    }
    out[j] = 0; /* as Xlib does */
    free_data(in);
    *data = out;
    *nitems = j;
    report(&reported_mended, "a file list with LF line ends was given CR LF ones");
}

EXPORT int XGetWindowProperty(void *display, unsigned long window, unsigned long property, long offset, long length,
                              int delete, unsigned long req_type, unsigned long *type, int *format,
                              unsigned long *nitems, unsigned long *bytes_after, unsigned char **data)
{
    get_property_fn get = x11_function((void **)&real_get_property, "XGetWindowProperty");
    int ret;

    if (!get)
    {
        report(&reported_property, "XGetWindowProperty of libX11.so.6 not found");
        return 17; /* BadImplementation */
    }
    ret = get(display, window, property, offset, length, delete, req_type, type, format, nitems, bytes_after, data);
    if (!ret && !offset && !*bytes_after && *format == 8 && *nitems && *data)
        mend_uri_list(display, *type, nitems, data);
    return ret;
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

#include "monitor_strip.h"
#include "screen_read.h"
