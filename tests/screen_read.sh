#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks the screen reads of x11-drop/premierenux_drop.so on a virtual X server (Xvfb): a copy from the root window into
# a pixmap, as Wine's X11 driver makes one when XGetImage of the root window fails, gets the windows on the root window,
# the upper one where two overlap, and leaves out windows that take only input; a window in a frame of 32 bits (as
# window managers put around windows) comes in without its frame. With PRNUX_SCREEN_READ=0 the copy stays as the X
# server makes it. Skipped without a C compiler, Xvfb or the headers of libX11.
#   tests/screen_read.sh
set -eu
cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" > /dev/null 2>&1 && break; done
fi
command -v "$CC" > /dev/null 2>&1 || { echo "screen_read: skipped (no C compiler)"; exit 0; }
command -v Xvfb > /dev/null 2>&1 || { echo "screen_read: skipped (no Xvfb)"; exit 0; }
t=$(mktemp -d)
xvfb=
cleanup() {
    if [ -n "$xvfb" ]; then
        kill "$xvfb" 2> /dev/null || true
        wait "$xvfb" 2> /dev/null || true
    fi
    rm -rf "$t"
}
trap cleanup EXIT
cat > "$t/main.c" <<'C'
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <stdio.h>
#include <unistd.h>

static void window(Display *d, int x, int y, unsigned int class, unsigned long pixel)
{
    XSetWindowAttributes a;
    a.background_pixel = pixel;
    a.override_redirect = True;
    XMapWindow(d, XCreateWindow(d, DefaultRootWindow(d), x, y, 40, 30, 0, CopyFromParent, class, CopyFromParent,
                                (class == InputOutput ? CWBackPixel : 0) | CWOverrideRedirect, &a));
}

/* a frame of 32 bits at (90, 60) of the root window, 50 x 40, with a yellow window of 24 bits at (5, 5) in it, 30 x 20;
 * 0 when the X server has no visual of 32 bits */
static int frame(Display *d)
{
    XSetWindowAttributes a;
    XVisualInfo info;
    Window w;

    if (!XMatchVisualInfo(d, DefaultScreen(d), 32, TrueColor, &info)) return 0;
    a.background_pixel = 0xffff00ff;
    a.border_pixel = 0;
    a.override_redirect = True;
    a.colormap = XCreateColormap(d, DefaultRootWindow(d), info.visual, AllocNone);
    w = XCreateWindow(d, DefaultRootWindow(d), 90, 60, 50, 40, 0, 32, InputOutput, info.visual,
                      CWBackPixel | CWBorderPixel | CWColormap | CWOverrideRedirect, &a);
    a.background_pixel = 0xffff00;
    a.colormap = DefaultColormap(d, DefaultScreen(d));
    XMapWindow(d, XCreateWindow(d, w, 5, 5, 30, 20, 0, DefaultDepth(d, DefaultScreen(d)), InputOutput,
                                DefaultVisual(d, DefaultScreen(d)), CWBackPixel | CWBorderPixel | CWColormap, &a));
    XMapWindow(d, w);
    return 1;
}

/* copies (x, y, 60, 50) of the root window to (5, 5) of a green pixmap and prints the pixels at the points given */
static void copy(Display *d, int x, int y, const int *points, int count)
{
    Pixmap p = XCreatePixmap(d, DefaultRootWindow(d), 100, 80, DefaultDepth(d, DefaultScreen(d)));
    GC gc = XCreateGC(d, p, 0, NULL);
    XImage *image;
    int i;

    XSetForeground(d, gc, 0x00ff00);
    XFillRectangle(d, p, gc, 0, 0, 100, 80);
    XCopyArea(d, DefaultRootWindow(d), p, gc, x, y, 60, 50, 5, 5);
    image = XGetImage(d, p, 0, 0, 100, 80, AllPlanes, ZPixmap);
    for (i = 0; i < count; i++) printf("%06lx ", XGetPixel(image, points[2 * i], points[2 * i + 1]) & 0xffffff);
    XDestroyImage(image);
    XFreeGC(d, gc);
    XFreePixmap(d, p);
}

int main(void)
{
    /* points of the pixmap. The red window covers (10, 10) to (50, 40) of the root window, the blue one (30, 20) to
     * (70, 50); the first copy puts root (x, y) at (x + 5, y + 5), the second at (x - 15, y - 10). In order: in the red
     * window alone, where the blue one lies over it, in the blue one alone, in neither (black root), and, in the
     * first, outside the copy (green) */
    static const int at_origin[] = {25, 20, 40, 30, 60, 25, 12, 50, 2, 2};
    static const int moved[] = {10, 10, 25, 20, 45, 15, 5, 45};
    /* the third copy puts root (x, y) at (x - 75, y - 45): in the window in the frame, in the frame beside it, and on
     * the root window beside the frame */
    static const int framed[] = {25, 25, 55, 45, 10, 10};
    Display *d = XOpenDisplay(NULL);
    int framed_ok;

    if (!d) return 2;
    window(d, 10, 10, InputOutput, 0xff0000);
    window(d, 30, 20, InputOutput, 0x0000ff);
    window(d, 0, 0, InputOnly, 0);
    framed_ok = frame(d);
    XSync(d, False);
    usleep(200000);
    copy(d, 0, 0, at_origin, 5);
    printf("| ");
    copy(d, 20, 15, moved, 4);
    printf("| ");
    if (framed_ok) copy(d, 80, 50, framed, 3);
    else printf("no visual of 32 bits ");
    printf("\n");
    return 0;
}
C
cflags=$(pkg-config --cflags x11 2> /dev/null || true)
libs=$(pkg-config --libs x11 2> /dev/null || echo -lX11)
# shellcheck disable=SC2086
"$CC" -O2 -Wall -o "$t/main" "$t/main.c" $cflags $libs 2> "$t/cc.log" || {
    echo "screen_read: skipped (no headers of libX11: $(head -n 1 "$t/cc.log"))"; exit 0; }
CC=$CC bash x11-drop/build.sh "$t/premierenux_drop.so" > /dev/null
# Automatic display probing can unlink the desktop's X sockets when a sandbox
# blocks bind(). Give Xvfb a single unused high display and let it take the lock.
for _ in {1..32}; do
    number=$((1000 + RANDOM))
    lock="/tmp/.X$number-lock"
    socket="/tmp/.X11-unix/X$number"
    if [[ ! -e $lock && ! -L $lock && ! -e $socket && ! -L $socket ]]; then break; fi
    number=
done
[ -n "$number" ] || { echo "screen_read: no free test display"; exit 1; }
export DISPLAY=":$number"
# This test uses only Xlib. Loading a GLX driver can fail on machines without GPU access.
Xvfb "$DISPLAY" -screen 0 160x120x24 -br -nolisten tcp -extension GLX 2> "$t/xvfb.log" &
xvfb=$!
owner=
for _ in {1..50}; do
    kill -0 "$xvfb" 2> /dev/null || break
    if [[ -S $socket && -f $lock ]] && read -r owner < "$lock" && [[ $owner == "$xvfb" ]]; then break; fi
    sleep 0.1
done
if [[ ! -S $socket || $owner != "$xvfb" ]] || ! kill -0 "$xvfb" 2> /dev/null; then
    cat "$t/xvfb.log"
    echo "screen_read: FAILED (Xvfb did not start)"
    exit 1
fi
failed=0
check() {
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2, expected $3"; failed=1; fi
}
got=$(LD_PRELOAD="$t/premierenux_drop.so" "$t/main" 2> "$t/stderr")
case "$got" in *"no visual of 32 bits"*) echo "screen_read: the frame of 32 bits skipped (no such visual)" ;; esac
check "the copy has the windows, the upper one on top, and the window in a frame of 32 bits" "${got%%no visual*}" \
    "ff0000 0000ff 0000ff 000000 00ff00 | ff0000 0000ff 0000ff 000000 | $(case "$got" in
        *"no visual"*) ;; *) echo "ffff00 00ff00 000000 " ;; esac)"
grep -qx 'premierenux_drop: a read of the screen got the X windows on it' "$t/stderr" ||
    { cat "$t/stderr"; echo "FAIL the log line"; failed=1; }
plain="00ff00 00ff00 00ff00 000000 00ff00 | 00ff00 00ff00 00ff00 000000 | 00ff00 00ff00 000000 "
got=$(PRNUX_SCREEN_READ=0 LD_PRELOAD="$t/premierenux_drop.so" "$t/main")
case "$got" in *"no visual"*) plain="${plain%| *}| no visual of 32 bits " ;; esac
check "PRNUX_SCREEN_READ=0: the X server's copy, without the windows" "$got" "$plain"
got=$("$t/main")
check "without the library the same" "$got" "$plain"
[ "$failed" = 0 ] || { echo "screen_read: FAILED"; exit 1; }
echo "screen_read: passed"
