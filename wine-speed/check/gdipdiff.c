/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Checks the gdiplus patches of wine-speed/ under Wine: calls the GDI+ functions that they change with random input
 * (bitmaps of each 32-bit format, memory DCs of several pixel formats with random state, images of several formats
 * drawn on them, a hidden window, metafiles, four threads at once) and prints every result: return values, bounds,
 * regions and pixels as hashes, the state of the DCs. Run with the original and the patched gdiplus.dll, both print
 * the same. wine-speed/build.sh builds it (CHECK_EXE=...), gdipdiff.sh runs it.
 *   gdipdiff [ITERATIONS [SEED]]      (GDIPDIFF_VERBOSE=1 also prints each clip step; GDIPDIFF_STEPS=1 a hash of the
 *                                      pixels drawn on after each step of drawing, to find the first that differs) */
#include <stdarg.h>
#include <stdio.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <windef.h>
#include <winbase.h>
#include <wingdi.h>
#include <winuser.h>
#include <objbase.h>
#include <gdiplus.h>

#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define W 101
#define H 77

struct ctx
{
    unsigned long long rs;
    char *buf;
    size_t len, cap;
};

static __declspec(thread) struct ctx *cur;

static unsigned int rnd(void)
{
    unsigned long long x = cur->rs;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    cur->rs = x;
    return (unsigned int)(x >> 16);
}

static int rint_(int a, int b)
{
    return a + (int)(rnd() % (unsigned int)(b - a + 1));
}

static REAL rcoord(int lo, int hi)
{
    switch (rnd() % 4)
    {
    case 0: return (REAL)rint_(lo, hi);
    case 1: return rint_(lo, hi) + 0.5f;
    case 2: return lo + (hi - lo) * (REAL)(rnd() % 65536) / 65536.0f;
    default: return rint_(lo, hi) + (rnd() % 8) / 8.0f;
    }
}

static REAL rsize(void)
{
    switch (rnd() % 16)
    {
    case 0: return 0.0f;
    case 1: return -rcoord(0, 10);
    case 2: return rcoord(0, 1);
    default: return rcoord(1, 70);
    }
}

static ARGB rcolor(void)
{
    static const ARGB alphas[] = {0xff000000, 0xff000000, 0xff000000, 0x80000000, 0x00000000, 0x01000000, 0xfe000000};
    return alphas[rnd() % 7] | (rnd() & 0xffffff);
}

static void p(const char *fmt, ...)
{
    va_list args;
    int n;

    for (;;)
    {
        va_start(args, fmt);
        n = vsnprintf(cur->buf + cur->len, cur->cap - cur->len, fmt, args);
        va_end(args);
        if (n >= 0 && (size_t)n < cur->cap - cur->len)
        {
            cur->len += n;
            return;
        }
        cur->cap = cur->cap * 2 + 65536;
        cur->buf = realloc(cur->buf, cur->cap);
    }
}

static unsigned long long fnv(const void *data, size_t size)
{
    const unsigned char *d = data;
    unsigned long long h = 1469598103934665603ull;
    size_t i;

    for (i = 0; i < size; i++)
    {
        h ^= d[i];
        h *= 1099511628211ull;
    }
    return h;
}

/* ---------- random GDI+ objects */

static GpFontFamily *families[4];
static int family_count;
static const WCHAR *strings[] =
{
    L"Hello", L"00:00:12:05", L"Timeline 1", L"A\x011f \x00e7i\x00e7ek \x011f\x00fc\x015f\x0131\x00f6\x00e7",
    L"\x65e5\x672c\x8a9e\x30c6\x30ad\x30b9\x30c8", L"\x03a9mega \x2211 x", L"a\tb\nc d", L"&Hotkey &&x",
    L"", L"The quick brown fox jumps over the lazy dog again and again",
    L"\x2605\x2606\x266a mixed \x0416\x0436", L"Wide  spaces   here", L"x", L"V1 V2 A1 A2 Audio 1",
};

static GpPath *random_path(void)
{
    GpPath *path;
    int i, n = rint_(1, 3);

    GdipCreatePath(rnd() & 1 ? FillModeAlternate : FillModeWinding, &path);
    for (i = 0; i < n; i++)
    {
        switch (rnd() % 6)
        {
        case 0: case 1:
            GdipAddPathRectangle(path, rcoord(-20, W + 10), rcoord(-20, H + 10), rsize(), rsize());
            break;
        case 2:
            GdipAddPathEllipse(path, rcoord(-10, W), rcoord(-10, H), rsize(), rsize());
            break;
        case 3:
        {
            GpPointF pts[6];
            int k, count = rint_(3, 6);

            for (k = 0; k < count; k++)
            {
                pts[k].X = rcoord(-10, W + 10);
                pts[k].Y = rcoord(-10, H + 10);
            }
            GdipAddPathPolygon(path, pts, count);
            break;
        }
        case 4:
            GdipAddPathBezier(path, rcoord(0, W), rcoord(0, H), rcoord(0, W), rcoord(0, H),
                              rcoord(0, W), rcoord(0, H), rcoord(0, W), rcoord(0, H));
            GdipClosePathFigure(path);
            break;
        default:
        {
            /* many points: past the small copies of the patch */
            int k, count = rint_(1, 40);

            for (k = 0; k < count; k++)
                GdipAddPathRectangle(path, rcoord(0, W), rcoord(0, H), rcoord(1, 9), rcoord(1, 9));
            break;
        }
        }
    }
    return path;
}

static GpRegion *random_region(void)
{
    GpRegion *region;
    GpRectF rect;
    int i, n = rint_(0, 3);

    switch (rnd() % 4)
    {
    case 0:
        GdipCreateRegion(&region);
        break;
    case 1:
    {
        GpPath *path = random_path();
        GdipCreateRegionPath(path, &region);
        GdipDeletePath(path);
        break;
    }
    default:
        rect.X = rcoord(-20, W);
        rect.Y = rcoord(-20, H);
        rect.Width = rsize();
        rect.Height = rsize();
        GdipCreateRegionRect(&rect, &region);
        break;
    }
    for (i = 0; i < n; i++)
    {
        CombineMode mode = (CombineMode)rint_(0, 5);

        switch (rnd() % 5)
        {
        case 0: case 1:
            rect.X = rcoord(-20, W);
            rect.Y = rcoord(-20, H);
            rect.Width = rsize();
            rect.Height = rsize();
            GdipCombineRegionRect(region, &rect, mode);
            break;
        case 2: case 3:
        {
            GpPath *path = random_path();
            GdipCombineRegionPath(region, path, mode);
            GdipDeletePath(path);
            break;
        }
        default:
            if (rnd() & 1)
                GdipSetEmpty(region);
            else
                GdipSetInfinite(region);
            break;
        }
    }
    return region;
}

static void random_transform(GpGraphics *g)
{
    GdipResetWorldTransform(g);
    switch (rnd() % 6)
    {
    case 0: case 1:
        break;
    case 2:
        GdipTranslateWorldTransform(g, rcoord(-20, 20), rcoord(-20, 20), MatrixOrderAppend);
        break;
    case 3:
        GdipTranslateWorldTransform(g, (REAL)rint_(-20, 20), (REAL)rint_(-20, 20), MatrixOrderAppend);
        break;
    case 4:
        GdipScaleWorldTransform(g, rcoord(0, 3) + 0.25f, rcoord(0, 3) + 0.25f, MatrixOrderAppend);
        GdipTranslateWorldTransform(g, rcoord(-20, 20), rcoord(-20, 20), MatrixOrderAppend);
        break;
    default:
        GdipRotateWorldTransform(g, rcoord(-180, 180), MatrixOrderAppend);
        GdipTranslateWorldTransform(g, rcoord(0, W), rcoord(0, H), MatrixOrderAppend);
        break;
    }
}

static int verbose;

static void print_clip_data(GpGraphics *g, const char *what, int mode)
{
    GpRegion *region;
    UINT size = 0, written = 0;
    BYTE *data;

    if (!verbose)
        return;
    GdipCreateRegion(&region);
    GdipGetClip(g, region);
    GdipGetRegionDataSize(region, &size);
    data = malloc(size + 1);
    GdipGetRegionData(region, data, size, &written);
    p(" [%s %d %u %llx]", what, mode, written, fnv(data, written));
    free(data);
    GdipDeleteRegion(region);
}

static HRGN make_ellipse_rgn(int left, int top, int right, int bottom)
{
    int count = bottom - top, i;
    RGNDATA *data = calloc(1, sizeof(RGNDATAHEADER) + count * sizeof(RECT));
    RECT *rects = (RECT *)data->Buffer;
    double cx = (left + right) / 2.0, cy = (top + bottom) / 2.0, rx = (right - left) / 2.0, ry = (bottom - top) / 2.0;
    HRGN hrgn;

    for (i = 0; i < count; i++)
    {
        double y = (top + i + 0.5 - cy) / ry, half = rx * sqrt(1.0 - y * y);

        rects[i].left = (int)floor(cx - half + 0.5);
        rects[i].right = (int)floor(cx + half + 0.5);
        rects[i].top = top + i;
        rects[i].bottom = top + i + 1;
        if (rects[i].right <= rects[i].left)
            rects[i].right = rects[i].left + 1;
    }
    data->rdh.dwSize = sizeof(RGNDATAHEADER);
    data->rdh.iType = RDH_RECTANGLES;
    data->rdh.nCount = count;
    data->rdh.nRgnSize = count * sizeof(RECT);
    SetRect(&data->rdh.rcBound, left, top, right, bottom);
    hrgn = ExtCreateRegion(NULL, sizeof(RGNDATAHEADER) + count * sizeof(RECT), data);
    free(data);
    return hrgn;
}

static void random_clip(GpGraphics *g)
{
    int i, n = rint_(0, 3);

    if (rnd() & 1)
        GdipResetClip(g);
    print_clip_data(g, "start", -1);
    for (i = 0; i < n; i++)
    {
        CombineMode mode = (CombineMode)rint_(0, 5);

        static const char *op_names[] = {"rect", "path", "region", "hrgn"};
        int op;

        if (rnd() % 3)
            mode = rnd() & 1 ? CombineModeIntersect : CombineModeReplace;
        switch ((op = rnd() % 4))
        {
        case 0:
            GdipSetClipRect(g, rcoord(-20, W), rcoord(-20, H), rsize(), rsize(), mode);
            break;
        case 1:
        {
            GpPath *path = random_path();
            GdipSetClipPath(g, path, mode);
            GdipDeletePath(path);
            break;
        }
        case 2:
        {
            GpRegion *region = random_region();
            GdipSetClipRegion(g, region, mode);
            GdipDeleteRegion(region);
            break;
        }
        default:
        {
            /* CreateEllipticRgn of Wine leaves the last rows of narrow ellipses uninitialized: build one here */
            int left = rint_(-10, W), top = rint_(-10, H), right = left + rint_(2, 60), bottom = top + rint_(2, 60);
            HRGN hrgn = rnd() & 1 ? CreateRectRgn(rint_(-10, W), rint_(-10, H), rint_(-10, W), rint_(-10, H))
                                  : make_ellipse_rgn(left, top, right, bottom);
            if (verbose)
            {
                DWORD size = GetRegionData(hrgn, 0, NULL);
                BYTE *data = malloc(size + 1);
                RECT box;

                GetRegionData(hrgn, size, (RGNDATA *)data);
                GetRgnBox(hrgn, &box);
                p(" {hrgn %lu %llx %ld %ld %ld %ld}", size, fnv(data, size), box.left, box.top, box.right, box.bottom);
                free(data);
            }
            GdipSetClipHrgn(g, hrgn, mode);
            DeleteObject(hrgn);
            break;
        }
        }
        print_clip_data(g, op_names[op], mode);
    }
}

static GpBrush *random_brush(void)
{
    GpBrush *brush;

    switch (rnd() % 8)
    {
    case 0:
        GdipCreateHatchBrush((GpHatchStyle)rint_(0, 52), rcolor(), rcolor(), (GpHatch **)&brush);
        return brush;
    case 1:
    {
        GpPointF a = {rcoord(0, W), rcoord(0, H)}, b = {rcoord(0, W), rcoord(0, H)};
        if (a.X == b.X && a.Y == b.Y)
            b.X += 1.0f;
        GdipCreateLineBrush(&a, &b, rcolor(), rcolor(), WrapModeTile, (GpLineGradient **)&brush);
        return brush;
    }
    default:
        GdipCreateSolidFill(rcolor(), (GpSolidFill **)&brush);
        return brush;
    }
}

static void random_graphics_state(GpGraphics *g)
{
    GdipSetCompositingMode(g, rnd() % 4 ? CompositingModeSourceOver : CompositingModeSourceCopy);
    GdipSetSmoothingMode(g, rnd() & 1 ? SmoothingModeAntiAlias : SmoothingModeNone);
    GdipSetPixelOffsetMode(g, rnd() & 1 ? PixelOffsetModeHalf : PixelOffsetModeNone);
    GdipSetTextRenderingHint(g, (TextRenderingHint)rint_(0, 5));
    if (!(rnd() % 8))
    {
        GdipSetPageUnit(g, rnd() & 1 ? UnitPoint : UnitPixel);
        GdipSetPageScale(g, rcoord(0, 2) + 0.5f);
    }
    random_transform(g);
    random_clip(g);
}

/* ---------- printing */

static void print_rectf(const char *name, GpStatus status, const GpRectF *r)
{
    p(" %s %d %a %a %a %a", name, status, r->X, r->Y, r->Width, r->Height);
}

static void print_region(GpRegion *region, GpGraphics *g)
{
    UINT size = 0, written = 0;
    BYTE *data;
    BOOL infinite = FALSE, empty = FALSE;
    GpRectF bounds = {0};

    GdipGetRegionDataSize(region, &size);
    data = malloc(size + 1);
    GdipGetRegionData(region, data, size, &written);
    GdipIsInfiniteRegion(region, g, &infinite);
    GdipIsEmptyRegion(region, g, &empty);
    GdipGetRegionBounds(region, g, &bounds);
    p(" rgn %u %llx %d %d %a %a %a %a", written, fnv(data, written), infinite, empty,
      bounds.X, bounds.Y, bounds.Width, bounds.Height);
    free(data);
}

static void print_graphics_state(GpGraphics *g)
{
    GpRectF r;
    GpRect ri;
    GpRegion *region;
    GpMatrix *m;
    REAL e[6];
    BOOL empty = FALSE;

    print_rectf("cb", GdipGetClipBounds(g, &r), &r);
    print_rectf("vb", GdipGetVisibleClipBounds(g, &r), &r);
    p(" vbi %d", GdipGetVisibleClipBoundsI(g, &ri));
    p(" %d %d %d %d", ri.X, ri.Y, ri.Width, ri.Height);
    p(" ce %d", GdipIsClipEmpty(g, &empty));
    p(" %d", empty);
    GdipCreateRegion(&region);
    GdipGetClip(g, region);
    print_region(region, g);
    GdipDeleteRegion(region);
    GdipCreateMatrix(&m);
    GdipGetWorldTransform(g, m);
    GdipGetMatrixElements(m, e);
    p(" wt %a %a %a %a %a %a\n", e[0], e[1], e[2], e[3], e[4], e[5]);
    GdipDeleteMatrix(m);
}

/* ---------- targets */

struct target
{
    /* 0: a memory DC with a 32-bit DIB, 1: a bitmap, 2: a memory DC with a device-dependent bitmap, 3: a memory DC
     * with a DIB of 32 bits with masks, 24 or 16 bits */
    int kind;
    HDC hdc;
    HBITMAP dib, old_bitmap;
    DWORD *bits;
    int stride;
    GpBitmap *bitmap;
    PixelFormat format;
    HFONT font;
    HBRUSH brush;
    HPEN pen;
};

static void target_create(struct target *t, int kind, PixelFormat format)
{
    memset(t, 0, sizeof(*t));
    t->kind = kind;
    t->format = format;
    if (kind != 1)
    {
        struct
        {
            BITMAPINFOHEADER header;
            DWORD masks[3];
        } info;

        memset(&info, 0, sizeof(info));
        info.header.biSize = sizeof(info.header);
        info.header.biWidth = W;
        info.header.biHeight = -H;
        info.header.biPlanes = 1;
        info.header.biBitCount = 32;
        info.header.biCompression = BI_RGB;
        if (kind == 3)
        {
            switch (rnd() % 4)
            {
            case 0: case 1:
                info.header.biCompression = BI_BITFIELDS;
                info.masks[0] = rnd() & 1 ? 0xff0000 : 0xff;
                info.masks[1] = 0xff00;
                info.masks[2] = info.masks[0] == 0xff ? 0xff0000 : 0xff;
                break;
            case 2:
                info.header.biBitCount = 24;
                break;
            default:
                info.header.biBitCount = 16;
                break;
            }
        }
        t->hdc = CreateCompatibleDC(0);
        if (kind == 2)
        {
            HDC screen = GetDC(0);

            t->dib = CreateCompatibleBitmap(screen, W, H);
            ReleaseDC(0, screen);
            t->stride = W * 4;
        }
        else
        {
            t->dib = CreateDIBSection(t->hdc, (BITMAPINFO *)&info, DIB_RGB_COLORS, (void **)&t->bits, NULL, 0);
            t->stride = (W * info.header.biBitCount + 31) / 32 * 4;
        }
        p(" dc %d %d %lx\n", info.header.biBitCount, (int)info.header.biCompression, info.masks[0]);
        t->old_bitmap = SelectObject(t->hdc, t->dib);
        t->font = CreateFontW(-13, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, 0, 0, L"Tahoma");
        t->brush = CreateSolidBrush(RGB(10, 200, 30));
        t->pen = CreatePen(PS_DASH, 1, RGB(200, 10, 30));
    }
    else
        GdipCreateBitmapFromScan0(W, H, 0, format, NULL, &t->bitmap);
}

static void target_destroy(struct target *t)
{
    if (t->kind != 1)
    {
        SelectObject(t->hdc, t->old_bitmap);
        DeleteObject(t->dib);
        DeleteDC(t->hdc);
        DeleteObject(t->font);
        DeleteObject(t->brush);
        DeleteObject(t->pen);
    }
    else
        GdipDisposeImage((GpImage *)t->bitmap);
}

static void target_pixels(struct target *t, int fill)
{
    BitmapData data;
    GpRect rect = {0, 0, W, H};
    DWORD *bits;
    int i, pattern = rint_(0, 3);
    DWORD c1 = rcolor(), c2 = rcolor();

    if (t->kind != 1 && t->kind != 0)
    {
        /* the bytes of the DIB or the bitmap */
        BYTE *rows = malloc(t->stride * H);

        GdiFlush();
        if (fill)
        {
            for (i = 0; i < t->stride * H; i++)
            {
                DWORD c = pattern == 0 ? c1 : pattern == 1 ? ((i / 28) % 2 ? c1 : c2) : pattern == 2 ? rcolor() : 0;
                rows[i] = c >> (8 * (i % 4));
            }
            if (t->kind == 2)
                SetBitmapBits(t->dib, t->stride * H, rows);
            else
                memcpy(t->bits, rows, t->stride * H);
        }
        else
        {
            if (t->kind == 2)
                GetBitmapBits(t->dib, t->stride * H, rows);
            else
                memcpy(rows, t->bits, t->stride * H);
            p(" px %llx\n", fnv(rows, t->stride * H));
        }
        free(rows);
        return;
    }
    if (t->kind == 0)
    {
        GdiFlush();
        bits = t->bits;
    }
    else
    {
        GdipBitmapLockBits(t->bitmap, &rect, ImageLockModeRead | ImageLockModeWrite, t->format, &data);
        bits = data.Scan0;
    }
    if (fill)
    {
        for (i = 0; i < W * H; i++)
        {
            switch (pattern)
            {
            case 0: bits[i] = c1; break;
            case 1: bits[i] = (i / 7) % 2 ? c1 : c2; break;
            case 2: bits[i] = rcolor(); break;
            default: bits[i] = 0; break;
            }
            /* premultiplied pixels keep their colour under their alpha */
            if (t->kind == 1 && t->format == PixelFormat32bppPARGB)
            {
                BYTE a = bits[i] >> 24, r = bits[i] >> 16, g = bits[i] >> 8, b = bits[i];
                if (r > a) r = a;
                if (g > a) g = a;
                if (b > a) b = a;
                bits[i] = ((DWORD)a << 24) | ((DWORD)r << 16) | ((DWORD)g << 8) | b;
            }
        }
    }
    else
        p(" px %llx\n", fnv(bits, W * H * 4));
    if (t->kind == 1)
        GdipBitmapUnlockBits(t->bitmap, &data);
}

static void random_dc_state(struct target *t)
{
    HDC hdc = t->hdc;
    XFORM xf;

    SetGraphicsMode(hdc, GM_ADVANCED);
    ModifyWorldTransform(hdc, NULL, MWT_IDENTITY);
    SetGraphicsMode(hdc, GM_COMPATIBLE);
    SetMapMode(hdc, MM_TEXT);
    SetWindowOrgEx(hdc, 0, 0, NULL);
    SetViewportOrgEx(hdc, 0, 0, NULL);
    SelectClipRgn(hdc, NULL);
    SetPolyFillMode(hdc, ALTERNATE);
    MoveToEx(hdc, 0, 0, NULL);
    SelectObject(hdc, GetStockObject(SYSTEM_FONT));
    SelectObject(hdc, GetStockObject(WHITE_BRUSH));
    SelectObject(hdc, GetStockObject(BLACK_PEN));
    SetTextColor(hdc, 0);
    SetBkMode(hdc, OPAQUE);
    SetTextAlign(hdc, TA_LEFT | TA_TOP);
    if (rnd() % 3 == 0)
        return;

    switch (rnd() % 7)
    {
    case 0: case 1:
        break;
    case 2:
        SetWindowOrgEx(hdc, rint_(-5, 5), rint_(-5, 5), NULL);
        break;
    case 3:
        SetViewportOrgEx(hdc, rint_(-5, 5), rint_(-5, 5), NULL);
        break;
    case 4:
        SetMapMode(hdc, MM_ANISOTROPIC);
        SetWindowExtEx(hdc, 100, 100, NULL);
        SetViewportExtEx(hdc, rint_(50, 150), rint_(50, 150), NULL);
        break;
    case 5:
        xf.eM11 = rcoord(0, 1) + 0.5f;
        xf.eM12 = 0.0f;
        xf.eM21 = 0.0f;
        xf.eM22 = rcoord(0, 1) + 0.5f;
        xf.eDx = rcoord(-5, 5);
        xf.eDy = rcoord(-5, 5);
        SetGraphicsMode(hdc, GM_ADVANCED);
        SetWorldTransform(hdc, &xf);
        break;
    default:
        SetGraphicsMode(hdc, GM_ADVANCED);
        break;
    }
    if (rnd() & 1)
    {
        HRGN r = CreateRectRgn(rint_(0, W / 2), rint_(0, H / 2), rint_(W / 2, W), rint_(H / 2, H));
        SelectClipRgn(hdc, r);
        DeleteObject(r);
    }
    if (rnd() & 1)
        SetPolyFillMode(hdc, WINDING);
    if (rnd() & 1)
        MoveToEx(hdc, rint_(0, W), rint_(0, H), NULL);
    if (rnd() & 1)
        SelectObject(hdc, t->font);
    if (rnd() & 1)
        SelectObject(hdc, t->brush);
    if (rnd() & 1)
        SelectObject(hdc, t->pen);
    SetTextColor(hdc, rnd() & 0xffffff);
    SetBkMode(hdc, rnd() & 1 ? OPAQUE : TRANSPARENT);
    SetTextAlign(hdc, rnd() & 1 ? TA_LEFT | TA_TOP : TA_CENTER | TA_BASELINE);
}

static void print_dc_state(struct target *t)
{
    HDC hdc = t->hdc;
    XFORM xf;
    POINT pt;
    SIZE sz;
    RECT rc;
    HRGN rgn = CreateRectRgn(0, 0, 0, 0);
    HGDIOBJ obj;
    int has;

    GetWorldTransform(hdc, &xf);
    p(" dc gm %d mm %d xf %a %a %a %a %a %a", GetGraphicsMode(hdc), GetMapMode(hdc),
      xf.eM11, xf.eM12, xf.eM21, xf.eM22, xf.eDx, xf.eDy);
    GetWindowOrgEx(hdc, &pt);
    p(" wo %d %d", pt.x, pt.y);
    GetViewportOrgEx(hdc, &pt);
    p(" vo %d %d", pt.x, pt.y);
    GetWindowExtEx(hdc, &sz);
    p(" we %d %d", sz.cx, sz.cy);
    GetViewportExtEx(hdc, &sz);
    p(" ve %d %d", sz.cx, sz.cy);
    GetCurrentPositionEx(hdc, &pt);
    p(" cp %d %d pfm %d path %d", pt.x, pt.y, GetPolyFillMode(hdc), GetPath(hdc, NULL, NULL, 0));
    has = GetClipRgn(hdc, rgn);
    p(" clip %d", has);
    if (has == 1)
    {
        DWORD size = GetRegionData(rgn, 0, NULL);
        BYTE *data = malloc(size);

        GetRegionData(rgn, size, (RGNDATA *)data);
        GetRgnBox(rgn, &rc);
        p(" %d %d %d %d %llx", rc.left, rc.top, rc.right, rc.bottom, fnv(data, size));
        free(data);
    }
    DeleteObject(rgn);
    obj = GetCurrentObject(hdc, OBJ_FONT);
    p(" font %d", obj == t->font ? 1 : obj == GetStockObject(SYSTEM_FONT) ? 2 : 0);
    obj = GetCurrentObject(hdc, OBJ_BRUSH);
    p(" brush %d", obj == t->brush ? 1 : obj == GetStockObject(WHITE_BRUSH) ? 2 : 0);
    obj = GetCurrentObject(hdc, OBJ_PEN);
    p(" pen %d", obj == t->pen ? 1 : obj == GetStockObject(BLACK_PEN) ? 2 : 0);
    p(" bmp %d", GetCurrentObject(hdc, OBJ_BITMAP) == t->dib);
    p(" tc %06lx bk %d ta %x\n", GetTextColor(hdc), GetBkMode(hdc), GetTextAlign(hdc));
}

/* ---------- tests */

static void test_visibility(GpGraphics *g)
{
    int i;

    for (i = 0; i < 8; i++)
    {
        BOOL v = -1, vi = -1;
        REAL x = rcoord(-30, W + 10), y = rcoord(-30, H + 10), w = rsize(), h = rsize();
        GpStatus s = GdipIsVisibleRect(g, x, y, w, h, &v), si;

        si = GdipIsVisibleRectI(g, (INT)x, (INT)y, (INT)w, (INT)h, &vi);
        p(" iv %d %d %d %d", s, v, si, vi);
    }
    p("\n");
    print_graphics_state(g);
}

static void test_region_rect(GpGraphics *g)
{
    GpRegion *region = random_region();
    int i;

    p("rr");
    for (i = 0; i < 6; i++)
    {
        BOOL v = -1;
        REAL x = rcoord(-30, W + 10), y = rcoord(-30, H + 10), w = rsize(), h = rsize();
        GpStatus s = GdipIsVisibleRegionRect(region, x, y, w, h, rnd() & 1 ? g : NULL, &v);

        p(" %d %d", s, v);
        if (rnd() & 1)
        {
            GpStatus si = GdipIsVisibleRegionRectI(region, (INT)x, (INT)y, (INT)w, (INT)h, g, &v);
            p(" %d %d", si, v);
        }
    }
    print_region(region, g);
    p("\n");
    GdipDeleteRegion(region);
}

static void test_fills(GpGraphics *g)
{
    GpBrush *brush = random_brush();
    GpRectF rects[24];
    GpPath *path;
    GpRegion *region;
    GpPen *pen;
    int i, n = rnd() % 3 ? rint_(1, 16) : rint_(17, 24);

    p("fr %d", GdipFillRectangle(g, brush, rcoord(-20, W), rcoord(-20, H), rsize(), rsize()));
    for (i = 0; i < n; i++)
    {
        rects[i].X = rcoord(-20, W);
        rects[i].Y = rcoord(-20, H);
        rects[i].Width = rsize();
        rects[i].Height = rsize();
        if (!(rnd() % 10))
        {
            /* a height lost in the sum: the rectangle has 3 points */
            rects[i].Y = 33554432.0f;
            rects[i].Height = 1.0f;
        }
    }
    p(" frs %d %d", n, GdipFillRectangles(g, brush, rects, n));
    path = random_path();
    p(" fp %d", GdipFillPath(g, brush, path));
    GdipCreatePen1(rcolor(), rnd() & 1 ? 1.0f : rcoord(1, 6), UnitPixel, &pen);
    GdipSetPenDashStyle(pen, (GpDashStyle)rint_(0, 4));
    GdipSetPenStartCap(pen, rnd() & 1 ? LineCapRound : LineCapFlat);
    GdipSetPenEndCap(pen, rnd() & 1 ? LineCapArrowAnchor : LineCapSquare);
    p(" dp %d", GdipDrawPath(g, pen, path));
    GdipDeletePen(pen);
    GdipDeletePath(path);
    region = random_region();
    p(" fg %d\n", GdipFillRegion(g, brush, region));
    GdipDeleteRegion(region);
    GdipDeleteBrush(brush);
}

static GpStringFormat *random_format(void)
{
    GpStringFormat *format;
    static const INT flags[] = {0, StringFormatFlagsNoWrap, StringFormatFlagsNoClip,
                                StringFormatFlagsNoWrap | StringFormatFlagsNoClip, StringFormatFlagsLineLimit};

    if (!(rnd() % 6))
    {
        GpStringFormat *generic;
        GdipStringFormatGetGenericTypographic(&generic);
        GdipCloneStringFormat(generic, &format);
        return format;
    }
    GdipCreateStringFormat(flags[rnd() % 5], LANG_NEUTRAL, &format);
    GdipSetStringFormatAlign(format, (StringAlignment)rint_(0, 2));
    GdipSetStringFormatLineAlign(format, (StringAlignment)rint_(0, 2));
    GdipSetStringFormatHotkeyPrefix(format, rint_(0, 2));
    if (rnd() & 1)
        GdipSetStringFormatTrimming(format, (StringTrimming)rint_(0, 5));
    return format;
}

/* the target that the thread draws on */
static __declspec(thread) struct target *cur_target;

/* GDIPDIFF_STEPS=1: the hash of the pixels of the DC or the bitmap drawn on, without taking random numbers */
static void step_hash(const char *tag)
{
    static __declspec(thread) BYTE rows[W * H * 4];
    struct target *t = cur_target;

    if (!t || !getenv("GDIPDIFF_STEPS"))
        return;
    if (t->kind == 1)
    {
        BitmapData data;
        GpRect rect = {0, 0, W, H};
        int y;

        if (GdipBitmapLockBits(t->bitmap, &rect, ImageLockModeRead, t->format, &data) != Ok)
        {
            p(" [%s locked]", tag);
            return;
        }
        for (y = 0; y < H; y++)
            memcpy(rows + y * W * 4, (BYTE *)data.Scan0 + y * data.Stride, W * 4);
        GdipBitmapUnlockBits(t->bitmap, &data);
        p(" [%s %llx]", tag, fnv(rows, W * H * 4));
        return;
    }
    GdiFlush();
    if (t->kind == 2)
        GetBitmapBits(t->dib, t->stride * H, rows);
    else
        memcpy(rows, t->bits, t->stride * H);
    p(" [%s %llx]", tag, fnv(rows, t->stride * H));
}

static void test_text(GpGraphics *g)
{
    GpFont *font;
    GpStringFormat *format = random_format();
    const WCHAR *string = strings[rnd() % ARRAY_SIZE(strings)];
    INT length = rnd() % 4 ? -1 : (INT)wcslen(string);
    GpRectF layout, bounds;
    INT fitted = -1, lines = -1, i;
    GpBrush *brush;
    CharacterRange ranges[3];
    GpRegion *regions[3];
    UINT16 glyphs[12];
    GpPointF positions[12];
    INT glyph_count, flags;
    GpMatrix *matrix = NULL;
    static const INT styles[] = {FontStyleRegular, FontStyleBold, FontStyleItalic, FontStyleUnderline,
                                 FontStyleStrikeout};
    static const Unit units[] = {UnitPixel, UnitPoint, UnitWorld, UnitPixel};

    INT style;

    /* On a DC that GDI draws text on, Wine's own gdiplus.dll hands ExtTextOutW one advance less than the glyphs of a
     * driver string, so that the length of an underline or a strikeout comes from the memory after them, and differs
     * from run to run (gdiplus-fast.patch gives the last advance). */
    style = styles[rnd() % 5];
    if (cur_target && cur_target->kind >= 2 && (style & (FontStyleUnderline | FontStyleStrikeout)))
        style = FontStyleRegular;
    GdipCreateFont(families[rnd() % family_count], rcoord(5, 30) + 1.0f, style, units[rnd() % 4], &font);
    GdipCreateSolidFill(rcolor(), (GpSolidFill **)&brush);
    layout.X = rcoord(-10, W);
    layout.Y = rcoord(-10, H);
    layout.Width = rnd() % 5 ? rsize() : 0.0f;
    layout.Height = rnd() % 5 ? rsize() : 0.0f;
    /* With a line alignment other than near, Wine's own gdiplus.dll measures the string first and takes its height
     * from bounds that GdipMeasureString leaves as they are when the rectangle is too narrow for its margins: from
     * the memory of the stack, which differs from run to run (gdiplus-draw.patch sets them to 0). */
    {
        StringAlignment line_align = StringAlignmentNear;

        GdipGetStringFormatLineAlign(format, &line_align);
        if (line_align != StringAlignmentNear && layout.Width > 0.0f && layout.Width < 64.0f)
            layout.Width += 64.0f;
    }

    memset(&bounds, 0, sizeof(bounds));
    p("ms %d", GdipMeasureString(g, string, length, font, &layout, rnd() & 1 ? format : NULL, &bounds, &fitted, &lines));
    p(" %a %a %a %a %d %d", bounds.X, bounds.Y, bounds.Width, bounds.Height, fitted, lines);

    for (i = 0; i < 3; i++)
    {
        ranges[i].First = rint_(0, 4);
        ranges[i].Length = rint_(0, 4);
        GdipCreateRegion(&regions[i]);
    }
    GdipSetStringFormatMeasurableCharacterRanges(format, rint_(1, 3), ranges);
    p(" mcr %d", GdipMeasureCharacterRanges(g, string, length, font, &layout, format, 3, regions));
    for (i = 0; i < 3; i++)
    {
        print_region(regions[i], g);
        GdipDeleteRegion(regions[i]);
    }

    p(" ds %d", GdipDrawString(g, string, length, font, &layout, rnd() & 1 ? format : NULL, brush));
    step_hash("ds");

    glyph_count = rint_(1, 12);
    flags = rint_(0, 3) & (DriverStringOptionsCmapLookup | DriverStringOptionsRealizedAdvance);
    for (i = 0; i < glyph_count; i++)
    {
        glyphs[i] = flags & DriverStringOptionsCmapLookup ? (UINT16)rint_(32, 126) : (UINT16)rint_(0, 90);
        positions[i].X = rcoord(0, W) + i * 7;
        positions[i].Y = rcoord(0, H);
    }
    if (rnd() & 1)
    {
        GdipCreateMatrix(&matrix);
        GdipRotateMatrix(matrix, rcoord(-90, 90), MatrixOrderAppend);
    }
    p(" dds %d", GdipDrawDriverString(g, glyphs, glyph_count, font, brush, positions, flags, matrix));
    step_hash("dds");
    memset(&bounds, 0, sizeof(bounds));
    p(" mds %d", GdipMeasureDriverString(g, glyphs, glyph_count, font, positions, flags, matrix, &bounds));
    p(" %a %a %a %a\n", bounds.X, bounds.Y, bounds.Width, bounds.Height);
    if (matrix)
        GdipDeleteMatrix(matrix);
    GdipDeleteBrush(brush);
    GdipDeleteStringFormat(format);
    GdipDeleteFont(font);
}

static void test_image(GpGraphics *g)
{
    GpBitmap *bitmap;
    GpImageAttributes *attributes = NULL;
    BitmapData data;
    GpRect rect = {0, 0, 13, 9};
    DWORD *bits;
    int i;

    GdipCreateBitmapFromScan0(13, 9, 0, rnd() & 1 ? PixelFormat32bppARGB : PixelFormat32bppPARGB, NULL, &bitmap);
    GdipBitmapLockBits(bitmap, &rect, ImageLockModeWrite, PixelFormat32bppARGB, &data);
    bits = data.Scan0;
    for (i = 0; i < 13 * 9; i++)
        bits[i] = rcolor();
    GdipBitmapUnlockBits(bitmap, &data);
    if (rnd() & 1)
    {
        ColorMatrix cm;

        memset(&cm, 0, sizeof(cm));
        for (i = 0; i < 5; i++)
            cm.m[i][i] = 1.0f;
        cm.m[3][3] = rcoord(0, 1);
        GdipCreateImageAttributes(&attributes);
        GdipSetImageAttributesColorMatrix(attributes, ColorAdjustTypeDefault, TRUE, &cm, NULL, ColorMatrixFlagsDefault);
    }
    p("di %d\n", GdipDrawImageRectRect(g, (GpImage *)bitmap, rcoord(-5, W), rcoord(-5, H), rsize(), rsize(),
      (REAL)rint_(0, 6), (REAL)rint_(0, 4), (REAL)rint_(1, 13), (REAL)rint_(1, 9), UnitPixel, attributes, NULL, NULL));
    if (attributes)
        GdipDisposeImageAttributes(attributes);
    GdipDisposeImage((GpImage *)bitmap);
}

/* An image as the interface of an application draws them: of some format, opaque, transparent (0), mostly
 * transparent, with a transparent border, of random pixels, or with premultiplied pixels of alpha 0 and some colour */
static GpBitmap *random_image(int *width, int *height, BYTE **buffer, int panel)
{
    static const PixelFormat formats[] = {PixelFormat32bppRGB, PixelFormat24bppRGB, PixelFormat16bppRGB555,
        PixelFormat16bppRGB565, PixelFormat16bppARGB1555, PixelFormat8bppIndexed, PixelFormat4bppIndexed,
        PixelFormat1bppIndexed, PixelFormat48bppRGB, PixelFormat64bppARGB};
    PixelFormat format;
    int w, h, pattern, x, y, stride;
    GpRect rect = {0, 0, 0, 0};
    BitmapData data;
    GpBitmap *bitmap;
    DWORD *bits;

    if (panel)
    {
        /* a panel of an interface: premultiplied, and as large as gdiplus-draw.patch looks into */
        format = PixelFormat32bppPARGB;
        w = rint_(48, 120);
        h = rint_(43, 90);
    }
    else
    {
        /* mostly the formats of an interface, large enough for what gdiplus-draw.patch does with them */
        format = rnd() % 3 ? (rnd() % 3 ? PixelFormat32bppPARGB : PixelFormat32bppARGB) :
                 formats[rnd() % ARRAY_SIZE(formats)];
        w = rnd() % 3 ? rint_(48, 120) : rint_(1, 48);
        h = rnd() % 3 ? rint_(43, 90) : rint_(1, 43);
    }
    /* a panel has a transparent border more often than not */
    pattern = panel && rnd() % 2 ? (rnd() & 1 ? 3 : 7) : (int)(rnd() % 8);
    rect.Width = w;
    rect.Height = h;
    *width = w;
    *height = h;
    *buffer = NULL;
    if (!(rnd() % 8) && format == PixelFormat32bppPARGB)
    {
        /* rows from the bottom up */
        stride = w * 4;
        *buffer = calloc(h, stride);
        GdipCreateBitmapFromScan0(w, h, -stride, format, *buffer + (h - 1) * stride, &bitmap);
    }
    else
        GdipCreateBitmapFromScan0(w, h, 0, format, NULL, &bitmap);
    if (!bitmap)
        return NULL;
    if (GdipBitmapLockBits(bitmap, &rect, ImageLockModeWrite, pattern == 5 ? PixelFormat32bppPARGB :
                           PixelFormat32bppARGB, &data) != Ok)
    {
        p(" lock failed");
        return bitmap;
    }
    for (y = 0; y < h; y++)
    {
        bits = (DWORD *)((BYTE *)data.Scan0 + y * data.Stride);
        for (x = 0; x < w; x++)
        {
            switch (pattern)
            {
            case 0: bits[x] = 0xff000000 | (rnd() & 0xffffff); break;
            case 1: bits[x] = 0; break;
            case 2: bits[x] = rnd() % 16 ? 0 : rcolor(); break;
            case 3:
                bits[x] = x < w / 4 || x >= w - w / 5 || y < h / 3 || y >= h - 2 ? 0 : 0xff000000 | (rnd() & 0xffffff);
                break;
            case 4: bits[x] = rcolor(); break;
            case 5: bits[x] = rnd() % 8 ? 0 : rnd() & 1 ? rnd() & 0xffffff : 0xff000000 | (rnd() & 0xffffff); break;
            case 6:
            {
                /* nearly opaque: a few pixels of alpha 254, 192 or 128 */
                static const DWORD alphas[] = {0xfe000000, 0xc0000000, 0x80000000};
                bits[x] = (rnd() % 24 ? 0xff000000 : alphas[rnd() % 3]) | (rnd() & 0xffffff);
                break;
            }
            default:
                /* an opaque block with a few such pixels, in a transparent border */
                bits[x] = x < w / 5 || x >= w - w / 4 || y < h / 4 || y >= h - 3 ? 0 :
                          (rnd() % 40 ? 0xff000000 : 0x80000000) | (rnd() & 0xffffff);
                break;
            }
        }
    }
    GdipBitmapUnlockBits(bitmap, &data);
    p(" img %x %d %d %d", format, w, h, pattern);
    return bitmap;
}

static void test_images(GpGraphics *g, struct target *t)
{
    int i, n = rint_(2, 6), mirrored = 0, plain = 0;

    if (t->hdc && !(rnd() % 6))
    {
        SetLayout(t->hdc, LAYOUT_RTL);
        mirrored = 1;
    }
    p("images %d", mirrored);
    /* half the time on a DC that GDI draws on, its pixels as they are: images that are not stretched are drawn by GDI,
     * as on the windows and memory DCs of an interface */
    if (t->kind >= 2 && rnd() % 2)
    {
        GdipResetWorldTransform(g);
        GdipSetPageUnit(g, UnitPixel);
        GdipSetPageScale(g, 1.0f);
        GdipSetCompositingMode(g, CompositingModeSourceOver);
        p(" plain");
        plain = 1;
    }
    for (i = 0; i < n; i++)
    {
        int w, h, sx, sy, sw, sh;
        BYTE *buffer;
        GpBitmap *image = random_image(&w, &h, &buffer, plain && rnd() % 4);
        GpImageAttributes *attributes = NULL;
        BitmapData data;
        GpRect rect = {0, 0, 1, 1};
        int locked = 0;

        if (!image)
            continue;
        if (!(rnd() % 10))
        {
            GdipCreateImageAttributes(&attributes);
            GdipSetImageAttributesColorKeys(attributes, ColorAdjustTypeDefault, TRUE, 0xff000000, 0xff808080);
        }
        if (!(rnd() % 12))
            locked = GdipBitmapLockBits(image, &rect, ImageLockModeRead, PixelFormat32bppARGB, &data) == Ok;
        sx = rint_(0, w - 1);
        sy = rint_(0, h - 1);
        sw = rint_(1, w - sx);
        sh = rint_(1, h - sy);
        switch (rnd() % 10)
        {
        case 0: case 7: case 8:
            p(" whole %d", GdipDrawImageRectRectI(g, (GpImage *)image, rint_(-20, W), rint_(-20, H), w, h, 0, 0, w, h,
              UnitPixel, attributes, NULL, NULL));
            break;
        case 1: case 9:
            p(" part %d", GdipDrawImageRectRectI(g, (GpImage *)image, rint_(-20, W), rint_(-20, H), sw, sh, sx, sy, sw,
              sh, UnitPixel, attributes, NULL, NULL));
            break;
        case 2:
        {
            /* a fractional source and place, the same size */
            REAL fx = sx + (rnd() % 4) / 4.0f, fy = sy + (rnd() % 4) / 4.0f;
            REAL fw = (REAL)sw - (fx - sx), fh = (REAL)sh - (fy - sy);

            if (fw <= 0.0f || fh <= 0.0f)
                fw = fh = 1.0f;
            p(" frac %d", GdipDrawImageRectRect(g, (GpImage *)image, rcoord(-20, W), rcoord(-20, H), fw, fh, fx, fy,
              fw, fh, UnitPixel, attributes, NULL, NULL));
            break;
        }
        case 3:
            p(" stretch %d", GdipDrawImageRectRect(g, (GpImage *)image, rcoord(-20, W), rcoord(-20, H),
              sw + rint_(-2, 3), sh + rint_(-2, 3), sx, sy, sw, sh, UnitPixel, attributes, NULL, NULL));
            break;
        case 4:
            p(" at %d", GdipDrawImage(g, (GpImage *)image, rcoord(-20, W), rcoord(-20, H)));
            break;
        case 5:
            p(" pr %d", GdipDrawImagePointRectI(g, (GpImage *)image, rint_(-20, W), rint_(-20, H), sx, sy, sw, sh,
              UnitPixel));
            break;
        default:
            /* twice, larger first: the second reuses what the first drew with */
            p(" two %d", GdipDrawImageRectRectI(g, (GpImage *)image, rint_(-20, W), rint_(-20, H), w, h, 0, 0, w, h,
              UnitPixel, attributes, NULL, NULL));
            p(" %d", GdipDrawImageRectRectI(g, (GpImage *)image, rint_(-20, W), rint_(-20, H), sw, sh, sx, sy, sw, sh,
              UnitPixel, attributes, NULL, NULL));
            break;
        }
        step_hash("image");
        if (t->kind == 1 && !(rnd() % 8))
            p(" self %d", GdipDrawImageRectRectI(g, (GpImage *)t->bitmap, rint_(-20, W), rint_(-20, H), 30, 20, 0, 0,
              30, 20, UnitPixel, NULL, NULL, NULL));
        if (locked)
            GdipBitmapUnlockBits(image, &data);
        if (attributes)
            GdipDisposeImageAttributes(attributes);
        GdipDisposeImage((GpImage *)image);
        free(buffer);
    }
    p("\n");
    if (mirrored)
        SetLayout(t->hdc, 0);
}

static void test_containers(GpGraphics *g)
{
    GraphicsState s1, s2;
    GraphicsContainer c1;

    GdipSaveGraphics(g, &s1);
    random_clip(g);
    random_transform(g);
    p("c1");
    print_graphics_state(g);
    GdipBeginContainer2(g, &c1);
    p("c2r %llx", cur->rs);
    random_clip(g);
    p("c2 %llx", cur->rs);
    print_graphics_state(g);
    GdipSaveGraphics(g, &s2);
    random_clip(g);
    test_visibility(g);
    if (rnd() & 1)
    {
        GdipRestoreGraphics(g, s2);
        p("c3");
        print_graphics_state(g);
    }
    GdipEndContainer(g, c1);
    p("c4");
    print_graphics_state(g);
    if (rnd() & 1)
        test_fills(g);
    GdipRestoreGraphics(g, s1);
    p("c5");
    print_graphics_state(g);
    GdipRestoreGraphics(g, s1);
    p("c6");
    print_graphics_state(g);
}

static void run_target(struct target *t, int iteration)
{
    GpGraphics *g;
    GpStatus s;

    p("it %d kind %d fmt %x\n", iteration, t->kind, t->format);
    target_pixels(t, 1);
    if (t->kind != 1)
    {
        random_dc_state(t);
        s = GdipCreateFromHDC(t->hdc, &g);
    }
    else
        s = GdipGetImageGraphicsContext((GpImage *)t->bitmap, &g);
    p("g %d\n", s);
    if (s != Ok)
        return;
    cur_target = t;
    random_graphics_state(g);
    step_hash("state");
    test_visibility(g);
    test_region_rect(g);
    step_hash("visibility");
    test_fills(g);
    step_hash("fills");
    test_text(g);
    test_image(g);
    step_hash("image");
    test_images(g, t);
    test_containers(g);
    if (!(rnd() % 8))
        p("clear %d\n", GdipGraphicsClear(g, rcolor()));
    GdipDeleteGraphics(g);
    cur_target = NULL;
    if (t->kind != 1)
        print_dc_state(t);
    target_pixels(t, 0);
}

/* Repeated labels, cache collisions, the two glyph interpretations and
 * the stack/heap boundaries of the text path. Compare the pixels too. */
static void run_text_cache(void)
{
    static const int lengths[] = {31, 32, 33, 127, 128, 129};
    static const WCHAR label[] = L"A\x00c1" L"A00:12:34.56 ";
    struct target target;
    GpGraphics *graphics;
    GpFont *font;
    GpSolidFill *brush;
    WCHAR text[129];
    GpPointF points[129];
    GpRectF layout = {0, 0, W, H}, bounds;
    int i, j, k;

    for (i = 0; i < ARRAY_SIZE(text); i++)
    {
        text[i] = label[i % (ARRAY_SIZE(label) - 1)];
        points[i].X = 2 + (i % 12) * 7;
        points[i].Y = 12 + (i / 12) * 6;
    }
    target_create(&target, 1, PixelFormat32bppARGB);
    GdipCreateSolidFill(0xdf3599fc, &brush);
    for (i = 0; i < 24; i++)
    {
        /* Alternate two sizes, then overflow the pool and request them again. */
        int size = i < 4 || i >= 22 ? 11 + i % 2 : 6 + i;
        GdipCreateFont(families[0], size, FontStyleRegular, UnitPixel, &font);
        GdipGetImageGraphicsContext((GpImage *)target.bitmap, &graphics);
        GdipGraphicsClear(graphics, 0xff272727);
        for (j = 0; j < ARRAY_SIZE(lengths); j++)
        {
            memset(&bounds, 0, sizeof(bounds));
            p(" label %d", GdipMeasureString(graphics, text, lengths[j], font, &layout, NULL, &bounds, NULL, NULL));
            p(" %a %a", bounds.Width, bounds.Height);
            for (k = 0; k < 3; k++)
                p(" draw %d", GdipDrawDriverString(graphics, text, lengths[j], font, (GpBrush *)brush, points,
                                                  k == 1 ? 0 : DriverStringOptionsCmapLookup, NULL));
        }
        GdipDeleteGraphics(graphics);
        GdipDeleteFont(font);
        target_pixels(&target, 0);
    }
    GdipDeleteBrush((GpBrush *)brush);
    target_destroy(&target);
}

/* Axis-aligned timeline thumbnails. Cover both scan directions, padded
 * rows, fractional clipping, edge rounding and mirrored destinations. */
static void run_thumbnails(void)
{
    DWORD source[53][76], target[46][96];
    GpBitmap *src, *dst;
    GpGraphics *g;
    int i, x, y;

    for (y = 0; y < 53; y++)
        for (x = 0; x < 76; x++)
            source[y][x] = 0x80000000 | (x * 123 + y * 19571) % 0x7fffff;
    for (i = 0; i < 128; i++)
    {
        int stride = (i & 1 ? -1 : 1) * (int)sizeof(source[0]);
        PixelFormat fmt = i & 2 ? PixelFormat24bppRGB : PixelFormat32bppPARGB;
        REAL width = 12.25f + i % 74, height = 6.5f + i % 41;
        REAL left = -3.25f, top = -2.75f;
        GpStatus status;

        memset(target, 0x40, sizeof(target));
        if (i & 4) { left += width; width = -width; }
        if (i & 8) { top += height; height = -height; }
        GdipCreateBitmapFromScan0(73, 53, stride, fmt, (BYTE *)source[stride < 0 ? 52 : 0], &src);
        GdipCreateBitmapFromScan0(96, 46, sizeof(target[0]), PixelFormat32bppARGB, (BYTE *)target, &dst);
        GdipGetImageGraphicsContext((GpImage *)dst, &g);
        GdipSetInterpolationMode(g, InterpolationModeNearestNeighbor);
        GdipSetPixelOffsetMode(g, i & 16 ? PixelOffsetModeHalf : PixelOffsetModeNone);
        if (i & 32) GdipSetCompositingMode(g, CompositingModeSourceCopy);
        status = GdipDrawImageRectRect(g, (GpImage *)src, left, top, width, height,
                i & 64 ? 0.75f : 0, 0, i & 64 ? 69.5f : 73, 53, UnitPixel, NULL, NULL, NULL);
        GdipDeleteGraphics(g);
        p("thumb %d %d %llx\n", i, status, fnv(target, sizeof(target)));
        GdipDisposeImage((GpImage *)src);
        GdipDisposeImage((GpImage *)dst);
    }
}

static void run_targets(int iterations)
{
    static const PixelFormat formats[] = {PixelFormat32bppARGB, PixelFormat32bppPARGB, PixelFormat32bppRGB,
                                          PixelFormat24bppRGB};
    struct target t;
    int i;

    for (i = 0; i < iterations; i++)
    {
        int kind = i % 3 == 0 ? 0 : i % 3 == 1 ? 1 : 2 + (int)(rnd() & 1);

        target_create(&t, kind, formats[rnd() % 4]);
        if (kind == 1 && t.format == PixelFormat24bppRGB)
        {
            /* not 32-bit: GdipBitmapLockBits gives 24-bit rows, hashed as they are */
            target_destroy(&t);
            target_create(&t, 1, PixelFormat32bppARGB);
        }
        run_target(&t, i);
        target_destroy(&t);
    }
}

/* ---------- a window's graphics */

static void run_window(int iterations)
{
    /* never shown */
    HWND hwnd = CreateWindowW(L"STATIC", L"gdipdiff", WS_POPUP, 0, 0, W, H, NULL, NULL, NULL, NULL);
    int i;

    if (!hwnd)
    {
        p("win none\n");
        return;
    }
    for (i = 0; i < iterations; i++)
    {
        GpGraphics *g;
        GpStatus s = GdipCreateFromHWND(hwnd, &g);

        p("win %d %d\n", i, s);
        if (s != Ok)
            continue;
        random_graphics_state(g);
        test_visibility(g);
        test_text(g);
        test_fills(g);
        GdipDeleteGraphics(g);
    }
    DestroyWindow(hwnd);
}

/* ---------- metafiles */

static void run_metafiles(int iterations)
{
    int i;

    for (i = 0; i < iterations; i++)
    {
        HDC ref = CreateCompatibleDC(0);
        GpMetafile *metafile;
        GpGraphics *g;
        GpRectF frame = {0, 0, W, H};
        HENHMETAFILE hemf = NULL;
        EmfType type = rnd() & 1 ? EmfTypeEmfOnly : EmfTypeEmfPlusDual;
        UINT size;
        BYTE *data;
        GpStatus s = GdipRecordMetafile(ref, type, &frame, MetafileFrameUnitPixel, L"gdipdiff", &metafile);

        p("emf %d %d %d", i, type, s);
        if (s == Ok && GdipGetImageGraphicsContext((GpImage *)metafile, &g) == Ok)
        {
            random_transform(g);
            random_clip(g);
            test_fills(g);
            test_text(g);
            GdipDeleteGraphics(g);
            GdipGetHemfFromMetafile(metafile, &hemf);
            size = GetEnhMetaFileBits(hemf, 0, NULL);
            data = malloc(size + 1);
            GetEnhMetaFileBits(hemf, size, data);
            p(" %u %llx", size, fnv(data, size));
            free(data);
            DeleteEnhMetaFile(hemf);
        }
        p("\n");
        if (s == Ok)
            GdipDisposeImage((GpImage *)metafile);
        DeleteDC(ref);
    }
}

/* ---------- resolution of new bitmaps under each DPI awareness */

static DWORD WINAPI resolution_thread(void *arg)
{
    struct ctx *c = arg;
    GpBitmap *bitmap;
    REAL x = 0, y = 0;

    if (c->rs)
        SetThreadDpiAwarenessContext((DPI_AWARENESS_CONTEXT)(INT_PTR)(int)c->rs);
    GdipCreateBitmapFromScan0(3, 3, 0, PixelFormat32bppARGB, NULL, &bitmap);
    GdipGetImageHorizontalResolution((GpImage *)bitmap, &x);
    GdipGetImageVerticalResolution((GpImage *)bitmap, &y);
    GdipDisposeImage((GpImage *)bitmap);
    c->len = (size_t)(x * 1000) * 100000 + (size_t)(y * 1000);
    return 0;
}

static void run_resolutions(void)
{
    static const int contexts[] = {0, -1, -2, -3, -4, -1, 0, -5, -2};
    int i;

    for (i = 0; i < ARRAY_SIZE(contexts); i++)
    {
        struct ctx c = {(unsigned long long)(long long)contexts[i], NULL, 0, 0};
        HANDLE thread = CreateThread(NULL, 0, resolution_thread, &c, 0, NULL);

        WaitForSingleObject(thread, INFINITE);
        CloseHandle(thread);
        p("res %d %Iu\n", contexts[i], c.len);
    }
}

/* ---------- threads */

static int thread_iterations;

static DWORD WINAPI worker(void *arg)
{
    cur = arg;
    run_targets(thread_iterations);
    return 0;
}

static void run_threads(unsigned long long seed, int iterations)
{
    struct ctx alone[4], together[4];
    HANDLE threads[4];
    struct ctx *main_ctx = cur;
    int i;

    thread_iterations = iterations;
    for (i = 0; i < 4; i++)
    {
        memset(&alone[i], 0, sizeof(alone[i]));
        alone[i].rs = seed + 1000 * (i + 1);
        cur = &alone[i];
        run_targets(iterations);
    }
    for (i = 0; i < 4; i++)
    {
        memset(&together[i], 0, sizeof(together[i]));
        together[i].rs = seed + 1000 * (i + 1);
        threads[i] = CreateThread(NULL, 0, worker, &together[i], 0, NULL);
    }
    WaitForMultipleObjects(4, threads, TRUE, INFINITE);
    cur = main_ctx;
    for (i = 0; i < 4; i++)
    {
        CloseHandle(threads[i]);
        p("thread %d %s %llx\n", i, alone[i].len == together[i].len && !memcmp(alone[i].buf, together[i].buf,
          alone[i].len) ? "same" : "DIFFERENT", fnv(alone[i].buf, alone[i].len));
        if (alone[i].len != together[i].len || memcmp(alone[i].buf, together[i].buf, alone[i].len))
        {
            size_t k = 0, n = min(alone[i].len, together[i].len);

            /* from the start of the first line that differs */
            while (k < n && alone[i].buf[k] == together[i].buf[k])
                k++;
            while (k > 0 && alone[i].buf[k - 1] != '\n')
                k--;
            p("alone   %.300s\n", alone[i].buf + k);
            p("together %.300s\n", together[i].buf + k);
        }
        fwrite(alone[i].buf, 1, alone[i].len, stdout);
        free(alone[i].buf);
        free(together[i].buf);
    }
}

int main(int argc, char **argv)
{
    struct GdiplusStartupInput input = {1, NULL, FALSE, FALSE};
    ULONG_PTR token;
    struct ctx main_ctx = {0};
    int iterations = argc > 1 ? atoi(argv[1]) : 100;
    unsigned long long seed = argc > 2 ? strtoull(argv[2], NULL, 0) : 88172645463325252ull;
    static const WCHAR *names[] = {L"Tahoma", L"Courier New", L"Noto Sans", L"DejaVu Serif"};
    int i;

    main_ctx.rs = seed;
    cur = &main_ctx;
    verbose = getenv("GDIPDIFF_VERBOSE") != NULL;
    GdiplusStartup(&token, &input, NULL);
    {
        /* which gdiplus.dll this is: gdipdiff.sh compares it with the file it meant */
        const BYTE *base = (const BYTE *)GetModuleHandleW(L"gdiplus.dll");
        const IMAGE_NT_HEADERS *nt = (const IMAGE_NT_HEADERS *)(base + ((const IMAGE_DOS_HEADER *)base)->e_lfanew);

        fprintf(stderr, "gdiplus.dll %08lx %08lx %s\n", (unsigned long)nt->FileHeader.TimeDateStamp,
                (unsigned long)nt->OptionalHeader.SizeOfImage,
                memcmp(base + 0x40, "Wine builtin DLL", 16) ? "native" : "builtin");
    }
    for (i = 0; i < ARRAY_SIZE(names); i++)
        if (GdipCreateFontFamilyFromName(names[i], NULL, &families[family_count]) == Ok)
            family_count++;
    if (!family_count)
        GdipGetGenericFontFamilySansSerif(&families[family_count++]);
    p("families %d\n", family_count);

    run_resolutions();
    run_thumbnails();
    run_targets(iterations);
    run_window(iterations / 10 + 1);
    run_metafiles(iterations / 5 + 1);
    run_targets(iterations / 4 + 1);
    run_text_cache();
    fwrite(main_ctx.buf, 1, main_ctx.len, stdout);
    main_ctx.len = 0;
    run_threads(seed, iterations / 10 + 1);
    fwrite(main_ctx.buf, 1, main_ctx.len, stdout);
    fflush(stdout);

    for (i = 0; i < family_count; i++)
        GdipDeleteFontFamily(families[i]);
    GdiplusShutdown(token);
    return 0;
}
