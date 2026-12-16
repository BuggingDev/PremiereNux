/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Times text as an application's interface draws it: 16 short labels (panel names, timecodes, clip names) in four
 * pixel sizes of Tahoma, measured with GdipMeasureString and drawn with GdipDrawString on a 32-bit ARGB bitmap and on a
 * memory DC with a DIB section, the font changing from call to call. Prints the microseconds per call of each, and a
 * hash of the last bounds and of both images: it is the same with every gdiplus.dll that draws the same. The first
 * tenth of the rounds warms the caches up and is not counted. wine-speed/build.sh builds it (BENCH_EXE=...),
 * gdipbench.sh runs it with several DLLs.
 *   gdipbench [ROUNDS]     (default 200: 64 calls of each a round) */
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
    double t0, t_measure = 0, t_bitmap = 0, t_hdc = 0;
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
    if (GdipCreateFontFamilyFromName(L"Tahoma", NULL, &family) != Ok)
    {
        fprintf(stderr, "no Tahoma\n");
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
    printf("measure %.2f draw_bitmap %.2f draw_hdc %.2f calls %d hash %016llx\n", t_measure * 1e6 / calls,
           t_bitmap * 1e6 / calls, t_hdc * 1e6 / calls, calls, h);
    return 0;
}
