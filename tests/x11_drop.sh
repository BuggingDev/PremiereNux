#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks x11-drop/premierenux_drop.so without Wine or X: stand-ins for win32u.so and libX11.so.6, loaded the way Wine loads
# its libraries (outside the global scope), report what the driver's calls see.
#   tests/x11_drop.sh
set -eu
cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" > /dev/null 2>&1 && break; done
fi
command -v "$CC" > /dev/null 2>&1 || { echo "x11_drop: skipped (no C compiler)"; exit 0; }
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
CC=$CC bash x11-drop/build.sh "$t/premierenux_drop.so" > /dev/null
mkdir "$t/lib"

# win32u.so: NtUserMessageCall returns the event that the X11 driver's thread data names while it runs
cat > "$t/win32u.c" <<'EOF'
#include <stdint.h>
struct thread_data { void *display; void *current_event; };
__attribute__((visibility("default"))) struct thread_data *test_data;
__attribute__((visibility("default"))) intptr_t NtUserMessageCall(void *hwnd, unsigned int msg, uintptr_t wparam,
    intptr_t lparam, void *result_info, unsigned int type, int ansi)
{
    (void)hwnd; (void)msg; (void)wparam; (void)lparam; (void)result_info; (void)type; (void)ansi;
    return (intptr_t)test_data->current_event;
}
EOF
# libX11.so.6: XdndDrop is atom 77, text/uri-list 90; XGetWindowProperty returns a copy of test_property
cat > "$t/x11.c" <<'EOF'
#include <stdlib.h>
#include <string.h>
#define EXPORT __attribute__((visibility("default")))
EXPORT const char *test_property;
EXPORT unsigned long test_type = 90, test_after;
EXPORT int test_format = 8, test_frees;
EXPORT unsigned long XInternAtom(void *display, const char *name, int only_if_exists)
{
    (void)display; (void)only_if_exists;
    return !strcmp(name, "XdndDrop") ? 77 : !strcmp(name, "text/uri-list") ? 90 : 0;
}
EXPORT int XGetWindowProperty(void *display, unsigned long window, unsigned long property, long offset, long length,
    int delete, unsigned long req_type, unsigned long *type, int *format, unsigned long *nitems,
    unsigned long *bytes_after, unsigned char **data)
{
    (void)display; (void)window; (void)property; (void)offset; (void)length; (void)delete; (void)req_type;
    *type = test_type; *format = test_format; *bytes_after = test_after;
    *nitems = strlen(test_property);
    *data = (unsigned char *)strdup(test_property);
    return 0;
}
EXPORT int XFree(void *data)
{
    test_frees++;
    free(data);
    return 1;
}
EOF
cat > "$t/main.c" <<'EOF'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
struct thread_data { void *display; void *current_event; };
struct client_message { int type; unsigned long serial; int send_event; void *display; unsigned long window;
                        unsigned long message_type; int format; };
typedef intptr_t (*call_fn)(void *, unsigned int, uintptr_t, intptr_t, void *, unsigned int, int);
typedef int (*property_fn)(void *, unsigned long, unsigned long, long, long, int, unsigned long, unsigned long *, int *,
                           unsigned long *, unsigned long *, unsigned char **);
static int failed;
static void expect(const char *what, intptr_t got, intptr_t want)
{
    printf("%s %s\n", got == want ? "ok  " : "FAIL", what);
    failed |= got != want;
}
static void *x11;
/* reads test_property through the library as the X11 driver does, and compares what it gets with want */
static void expect_property(const char *what, const char *property, long offset, const char *want)
{
    unsigned long type, nitems, after;
    unsigned char *data;
    int format, ok;
    *(const char **)dlsym(x11, "test_property") = property;
    ok = !((property_fn)dlsym(RTLD_DEFAULT, "XGetWindowProperty"))(0, 1, 2, offset, 0x3fffffff, 0, 0, &type, &format,
                                                                    &nitems, &after, &data);
    ok = ok && nitems == strlen(want) && !memcmp(data, want, nitems) && !data[nitems];
    printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    failed |= !ok;
    free(data);
}
int main(int argc, char **argv)
{
    void *win32u = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    call_fn call = (call_fn)dlsym(RTLD_DEFAULT, "NtUserMessageCall");
    int display, other[4] = {0};
    struct client_message event = {33, 1, 0, &display, 5, 77, 32};
    struct thread_data data = {&display, &event};
    pthread_key_t key;
    (void)argc;
    x11 = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    if (!win32u || !x11 || !call || call == (call_fn)dlsym(win32u, "NtUserMessageCall")) return 2;
    *(struct thread_data **)dlsym(win32u, "test_data") = &data;
    /* keys of other libraries: a pointer, values that are not pointers, an unmapped address */
    pthread_key_create(&key, NULL); pthread_setspecific(key, other);
    pthread_key_create(&key, NULL); pthread_setspecific(key, (void *)1);
    pthread_key_create(&key, NULL); pthread_setspecific(key, (void *)0x1000);
    pthread_key_create(&key, NULL); pthread_setspecific(key, &data);

    expect("the drop runs with no event marked", call(0, 3, 0, 0, 0, 0x307, 0), 0);
    expect("the mark is back after the drop", (intptr_t)data.current_event, (intptr_t)&event);
    expect("another drag-and-drop call passes unchanged", call(0, 2, 0, 0, 0, 0x307, 0), (intptr_t)&event);
    expect("another call passes unchanged", call(0, 3, 0, 0, 0, 0x2b1, 0), (intptr_t)&event);
    event.message_type = 78;
    expect("a drop with another message marked is left alone", call(0, 3, 0, 0, 0, 0x307, 0), (intptr_t)&event);
    event.message_type = 77; event.display = other;
    expect("a drop with another display is left alone", call(0, 3, 0, 0, 0, 0x307, 0), (intptr_t)&event);
    event.display = &display; event.type = 2;
    expect("a drop with a key event marked is left alone", call(0, 3, 0, 0, 0, 0x307, 0), (intptr_t)&event);
    event.type = 33;
    expect("the cached key works again", call(0, 3, 0, 0, 0, 0x307, 0), 0);

    expect_property("an LF file list gets CR LF", "file:///a%20b.mp4\nfile:///c.png\n", 0,
                    "file:///a%20b.mp4\r\nfile:///c.png\r\n");
    expect_property("an LF file list without a last LF", "#comment\nfile:///a.mov", 0, "#comment\r\nfile:///a.mov");
    expect("the X11 buffer is freed", *(int *)dlsym(x11, "test_frees"), 2);
    expect_property("a CR LF file list stays", "file:///a.mp4\r\nfile:///b.mp4\r\n", 0,
                    "file:///a.mp4\r\nfile:///b.mp4\r\n");
    expect_property("a list of one file stays", "file:///a.mp4", 0, "file:///a.mp4");
    expect_property("a part that starts with LF stays", "\nfile:///b.mp4\n", 0, "\nfile:///b.mp4\n");
    expect_property("a part read from an offset stays", "file:///a.mp4\nfile:///b.mp4\n", 4,
                    "file:///a.mp4\nfile:///b.mp4\n");
    *(unsigned long *)dlsym(x11, "test_after") = 4;
    expect_property("a list with more to read stays", "file:///a.mp4\nfile:///b.mp4\n", 0,
                    "file:///a.mp4\nfile:///b.mp4\n");
    *(unsigned long *)dlsym(x11, "test_after") = 0;
    *(unsigned long *)dlsym(x11, "test_type") = 91;
    expect_property("text of another type stays", "line one\nline two\n", 0, "line one\nline two\n");
    *(unsigned long *)dlsym(x11, "test_type") = 90;
    *(int *)dlsym(x11, "test_format") = 32;
    expect_property("32-bit data stays", "file:///a.mp4\nfile:///b.mp4\n", 0, "file:///a.mp4\nfile:///b.mp4\n");
    expect("no other buffer is freed", *(int *)dlsym(x11, "test_frees"), 2);
    return failed;
}
EOF
"$CC" -O2 -Wall -Wextra -fPIC -shared -fvisibility=hidden -o "$t/lib/win32u.so" "$t/win32u.c"
"$CC" -O2 -Wall -Wextra -fPIC -shared -fvisibility=hidden -Wl,-soname,libX11.so.6 -o "$t/lib/libX11.so.6" "$t/x11.c"
"$CC" -O2 -Wall -Wextra -pthread -o "$t/main" "$t/main.c" -ldl
LD_PRELOAD="$t/premierenux_drop.so" "$t/main" "$t/lib/win32u.so" "$t/lib/libX11.so.6" 2> "$t/stderr" || {
    cat "$t/stderr"; echo "x11_drop: FAILED"; exit 1; }
grep -qx 'premierenux_drop: a dialog opened by a file drop gets input' "$t/stderr" \
    && grep -qx "premierenux_drop: drop left as it is: the X11 driver's data was not recognized" "$t/stderr" \
    && grep -qx 'premierenux_drop: a file list with LF line ends was given CR LF ones' "$t/stderr" \
    || { cat "$t/stderr"; echo "x11_drop: FAILED (log lines)"; exit 1; }
echo "x11_drop: passed"
