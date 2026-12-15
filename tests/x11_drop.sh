#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks x11-drop/premierenux_drop.so without Wine or X: stand-ins for win32u.so and libX11.so.6, loaded the way Wine loads
# its libraries (outside the global scope), report what the driver's call sees.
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
# libX11.so.6: XdndDrop is atom 77
cat > "$t/x11.c" <<'EOF'
#include <string.h>
__attribute__((visibility("default"))) unsigned long XInternAtom(void *display, const char *name, int only_if_exists)
{
    (void)display; (void)only_if_exists;
    return strcmp(name, "XdndDrop") ? 0 : 77;
}
EOF
cat > "$t/main.c" <<'EOF'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
struct thread_data { void *display; void *current_event; };
struct client_message { int type; unsigned long serial; int send_event; void *display; unsigned long window;
                        unsigned long message_type; int format; };
typedef intptr_t (*call_fn)(void *, unsigned int, uintptr_t, intptr_t, void *, unsigned int, int);
static int failed;
static void expect(const char *what, intptr_t got, intptr_t want)
{
    printf("%s %s\n", got == want ? "ok  " : "FAIL", what);
    failed |= got != want;
}
int main(int argc, char **argv)
{
    void *win32u = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL), *x11 = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    call_fn call = (call_fn)dlsym(RTLD_DEFAULT, "NtUserMessageCall");
    int display, other[4] = {0};
    struct client_message event = {33, 1, 0, &display, 5, 77, 32};
    struct thread_data data = {&display, &event};
    pthread_key_t key;
    (void)argc;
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
    || { cat "$t/stderr"; echo "x11_drop: FAILED (log lines)"; exit 1; }
echo "x11_drop: passed"
