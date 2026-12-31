// SPDX-License-Identifier: GPL-3.0-or-later
// Premiere's Wine drawing path. The other GDI+ entry points forward to the same library unchanged.
int _fltused;
#define API __declspec(dllimport)
API unsigned GetEnvironmentVariableA(const char *, char *, unsigned);
API unsigned GetModuleFileNameW(void *, unsigned short *, unsigned);
API int GdipCreateSolidFill(unsigned, void **);
API int GdipSetSolidFillColor(void *, unsigned);
API int GdipGraphicsClear(void *, unsigned);
API int GdipCreatePen1(unsigned, float, int, void **);
API int GdipSetPenColor(void *, unsigned);

static struct {
    unsigned source, rgb, alpha;
} paints[128];
static unsigned count;

static int hex(const char *p, int n, unsigned *out) {
    unsigned v = 0;
    for (int i = 0; i < n; i++) {
        unsigned c = p[i];
        if (c >= '0' && c <= '9')
            c -= '0';
        else if (c >= 'a' && c <= 'f')
            c -= 'a' - 10;
        else
            return 0;
        v = v * 16 + c;
    }
    *out = v;
    return 1;
}

int DllMain(void *module, unsigned reason, void *reserved) {
    (void)module;
    (void)reserved;
    if (reason != 1)
        return 1;
    unsigned short path[512];
    unsigned n = GetModuleFileNameW(0, path, 512);
    if (!n || n >= 512)
        return 1;
    while (n && path[n - 1] != '\\' && path[n - 1] != '/')
        n--;
    const char *editor = "Adobe Premiere Pro.exe";
    for (unsigned i = 0;; i++) {
        if (path[n + i] != editor[i])
            return 1;
        if (!editor[i])
            break;
    }
    char text[128 * 14 + 1];
    n = GetEnvironmentVariableA("NUX_PP_PAINTS", text, sizeof(text));
    if (!n || n >= sizeof(text) || n % 14)
        return 1;
    for (unsigned i = 0; i < n / 14; i++) {
        const char *p = text + 14 * i;
        if (!hex(p, 6, &paints[i].source) || !hex(p + 6, 6, &paints[i].rgb) ||
            !hex(p + 12, 2, &paints[i].alpha))
            return 1;
    }
    count = n / 14;
    return 1;
}

static unsigned recolor(unsigned argb) {
    for (unsigned i = 0; i < count; i++) {
        if (paints[i].source != (argb & 0xffffff))
            continue;
        unsigned alpha = ((argb >> 24) * paints[i].alpha + 127) / 255;
        return (alpha << 24) | paints[i].rgb;
    }
    return argb;
}

int paintSolid(unsigned color, void **brush) { return GdipCreateSolidFill(recolor(color), brush); }
int paintBrush(void *brush, unsigned color) { return GdipSetSolidFillColor(brush, recolor(color)); }
int paintClear(void *graphics, unsigned color) { return GdipGraphicsClear(graphics, recolor(color)); }
int paintPen(unsigned color, float width, int unit, void **pen) {
    return GdipCreatePen1(recolor(color), width, unit, pen);
}
int paintStroke(void *pen, unsigned color) { return GdipSetPenColor(pen, recolor(color)); }
