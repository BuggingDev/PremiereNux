/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Reading the screen on a Wayland desktop.
 *
 * The eyedroppers of Premiere (that of the Color Picker, and those of the effects' color settings) read the screen
 * through GDI: they copy from the screen's device context. Wine's X11 driver reads the screen as the X root window,
 * with XGetImage (dlls/winex11.drv/bitblt.c, X11DRV_GetImage). The X server of a Wayland desktop is a rootless
 * Xwayland, whose root window has no pixels: each X window is a Wayland surface of its own. XGetImage fails there
 * (BadMatch), the driver then copies the root window into a pixmap with XCopyArea and reads the pixmap, and gets black.
 * So every color taken from the screen was black, wherever the eyedropper was clicked.
 *
 * This wraps XCopyArea. After a copy from a root window into another drawable, it copies the windows on the root
 * window over it, from the bottom one to the top one, each with the windows in it (IncludeInferiors): the pixmap then
 * holds what the X windows show, Premiere's own windows included. A window of another depth than the pixmap, such as
 * a frame of 32 bits that a window manager puts around a window, gives the windows in it instead. Native Wayland
 * windows, which X cannot see, stay black. An X server whose root window has pixels answers XGetImage, and the driver
 * does not reach this copy.
 *
 * The copies are XCB requests whose errors come back here (a window closed meanwhile, or one of another depth). Xlib's
 * own error handler would end the program for an error that Wine does not expect. PRNUX_SCREEN_READ=0 turns this off.
 */

/* the parts of xcb/xcb.h and xcb/xproto.h used here */
typedef struct xcb_connection xcb_conn;
struct xcb_cookie { unsigned int sequence; };
struct xcb_tree_reply
{
    uint8_t response_type, pad0;
    uint16_t sequence;
    uint32_t length, root, parent;
    uint16_t children_len;
    uint8_t pad1[14];
};
struct xcb_geometry_reply
{
    uint8_t response_type, depth;
    uint16_t sequence;
    uint32_t length, root;
    int16_t x, y;
    uint16_t width, height, border_width;
    uint8_t pad0[2];
};
struct xcb_attributes_reply
{
    uint8_t response_type, backing_store;
    uint16_t sequence;
    uint32_t length, visual;
    uint16_t class;
    uint8_t bit_gravity, win_gravity;
    uint32_t backing_planes, backing_pixel;
    uint8_t save_under, map_is_installed, map_state, override_redirect;
    uint32_t colormap, all_event_masks, your_event_mask;
    uint16_t do_not_propagate_mask;
    uint8_t pad0[2];
};
#define XCB_INPUT_OUTPUT 1
#define XCB_VIEWABLE 2
#define XCB_GC_SUBWINDOW_MODE (1u << 15)
#define XCB_GC_GRAPHICS_EXPOSURES (1u << 16)
#define XCB_INCLUDE_INFERIORS 1

static struct
{
    xcb_conn *(*connection)(void *display);
    uint32_t (*generate_id)(xcb_conn *c);
    struct xcb_cookie (*query_tree)(xcb_conn *c, uint32_t window);
    struct xcb_tree_reply *(*query_tree_reply)(xcb_conn *c, struct xcb_cookie cookie, void **error);
    uint32_t *(*query_tree_children)(const struct xcb_tree_reply *reply);
    int (*query_tree_children_length)(const struct xcb_tree_reply *reply);
    struct xcb_cookie (*get_geometry)(xcb_conn *c, uint32_t drawable);
    struct xcb_geometry_reply *(*get_geometry_reply)(xcb_conn *c, struct xcb_cookie cookie, void **error);
    struct xcb_cookie (*get_attributes)(xcb_conn *c, uint32_t window);
    struct xcb_attributes_reply *(*get_attributes_reply)(xcb_conn *c, struct xcb_cookie cookie, void **error);
    struct xcb_cookie (*create_gc)(xcb_conn *c, uint32_t gc, uint32_t drawable, uint32_t mask, const void *values);
    struct xcb_cookie (*copy_area)(xcb_conn *c, uint32_t src, uint32_t dst, uint32_t gc, int16_t src_x, int16_t src_y,
                                   int16_t dst_x, int16_t dst_y, uint16_t width, uint16_t height);
    struct xcb_cookie (*free_gc)(xcb_conn *c, uint32_t gc);
    void *(*request_check)(xcb_conn *c, struct xcb_cookie cookie);
} xcb;

/* 1 once the XCB functions are found, -1 if they are missing or turned off */
static int screen_read_state(void)
{
    static int state;
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    int ret = __atomic_load_n(&state, __ATOMIC_ACQUIRE);
    const char *opt;
    void *x11_xcb, *lib;

    if (ret) return ret;
    pthread_mutex_lock(&lock);
    if ((ret = state)) goto done;
    ret = -1;
    if ((opt = getenv("PRNUX_SCREEN_READ")) && !strcmp(opt, "0")) goto done;
    /* libX11 loads libxcb; XGetXCBConnection is in libX11-xcb */
    if (!(x11_xcb = dlopen("libX11-xcb.so.1", RTLD_NOW | RTLD_LOCAL)) ||
        !(xcb.connection = dlsym(x11_xcb, "XGetXCBConnection")))
    {
        fprintf(stderr, "premierenux_drop: screen reads stay black: libX11-xcb.so.1 not found\n");
        goto done;
    }
    if (!(lib = dlopen("libxcb.so.1", RTLD_NOW | RTLD_LOCAL))) goto done;
#define FIND(field, name) if (!(*(void **)&xcb.field = dlsym(lib, name))) goto done
    FIND(generate_id, "xcb_generate_id");
    FIND(query_tree, "xcb_query_tree");
    FIND(query_tree_reply, "xcb_query_tree_reply");
    FIND(query_tree_children, "xcb_query_tree_children");
    FIND(query_tree_children_length, "xcb_query_tree_children_length");
    FIND(get_geometry, "xcb_get_geometry");
    FIND(get_geometry_reply, "xcb_get_geometry_reply");
    FIND(get_attributes, "xcb_get_window_attributes");
    FIND(get_attributes_reply, "xcb_get_window_attributes_reply");
    FIND(create_gc, "xcb_create_gc_checked");
    FIND(copy_area, "xcb_copy_area_checked");
    FIND(free_gc, "xcb_free_gc_checked");
    FIND(request_check, "xcb_request_check");
#undef FIND
    ret = 1;
done:
    __atomic_store_n(&state, ret, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&lock);
    return ret;
}

/* clips [*pos, *pos + *size) to [start, start + length) */
static int clip_span(int *pos, int *size, int start, int length)
{
    int end = *pos + *size;

    if (*pos < start) *pos = start;
    if (end > start + length) end = start + length;
    *size = end - *pos;
    return *size > 0;
}

/* a read of the rectangle (x, y, width, height) of the root window into (dst_x, dst_y) of DST */
struct screen_copy
{
    xcb_conn *c;
    uint32_t dst, gc;
    uint8_t depth;  /* of DST */
    int x, y, width, height, dst_x, dst_y;
    struct xcb_cookie *copies;  /* of the copies made, whose errors are taken at the end */
    int count, size;
};

/* copies WINDOW, whose inside starts at (wx, wy) of the root window, where it lies in the rectangle */
static void copy_window(struct screen_copy *copy, uint32_t window, int wx, int wy, int width, int height)
{
    struct xcb_cookie *grown;
    int cx = wx, cy = wy, cw = width, ch = height;

    if (!clip_span(&cx, &cw, copy->x, copy->width) || !clip_span(&cy, &ch, copy->y, copy->height)) return;
    if (copy->count == copy->size)
    {
        if (!(grown = realloc(copy->copies, (copy->size * 2 + 16) * sizeof(*grown)))) return;
        copy->copies = grown;
        copy->size = copy->size * 2 + 16;
    }
    copy->copies[copy->count++] = xcb.copy_area(copy->c, window, copy->dst, copy->gc, cx - wx, cy - wy,
                                                copy->dst_x + cx - copy->x, copy->dst_y + cy - copy->y, cw, ch);
}

/* copies the windows in PARENT, whose inside starts at (px, py) of the root window, that show, from the bottom one to
 * the top one, each with the windows in it. One of another depth than DST cannot be copied: with DESCEND, the windows
 * in it are copied instead (a frame of the window manager, such as those of Mutter, can have 32 bits around a window
 * of 24). */
static void copy_children(struct screen_copy *copy, uint32_t parent, int px, int py, int descend)
{
    struct xcb_tree_reply *tree;
    struct xcb_cookie *cookies;
    uint32_t *children;
    void *error = NULL;
    int count, i;

    tree = xcb.query_tree_reply(copy->c, xcb.query_tree(copy->c, parent), &error);
    free(error);
    if (!tree) return;
    count = xcb.query_tree_children_length(tree);
    children = xcb.query_tree_children(tree);
    if (count <= 0 || !(cookies = malloc(count * 2 * sizeof(*cookies))))
    {
        free(tree);
        return;
    }
    /* every question first, then every answer: one round trip */
    for (i = 0; i < count; i++)
    {
        cookies[2 * i] = xcb.get_attributes(copy->c, children[i]);
        cookies[2 * i + 1] = xcb.get_geometry(copy->c, children[i]);
    }
    for (i = 0; i < count; i++)  /* bottom to top */
    {
        struct xcb_attributes_reply *attributes;
        struct xcb_geometry_reply *geometry;
        int wx, wy;

        error = NULL;
        attributes = xcb.get_attributes_reply(copy->c, cookies[2 * i], &error);
        free(error);
        error = NULL;
        geometry = xcb.get_geometry_reply(copy->c, cookies[2 * i + 1], &error);
        free(error);
        if (attributes && geometry && attributes->class == XCB_INPUT_OUTPUT && attributes->map_state == XCB_VIEWABLE)
        {
            wx = px + geometry->x + geometry->border_width;
            wy = py + geometry->y + geometry->border_width;
            if (geometry->depth == copy->depth)
                copy_window(copy, children[i], wx, wy, geometry->width, geometry->height);
            else if (descend)
                copy_children(copy, children[i], wx, wy, 0);
        }
        free(attributes);
        free(geometry);
    }
    free(cookies);
    free(tree);
}

/* copies the windows on ROOT that are in the rectangle (x, y, width, height) of it to (dst_x, dst_y) of DST */
static void copy_root_windows(void *display, unsigned long root, unsigned long dst, int x, int y, unsigned int width,
                              unsigned int height, int dst_x, int dst_y)
{
    static int reported;
    struct screen_copy copy = {0};
    struct xcb_geometry_reply *dst_geometry;
    struct xcb_cookie gc_cookie;
    uint32_t values[2] = {XCB_INCLUDE_INFERIORS, 0};
    void *error = NULL;
    int i;

    if (screen_read_state() < 0 || !(copy.c = xcb.connection(display))) return;
    dst_geometry = xcb.get_geometry_reply(copy.c, xcb.get_geometry(copy.c, dst), &error);
    free(error);
    if (!dst_geometry) return;
    copy.dst = dst;
    copy.depth = dst_geometry->depth;
    copy.x = x;
    copy.y = y;
    copy.width = width;
    copy.height = height;
    copy.dst_x = dst_x;
    copy.dst_y = dst_y;
    free(dst_geometry);
    copy.gc = xcb.generate_id(copy.c);
    gc_cookie = xcb.create_gc(copy.c, copy.gc, dst, XCB_GC_SUBWINDOW_MODE | XCB_GC_GRAPHICS_EXPOSURES, values);
    copy_children(&copy, root, 0, 0, 1);
    free(xcb.request_check(copy.c, gc_cookie));
    for (i = 0; i < copy.count; i++) free(xcb.request_check(copy.c, copy.copies[i]));
    free(xcb.request_check(copy.c, xcb.free_gc(copy.c, copy.gc)));
    if (copy.count) report(&reported, "a read of the screen got the X windows on it");
    free(copy.copies);
}

typedef int (*copy_area_fn)(void *display, unsigned long src, unsigned long dst, void *gc, int src_x, int src_y,
                            unsigned int width, unsigned int height, int dst_x, int dst_y);
typedef unsigned long (*root_window_fn)(void *display);
static copy_area_fn real_copy_area;
static root_window_fn default_root_window;

EXPORT int XCopyArea(void *display, unsigned long src, unsigned long dst, void *gc, int src_x, int src_y,
                     unsigned int width, unsigned int height, int dst_x, int dst_y)
{
    copy_area_fn copy = x11_function((void **)&real_copy_area, "XCopyArea");
    root_window_fn root = x11_function((void **)&default_root_window, "XDefaultRootWindow");
    int ret;

    if (!copy) return 0;
    ret = copy(display, src, dst, gc, src_x, src_y, width, height, dst_x, dst_y);
    if (root && src != dst && width && height && src == root(display))
        copy_root_windows(display, src, dst, src_x, src_y, width, height, dst_x, dst_y);
    return ret;
}
