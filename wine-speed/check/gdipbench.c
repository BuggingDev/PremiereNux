/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Times text and images as an application's interface draws them. Text: 16 short labels (panel names, timecodes, clip
 * names) in four pixel sizes of Tahoma, measured with GdipMeasureString and drawn with GdipDrawString on a 32-bit ARGB
 * bitmap and on a memory DC with a DIB section, the font changing from call to call. Images, as Adobe Premiere Pro
 * draws its panels (the sizes and the share of transparent pixels of its own): an opaque panel of 961x117, a mostly
 * transparent strip of 902x58 and an empty one, an icon of 42x24, drawn on a memory DC with a bitmap of the screen's
 * format, as on a window; a mostly transparent strip of 961x35 drawn on a 32-bit bitmap; a 640x360 thumbnail of 24 bits
 * drawn smaller into a cell that shows a part of it. Prints the microseconds per call of each, and a hash of the last
 * bounds and of every image drawn on: it is the same with every gdiplus.dll that draws the same. The first tenth of
 * the rounds warms the caches up and is not counted. wine-speed/build.sh builds it (BENCH_EXE=...), gdipbench.sh runs
 * it with several DLLs.
 *   gdipbench [ROUNDS]     (default 200: 64 calls of each text call and one of each image a round) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windef.h>
#include <winbase.h>
#include <wingdi.h>
#include <winuser.h>
#include <objbase.h>
#include <gdiplus.h>

#define W 512
#define H 64

static double now(void)
{
    LARGE_INTEGER count, freq;

    QueryPerformanceCounter(&count);
    QueryPerformanceFrequency(&freq);
    return (double)count.QuadPart / (double)freq.QuadPart;
}

static unsigned long long hash(const void *data, size_t size, unsigned long long h)
{
    const unsigned char *p = data;

    while (size--)
        h = (h ^ *p++) * 1099511628211ull;
    return h;
}

static unsigned int seed = 12345;

static unsigned int rnd(void)
{
    seed = seed * 1103515245 + 12345;
    return seed >> 8;
}

/* KIND 0: opaque; 1: transparent but for some partly transparent and opaque runs in the middle rows; 2: transparent */
static GpBitmap *make_image(int w, int h, PixelFormat format, int kind)
{
    GpRect rect = {0, 0, w, h};
    BitmapData data;
    GpBitmap *bitmap;
    int x, y;

    GdipCreateBitmapFromScan0(w, h, 0, format, NULL, &bitmap);
    GdipBitmapLockBits(bitmap, &rect, ImageLockModeWrite, PixelFormat32bppARGB, &data);
    for (y = 0; y < h; y++)
    {
        DWORD *row = (DWORD *)((BYTE *)data.Scan0 + y * data.Stride);

        for (x = 0; x < w; x++)
        {
            DWORD alpha = 0;

            if (kind == 0)
                alpha = 255;
            else if (kind == 1 && y >= h * 3 / 10 && y < h * 3 / 4 && x % 97 < 18)
                alpha = x % 97 < 3 ? 40 + rnd() % 200 : 255;
            row[x] = alpha << 24 | (rnd() & 0xffffff);
        }
    }
    GdipBitmapUnlockBits(bitmap, &data);
    return bitmap;
}

static unsigned long long hash_image(GpBitmap *bitmap, unsigned long long h)
{
    BitmapData data;
    GpRect rect = {0, 0, 0, 0};
    UINT width, height;
    int y;

    GdipGetImageWidth((GpImage *)bitmap, &width);
    GdipGetImageHeight((GpImage *)bitmap, &height);
    rect.Width = width;
    rect.Height = height;
    GdipBitmapLockBits(bitmap, &rect, ImageLockModeRead, PixelFormat32bppARGB, &data);
    for (y = 0; y < (int)height; y++)
        h = hash((BYTE *)data.Scan0 + y * data.Stride, width * 4, h);
    GdipBitmapUnlockBits(bitmap, &data);
    return h;
}

/* microseconds per call of the image draws, in the order of the names */
static const char *image_names[] = {"panel", "sparse", "empty", "icon", "strip", "thumb"};

static unsigned long long time_images(int rounds, double *t, unsigned long long h)
{
    GpBitmap *panel = make_image(961, 117, PixelFormat32bppPARGB, 0);
    GpBitmap *sparse = make_image(902, 58, PixelFormat32bppPARGB, 1);
    GpBitmap *empty = make_image(902, 58, PixelFormat32bppPARGB, 2);
    GpBitmap *icon = make_image(42, 24, PixelFormat32bppPARGB, 0);
    GpBitmap *strip = make_image(961, 35, PixelFormat32bppPARGB, 1);
    GpBitmap *thumb = make_image(640, 360, PixelFormat24bppRGB, 0);
    GpBitmap *target = make_image(1000, 40, PixelFormat32bppPARGB, 0);
    GpBitmap *cell = make_image(27, 79, PixelFormat32bppPARGB, 0);
    HDC screen = GetDC(0), hdc = CreateCompatibleDC(screen);
    HBITMAP ddb = CreateCompatibleBitmap(screen, 1024, 160), old;
    static DWORD pixels[1024 * 160];
    GpGraphics *g;
    double t0;
    int r, i;

    ReleaseDC(0, screen);
    old = SelectObject(hdc, ddb);
    for (i = 0; i < 1024 * 160; i++)
        pixels[i] = 0xff000000 | (rnd() & 0xffffff);
    SetBitmapBits(ddb, sizeof(pixels), pixels);
    memset(t, 0, 6 * sizeof(*t));
    for (r = -rounds / 10; r < rounds; r++)
    {
        GdipCreateFromHDC(hdc, &g);
        t0 = now();
        GdipDrawImageRectRectI(g, (GpImage *)panel, 3, 5, 961, 117, 0, 0, 961, 117, UnitPixel, NULL, NULL, NULL);
        if (r >= 0) t[0] += now() - t0;
        t0 = now();
        GdipDrawImageRectRectI(g, (GpImage *)sparse, 10, 20, 902, 58, 0, 0, 902, 58, UnitPixel, NULL, NULL, NULL);
        if (r >= 0) t[1] += now() - t0;
        t0 = now();
        GdipDrawImageRectRectI(g, (GpImage *)empty, 10, 80, 902, 58, 0, 0, 902, 58, UnitPixel, NULL, NULL, NULL);
        if (r >= 0) t[2] += now() - t0;
        t0 = now();
        GdipDrawImageRectRectI(g, (GpImage *)icon, 20 + r % 16 * 50, 30, 42, 24, 0, 0, 42, 24, UnitPixel, NULL, NULL,
                               NULL);
        if (r >= 0) t[3] += now() - t0;
        GdipDeleteGraphics(g);

        GdipGetImageGraphicsContext((GpImage *)target, &g);
        t0 = now();
        GdipDrawImageRectRectI(g, (GpImage *)strip, 0, 2, 961, 35, 0, 0, 961, 35, UnitPixel, NULL, NULL, NULL);
        if (r >= 0) t[4] += now() - t0;
        GdipDeleteGraphics(g);

        GdipGetImageGraphicsContext((GpImage *)cell, &g);
        GdipSetInterpolationMode(g, InterpolationModeNearestNeighbor);
        t0 = now();
        GdipDrawImageRectRect(g, (GpImage *)thumb, -40.5f, 0, 140.4f, 79, 0, 0, 640, 360, UnitPixel, NULL, NULL, NULL);
        if (r >= 0) t[5] += now() - t0;
        GdipDeleteGraphics(g);
    }
    for (i = 0; i < 6; i++)
        t[i] = t[i] * 1e6 / rounds;

    GetBitmapBits(ddb, sizeof(pixels), pixels);
    h = hash(pixels, sizeof(pixels), h);
    h = hash_image(target, h);
    h = hash_image(cell, h);
    SelectObject(hdc, old);
    DeleteObject(ddb);
    DeleteDC(hdc);
    GdipDisposeImage((GpImage *)panel);
    GdipDisposeImage((GpImage *)sparse);
    GdipDisposeImage((GpImage *)empty);
    GdipDisposeImage((GpImage *)icon);
    GdipDisposeImage((GpImage *)strip);
    GdipDisposeImage((GpImage *)thumb);
    GdipDisposeImage((GpImage *)target);
    GdipDisposeImage((GpImage *)cell);
    return h;
}

int main(int argc, char **argv)
{
    static const WCHAR *labels[] = {L"00:00:12:34", L"Video 1", L"Audio 1", L"Effect Controls",
                                    L"Program: Sequence 01", L"A001_C003_0412XY.mp4", L"Lumetri Color",
                                    L"Essential Graphics", L"1920 x 1080 (1.0)", L"Fit", L"Full", L"Opacity", L"Motion",
                                    L"Masks", L"Position", L"960.0   540.0"};
    static const float sizes[] = {11, 12, 13, 15};
    int rounds = argc > 1 && atoi(argv[1]) > 0 ? atoi(argv[1]) : 200;
    struct GdiplusStartupInput input = {1};
    BITMAPINFO bmi = {{sizeof(BITMAPINFOHEADER), W, -H, 1, 32, BI_RGB}};
    GpRectF layout = {2, 2, W - 4, H - 4}, bounds = {0};
    unsigned long long h = 14695981039346656037ull;
    double t0, t_measure = 0, t_bitmap = 0, t_hdc = 0, t_images[6];
    GpFontFamily *family;
    GpFont *fonts[4];
    GpSolidFill *brush;
    GpStringFormat *format;
    GpBitmap *bitmap;
    GpGraphics *g;
    ULONG_PTR token;
    void *bits;
    HBITMAP dib;
    HDC hdc;
    int r, i, j, calls = 0;

    GdiplusStartup(&token, &input, NULL);
    {
        /* which gdiplus.dll this is: gdipbench.sh checks that it is the one it placed */
        const BYTE *base = (const BYTE *)GetModuleHandleW(L"gdiplus.dll");

        fprintf(stderr, "gdiplus.dll %s\n", memcmp(base + 0x40, "Wine builtin DLL", 16) ? "native" : "builtin");
    }
    /* Optional local font for the UI benchmark. No Adobe fonts are distributed. */
    if (argc > 2 && !AddFontResourceExW(L"C:\\AdobeClean-Regular.ttf", FR_PRIVATE, NULL))
    {
        fprintf(stderr, "cannot load AdobeClean-Regular.ttf\n");
        return 1;
    }
    if (GdipCreateFontFamilyFromName(argc > 2 ? L"Adobe Clean" : L"Tahoma", NULL, &family) != Ok)
    {
        fprintf(stderr, "requested font unavailable\n");
        return 1;
    }
    for (i = 0; i < 4; i++)
        GdipCreateFont(family, sizes[i], FontStyleRegular, UnitPixel, &fonts[i]);
    GdipCreateSolidFill(0xffd8d8d8, &brush);
    GdipCreateStringFormat(0, LANG_NEUTRAL, &format);
    GdipCreateBitmapFromScan0(W, H, 0, PixelFormat32bppARGB, NULL, &bitmap);
    hdc = CreateCompatibleDC(0);
    dib = CreateDIBSection(hdc, &bmi, DIB_RGB_COLORS, &bits, NULL, 0);
    SelectObject(hdc, dib);

    for (r = -rounds / 10; r < rounds; r++)
        for (i = 0; i < 16; i++)
            for (j = 0; j < 4; j++)
            {
                GpFont *font = fonts[(i + j) % 4];

                GdipGetImageGraphicsContext((GpImage *)bitmap, &g);
                t0 = now();
                GdipMeasureString(g, labels[i], -1, font, &layout, format, &bounds, NULL, NULL);
                if (r >= 0) t_measure += now() - t0;
                t0 = now();
                GdipDrawString(g, labels[i], -1, font, &layout, format, (GpBrush *)brush);
                if (r >= 0) t_bitmap += now() - t0;
                GdipDeleteGraphics(g);

                GdipCreateFromHDC(hdc, &g);
                t0 = now();
                GdipDrawString(g, labels[i], -1, font, &layout, format, (GpBrush *)brush);
                if (r >= 0) t_hdc += now() - t0;
                GdipDeleteGraphics(g);
                if (r >= 0) calls++;
            }

    {
        GpRect rect = {0, 0, W, H};
        BitmapData data;

        h = hash(&bounds, sizeof(bounds), h);
        GdipBitmapLockBits(bitmap, &rect, ImageLockModeRead, PixelFormat32bppARGB, &data);
        for (i = 0; i < H; i++)
            h = hash((BYTE *)data.Scan0 + i * data.Stride, W * 4, h);
        GdipBitmapUnlockBits(bitmap, &data);
        GdiFlush();
        h = hash(bits, W * H * 4, h);
    }
    h = time_images(rounds, t_images, h);
    printf("measure %.2f draw_bitmap %.2f draw_hdc %.2f calls %d hash %016llx", t_measure * 1e6 / calls,
           t_bitmap * 1e6 / calls, t_hdc * 1e6 / calls, calls, h);
    for (i = 0; i < 6; i++)
        printf(" %s %.2f", image_names[i], t_images[i]);
    printf("\n");
    return 0;
}
