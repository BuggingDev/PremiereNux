/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Premiere 27 leaves the last seven rows of the GDI monitor background
 * uncovered when it copies the video pixmap. Match the transport panel
 * before Wine submits its shared image, including during partial repaints.
 */
struct monitor_image {
    int width, height, xoffset, format;
    char *data;
    int byte_order, bitmap_unit, bitmap_bit_order, bitmap_pad;
    int depth, bytes_per_line, bits_per_pixel;
    unsigned long red_mask, green_mask, blue_mask;
};

static int monitor_enabled(void)
{
    static int enabled;
    int state = __atomic_load_n(&enabled, __ATOMIC_RELAXED);
    if (!state) {
        const char *opt = getenv("PRNUX_STRIP_FIX");
        char buf[1024];
        FILE *f;
        state = -1;
        if (opt && !strcmp(opt, "1") && (f = fopen("/proc/self/cmdline", "rb"))) {
            size_t len = fread(buf, 1, sizeof(buf) - 1, f);
            const char *base;
            buf[len] = 0;
            base = buf + strlen(buf);
            while (base > buf && base[-1] != '/' && base[-1] != '\\') --base;
            if (!strcasecmp(base, "Adobe Premiere Pro.exe")) state = 1;
            fclose(f);
        }
        __atomic_store_n(&enabled, state, __ATOMIC_RELAXED);
    }
    return state > 0;
}

#define PANEL_RGB 0x1d1d1du
#define RGB(p) ((p) & 0xffffffu)

struct monitor_rect { int x, y, width; };

static int monitor_band(uint32_t *bottom, int stride, int width, int col, struct monitor_rect *band)
{
    unsigned color = RGB(bottom[col]);
    int left = col, right = col + 1, x, y, blue = 0, grey = 0;
    while (left && RGB(bottom[left - 1]) == color) --left;
    while (right < width && RGB(bottom[right]) == color) ++right;
    if (left < 2 || right > width - 2 || right - left < 220) return 0;

    /* The active and disabled timecodes have different ink. Reject video,
     * menus and unrelated bars. A narrow sample also excludes a second
     * match seven rows higher after the first repair. */
    for (y = 12; y < 18; ++y) {
        const uint32_t *row = bottom + y * stride;
        for (x = left; x < left + 122; ++x) {
            blue += RGB(row[x]) == 0x4096f3;
            grey += RGB(row[x]) == 0x616161;
        }
    }
    if (blue < 26 && grey < 45) return 0;
    for (y = -6; y <= 3; ++y) {
        const uint32_t *row = bottom + y * stride;
        if (RGB(row[left-1]) != PANEL_RGB || RGB(row[right]) != PANEL_RGB) return 0;
        for (x = left; x < right; ++x)
            if (RGB(row[x]) != (y <= 0 ? color : PANEL_RGB)) return 0;
    }
    for (y = -6; y <= 0; ++y) {
        uint32_t *row = bottom + y * stride;
        for (x = left; x < right; ++x)
            row[x] = (row[x] & 0xff000000u) | PANEL_RGB;
    }
    band->x = left;
    band->width = right - left;
    return 1;
}

static int match_monitor(struct monitor_image *im, int sx, int sy, unsigned w, unsigned h,
                         struct monitor_rect *band)
{
    int stride, end, x, y;
    if (!im || !im->data || im->format != 2 || im->xoffset || im->depth != 24 ||
        im->bits_per_pixel != 32 || im->byte_order || im->red_mask != 0xff0000 ||
        im->green_mask != 0xff00 || im->blue_mask != 0xff ||
        im->width < 240 || im->width > 32768 || im->height < 200 || im->height > 32768 ||
        im->bytes_per_line < im->width * 4 || im->bytes_per_line > 262144 ||
        im->bytes_per_line % 4 || (uintptr_t)im->data % 4 ||
        sx < 0 || sx >= im->width || sy < 0 || sy >= im->height ||
        !w || !h || w > (unsigned)(im->width - sx) || h > (unsigned)(im->height - sy)) return 0;
    stride = im->bytes_per_line / 4;
    end = sy + (int)h + 6;
    if (end > im->height - 25) end = im->height - 25;
    /* Probe one column per possible minimum panel width. Read only the
     * changed rows and the short tail that can overlap a partial update. */
    for (x = sx; x < sx + (int)w; x += 192) {
        for (y = sy < 103 ? 78 : sy - 25; y < end; ) {
            uint32_t *row = (uint32_t *)im->data + (size_t)y * stride;
            unsigned c = RGB(row[x]);
            /* Each candidate ends seven solid black or white rows, followed
             * by three panel rows. A different colour rules out seven ends.
             * A non-panel pixel three rows ahead rules out the next three. */
            if (c != 0 && c != 0xffffff)
            {
                y += 7;
                continue;
            }
            if (RGB(row[x + 3 * stride]) != PANEL_RGB)
            {
                y += 3;
                continue;
            }
            if (RGB(row[x + stride]) == PANEL_RGB &&
                RGB(row[x - 6 * stride]) == c && monitor_band(row, stride, im->width, x, band)) {
                band->y = y - 6;
                return 1;
            }
            ++y;
        }
    }
    return 0;
}

#undef PANEL_RGB
#undef RGB

typedef int (*shm_put_fn)(void *, unsigned long, void *, struct monitor_image *,
                          int, int, int, int, unsigned, unsigned, int);

EXPORT int XShmPutImage(void *display, unsigned long drawable, void *gc, struct monitor_image *im,
                        int sx, int sy, int dx, int dy, unsigned w, unsigned h, int event)
{
    static shm_put_fn cached;
    static int reported;
    shm_put_fn put = __atomic_load_n(&cached, __ATOMIC_ACQUIRE);
    if (!put) {
        put = (shm_put_fn)dlsym(RTLD_NEXT, "XShmPutImage");
        if (!put) put = (shm_put_fn)loaded_symbol("libXext.so.6", "XShmPutImage");
        if (!put) return 0;
        __atomic_store_n(&cached, put, __ATOMIC_RELEASE);
    }
    struct monitor_rect band;
    if (sx == dx && sy == dy && monitor_enabled() && match_monitor(im, sx, sy, w, h, &band)) {
        report(&reported, "matched monitor seam before XShmPutImage");
        /* Project opening can deliver the timecode in a second dirty region.
         * Refresh the seam too, keeping the original completion event last. */
        if (band.x < sx || band.y < sy || band.x + band.width > sx + (int)w || band.y + 7 > sy + (int)h)
            put(display, drawable, gc, im, band.x, band.y, band.x, band.y, band.width, 7, 0);
    }
    return put(display, drawable, gc, im, sx, sy, dx, dy, w, h, event);
}
