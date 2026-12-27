// SPDX-License-Identifier: GPL-3.0-or-later
// Move abandoned Wine popups below Premiere. Runs outside the editor.
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <xcb/xcb.h>
#ifdef HAVE_XCB_DAMAGE
#include <xcb/damage.h>
#endif

enum { SAMPLE_MS = 180, SETTLE_MS = 35, IDLE_MS = 2000, BATCH = 64 };
static xcb_connection_t *conn;
static xcb_window_t root;
static xcb_atom_t pid_atom;
static uint32_t pid;

static int64_t now_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static xcb_get_property_cookie_t owner(xcb_window_t w)
{
    return xcb_get_property(conn, 0, w, pid_atom, XCB_ATOM_CARDINAL, 0, 1);
}

static int ours(xcb_get_property_cookie_t cookie)
{
    xcb_get_property_reply_t *r = xcb_get_property_reply(conn, cookie, NULL);
    int ok = r && r->format == 32 && r->value_len == 1 && !r->bytes_after &&
             !memcmp(xcb_get_property_value(r), &pid, sizeof pid);
    free(r);
    return ok;
}

// Check the first WM_CLASS string (instance) and then the exact popup
// name. Only fetch these properties after verifying the process ID.
static int premiere(xcb_window_t w, int main_window)
{
    const char instance[] = "adobe premiere pro.exe", prefix[] = "Adobe Premiere - ";
    xcb_get_property_cookie_t cls = xcb_get_property(conn, 0, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 0, 64);
    xcb_get_property_cookie_t name = xcb_get_property(conn, 0, w, XCB_ATOM_WM_NAME, XCB_ATOM_ANY, 0, 64);
    xcb_get_property_reply_t *c = xcb_get_property_reply(conn, cls, NULL);
    xcb_get_property_reply_t *n = xcb_get_property_reply(conn, name, NULL);
    int match = 0;
    if (c && c->format == 8 && c->value_len >= sizeof instance &&
        !strncasecmp(xcb_get_property_value(c), instance, sizeof instance) && n && n->format == 8) {
        const char *s = xcb_get_property_value(n);
        if (main_window)
            match = n->value_len >= sizeof prefix - 1 && !memcmp(s, prefix, sizeof prefix - 1);
        else if (!n->bytes_after) {
            if (n->value_len == 14 && !memcmp(s, "OS_PopupWindow", 14)) match = 1;
            if (n->value_len == 17 && !memcmp(s, "Uploading File...", 17)) match = 2;
        }
    }
    free(c);
    free(n);
    return match;
}

static xcb_window_t focused(void)
{
    xcb_get_input_focus_reply_t *r = xcb_get_input_focus_reply(conn, xcb_get_input_focus(conn), NULL);
    xcb_window_t w = r ? r->focus : XCB_NONE;
    free(r);
    return w;
}

// A reparenting window manager puts its own frame in the root stack.
static xcb_window_t frame_of(xcb_window_t w)
{
    for (int depth = 0; depth < 8; depth++) {
        xcb_query_tree_reply_t *r = xcb_query_tree_reply(conn, xcb_query_tree(conn, w), NULL);
        if (!r) break;
        xcb_window_t parent = r->parent;
        free(r);
        if (parent == root) return w;
        if (!parent) break;
        w = parent;
    }
    return XCB_NONE;
}

// X11 on little-endian Linux, depth 24 or 32, BGRX. Never use the alpha
// or padding byte. A single lit interior pixel protects a real control.
static int black(xcb_window_t w, int x, int y, int width, int height)
{
    xcb_get_image_cookie_t cookie = xcb_get_image(conn, XCB_IMAGE_FORMAT_Z_PIXMAP, w,
                                                  x, y, width, height, UINT32_MAX);
    xcb_get_image_reply_t *image = xcb_get_image_reply(conn, cookie, NULL);
    int ok = -1;
    if (!image || (image->depth != 24 && image->depth != 32) ||
        xcb_get_image_data_length(image) != width * height * 4) goto out;
    ok = 0;
    const uint8_t *p = xcb_get_image_data(image);
    for (int j = 0; j < height; j++) {
        for (int i = 0; i < width; i++, p += 4) {
            if (!(p[0] | p[1] | p[2])) continue;
            if (width == 1 || (i >= 3 && i < width - 3 && j >= 3 && j < height - 3) ||
                p[0] > 32 || p[1] > 32 || p[2] > 32) goto out;
        }
    }
    ok = 1;
out:
    free(image);
    return ok;
}

// Without a compositor GetImage may return zeros for obscured pixels.
// On the final sample, defer to any mapped sibling covering the popup.
static int covered(xcb_window_t *above, int n, int x, int y, int width, int height)
{
    int overlap = 0;
    while (n > 0 && !overlap) {
        xcb_get_geometry_cookie_t geo[BATCH];
        xcb_get_window_attributes_cookie_t attrs[BATCH];
        int batch = n > BATCH ? BATCH : n;
        for (int i = 0; i < batch; i++) {
            geo[i] = xcb_get_geometry(conn, above[i]);
            attrs[i] = xcb_get_window_attributes(conn, above[i]);
        }
        for (int i = 0; i < batch; i++) {
            xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(conn, geo[i], NULL);
            xcb_get_window_attributes_reply_t *a = xcb_get_window_attributes_reply(conn, attrs[i], NULL);
            if (g && a && a->_class == XCB_WINDOW_CLASS_INPUT_OUTPUT && a->map_state == XCB_MAP_STATE_VIEWABLE &&
                g->x < x + width && g->y < y + height &&
                g->x + g->width + 2 * g->border_width > x && g->y + g->height + 2 * g->border_width > y)
                overlap = 1;
            free(a);
            free(g);
        }
        above += batch;
        n -= batch;
    }
    return overlap;
}

struct sample {
    xcb_window_t id;
    int width, height, title, count;
    int64_t time;
};
static struct sample pending[BATCH];
static int count;
static xcb_window_t last_focus;

#ifdef HAVE_XCB_DAMAGE
// Only a confirmed lit pixel lets a popup sleep. A failed subscription,
// failed read, or a black sample keeps the ordinary sampling interval.
struct watch {
    xcb_window_t window;
    xcb_damage_damage_t damage;
    int seen, lit;
};
static struct watch watches[BATCH];
static int damage_event;

static void init_damage(void)
{
    const xcb_query_extension_reply_t *ext = xcb_get_extension_data(conn, &xcb_damage_id);
    if (!ext || !ext->present) return;
    xcb_damage_query_version_reply_t *v = xcb_damage_query_version_reply(conn,
        xcb_damage_query_version(conn, 1, 1), NULL);
    if (v && v->major_version >= 1) damage_event = ext->first_event + XCB_DAMAGE_NOTIFY;
    free(v);
}

static struct watch *watch_popup(xcb_window_t w)
{
    if (!damage_event) return NULL;
    struct watch *slot = NULL;
    for (int i = 0; i < BATCH; i++) {
        struct watch *watch = &watches[i];
        if (watch->window == w) {
            watch->seen = 1;
            return watch;
        }
        if (!watch->window && !slot) slot = watch;
    }
    if (!slot) return NULL;
    xcb_damage_damage_t id = xcb_generate_id(conn);
    xcb_generic_error_t *error = xcb_request_check(conn,
        xcb_damage_create_checked(conn, id, w, XCB_DAMAGE_REPORT_LEVEL_NON_EMPTY));
    if (error) {
        free(error);
        return NULL;
    }
    *slot = (struct watch){w, id, 1, 0};
    return slot;
}

static void retire_watches(void)
{
    for (int i = 0; i < BATCH; i++) {
        struct watch *watch = &watches[i];
        if (!watch->window) continue;
        if (!watch->seen) {
            xcb_damage_destroy(conn, watch->damage);
            watch->window = XCB_NONE;
        }
        watch->seen = 0;
    }
    xcb_flush(conn);
}
#endif

static int inspect(void)
{
    xcb_window_t focus = focused(), frame;
    int delay = IDLE_MS, used = 0;
    struct sample next[BATCH];
    if (focus != last_focus) count = 0;
    last_focus = focus;
    if (focus <= XCB_INPUT_FOCUS_POINTER_ROOT || !ours(owner(focus)) ||
        !premiere(focus, 1) || !(frame = frame_of(focus))) {
        count = 0;
        return delay;
    }
    xcb_query_tree_reply_t *tree = xcb_query_tree_reply(conn, xcb_query_tree(conn, root), NULL);
    if (!tree) {
        count = 0;
        return delay;
    }
    xcb_window_t *windows = xcb_query_tree_children(tree);
    int end = xcb_query_tree_children_length(tree), start = 0;
    while (start < end && windows[start] != frame) start++;
    // Batch owner lookups without allocating a request list for the desktop.
    for (start++; start < end; start += BATCH) {
        xcb_get_property_cookie_t cookies[BATCH];
        int n = end - start < BATCH ? end - start : BATCH;
        for (int i = 0; i < n; i++) cookies[i] = owner(windows[start + i]);
        for (int i = 0; i < n; i++) {
            if (!ours(cookies[i]) || used == BATCH) continue;
            xcb_window_t w = windows[start + i];
            int title = premiere(w, 0);
            if (!title) continue;
            xcb_get_window_attributes_cookie_t a = xcb_get_window_attributes(conn, w);
            xcb_get_geometry_cookie_t g = xcb_get_geometry(conn, w);
            xcb_get_window_attributes_reply_t *attrs = xcb_get_window_attributes_reply(conn, a, NULL);
            xcb_get_geometry_reply_t *geo = xcb_get_geometry_reply(conn, g, NULL);
            int width = geo ? geo->width : 0, height = geo ? geo->height : 0;
            int x = geo ? geo->x + geo->border_width : 0, y = geo ? geo->y + geo->border_width : 0;
            int viewable = attrs && attrs->_class == XCB_WINDOW_CLASS_INPUT_OUTPUT &&
                           attrs->map_state == XCB_MAP_STATE_VIEWABLE;
            free(attrs);
            free(geo);
            if (!viewable || width <= 30 || height <= 12 ||
                !((width <= 650 && height <= 420) ||
                  (width <= 2400 && height <= 200 && width >= 4 * height))) continue;
            // A visible notification can turn black without a map event.
#ifdef HAVE_XCB_DAMAGE
            struct watch *watch = watch_popup(w);
            if (watch && watch->lit) continue;
            // Rearm before reading so even a repaint during GetImage wakes us.
            if (watch) xcb_damage_subtract(conn, watch->damage, XCB_NONE, XCB_NONE);
#endif
            int dark = black(w, width / 2, height / 2, 1, 1);
            if (dark == 1) dark = black(w, 0, 0, width, height);
#ifdef HAVE_XCB_DAMAGE
            if (watch && dark == 0) {
                watch->lit = 1;
                continue;
            }
#endif
            delay = SAMPLE_MS;
            if (dark != 1) continue;
            struct sample s = {w, width, height, title, 1, now_ms()};
            for (int j = 0; j < count; j++) {
                struct sample old = pending[j];
                if (old.id == w && old.width == width && old.height == height && old.title == title) {
                    if (s.time - old.time >= SAMPLE_MS) s.count = old.count + 1;
                    else s = old;
                    break;
                }
            }
            if (s.count < 3) {
                next[used++] = s;
                continue;
            }
            int above = start + i + 1;
            if (covered(windows + above, end - above, x, y, width, height)) continue;
            if (focused() != focus || !ours(owner(w)) || premiere(w, 0) != title) continue;
            const uint32_t values[] = {frame, XCB_STACK_MODE_BELOW};
            xcb_void_cookie_t move = xcb_configure_window_checked(conn, w,
                XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE, values);
            xcb_generic_error_t *error = xcb_request_check(conn, move);
            if (!error) {
                printf("Lowering blank %s 0x%x\n", title == 1 ? "OS_PopupWindow" : "Uploading File...", w);
                fflush(stdout);
            }
            free(error);
        }
    }
    free(tree);
    memcpy(pending, next, used * sizeof *next);
    count = used;
    return delay;
}

int main(int argc, char **argv)
{
    if (argc != 2) return 2;
    char *end;
    long number = strtol(argv[1], &end, 10);
    if (*end || number <= 0 || number > INT_MAX) return 2;
    pid = number;
    int screen;
    conn = xcb_connect(NULL, &screen);
    if (xcb_connection_has_error(conn)) return 1;
    const xcb_setup_t *setup = xcb_get_setup(conn);
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(setup);
    while (it.rem && screen-- > 0) xcb_screen_next(&it);
    if (!it.rem || setup->image_byte_order != XCB_IMAGE_ORDER_LSB_FIRST) return 1;
    root = it.data->root;
    xcb_intern_atom_reply_t *atom = xcb_intern_atom_reply(conn,
        xcb_intern_atom(conn, 0, 11, "_NET_WM_PID"), NULL);
    if (!atom) return 1;
    pid_atom = atom->atom;
    free(atom);
    uint32_t mask = XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY;
    xcb_change_window_attributes(conn, root, XCB_CW_EVENT_MASK, &mask);
    struct pollfd fd = {xcb_get_file_descriptor(conn), POLLIN, 0};
#ifdef HAVE_XCB_DAMAGE
    init_damage();
#endif
    int64_t due = 0;
    while (!xcb_connection_has_error(conn) && (kill(pid, 0) == 0 || errno == EPERM)) {
        if (now_ms() >= due) {
            int delay = inspect();
#ifdef HAVE_XCB_DAMAGE
            retire_watches();
#endif
            due = now_ms() + delay;
        }
        xcb_generic_event_t *event;
        int batch;
        for (batch = 0; batch < 512 && (event = xcb_poll_for_event(conn)); batch++) {
            int type = event->response_type & 127;
#ifdef HAVE_XCB_DAMAGE
            if (damage_event && type == damage_event) {
                xcb_damage_notify_event_t *note = (xcb_damage_notify_event_t *)event;
                for (int i = 0; i < BATCH; i++) {
                    struct watch *watch = &watches[i];
                    if (watch->window != note->drawable || watch->damage != note->damage) continue;
                    watch->lit = 0;
                    int64_t wake = now_ms() + SAMPLE_MS;
                    if (wake < due) due = wake;
                    break;
                }
            }
#endif
            if (type == XCB_UNMAP_NOTIFY || type == XCB_DESTROY_NOTIFY || type == XCB_MAP_NOTIFY ||
                type == XCB_REPARENT_NOTIFY || type == XCB_CONFIGURE_NOTIFY) {
                // The affected window follows the event window in all five events.
                xcb_window_t w = ((xcb_map_notify_event_t *)event)->window;
                for (int j = 0; j < count; j++)
                    if (pending[j].id == w) pending[j].id = XCB_NONE;
#ifdef HAVE_XCB_DAMAGE
                for (int i = 0; i < BATCH; i++) {
                    if (watches[i].window != w) continue;
                    watches[i].lit = 0;
                    if (type == XCB_DESTROY_NOTIFY) watches[i].window = XCB_NONE;
                }
#endif
                int64_t wake = now_ms() + SETTLE_MS;
                if (wake < due) due = wake;
            }
            free(event);
        }
        if (batch == 512) continue; // XCB may already have more events buffered.
        int64_t left = due - now_ms();
        if (left > 0 && poll(&fd, 1, left) < 0 && errno != EINTR) break;
    }
    xcb_disconnect(conn);
    return 0;
}
