/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Checks gdiplus-fast.patch, and the blend into bitmaps that gdiplus-text.patch and gdiplus-draw.patch change: the
 * functions are copied out of the original and the patched Wine 11.17 sources (extracted.h, made by extract.py;
 * tests/wine_speed.sh does it all) and run side by side on the same random input. Parts of Wine 11.17's gdiplus are
 * copied here as stand-ins (GdipBitmapGetPixel, GdipBitmapSetPixel).
 *   gdipcheck [REGIONS [PIXEL_ROUNDS [TIMING [RECTANGLES]]]]      (exit status 0 when every result matches) */
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef int INT;
typedef unsigned int UINT;
typedef int BOOL;
typedef int32_t LONG;
typedef uint32_t DWORD;
typedef uint8_t BYTE;
typedef int64_t INT64;
typedef uint32_t ARGB;
typedef INT PixelFormat;
typedef size_t SIZE_T;
typedef float REAL;
#define TRUE 1
#define FALSE 0
#define WINGDIPAPI
#define max(a, b) ((a) > (b) ? (a) : (b))
#define min(a, b) ((a) < (b) ? (a) : (b))

typedef struct { LONG left, top, right, bottom; } RECT;
typedef struct { REAL X, Y; } GpPointF;
typedef enum { Ok = 0, GenericError, InvalidParameter, OutOfMemory, ObjectBusy, InsufficientBuffer,
               NotImplemented } GpStatus;
typedef enum { FillModeAlternate, FillModeWinding } FillMode;
typedef enum { CompositingModeSourceOver, CompositingModeSourceCopy } CompositingMode;
#define PixelFormatPAlpha 0x00080000
#define PixelFormat24bppRGB 0x00021808
#define PixelFormat32bppRGB 0x00022009
#define PixelFormat32bppARGB 0x0026200A
#define PixelFormat32bppPARGB 0x000E200B

typedef struct { DWORD dwSize, iType, nCount, nRgnSize; RECT rcBound; } RGNDATAHEADER;
typedef struct { RGNDATAHEADER rdh; char Buffer[1]; } RGNDATA;
#define RDH_RECTANGLES 1

struct edge { int x; int y; BOOL rising; };
struct edge_list { struct edge *edges; size_t capacity; size_t length; };
struct span { int x[2]; int y; };
struct span_list { struct span *spans; size_t capacity; size_t length; };

typedef struct { int type; } GpImage;
typedef struct { GpImage image; INT width, height; PixelFormat format; BYTE *bits; INT stride; } GpBitmap;
typedef struct { GpImage *image; CompositingMode compmode; } GpGraphics;
typedef struct { INT Count; GpPointF *Points; BYTE *Types; } GpPathData;
typedef struct { FillMode fill; GpPathData pathdata; } GpPath;
enum { PathPointTypeStart = 0, PathPointTypeLine = 1, PathPointTypeBezier = 3, PathPointTypePathTypeMask = 7,
       PathPointTypeDashMode = 0x10, PathPointTypePathMarker = 0x20, PathPointTypeCloseSubpath = 0x80 };

static BOOL UnionRect(RECT *dst, const RECT *a, const RECT *b)
{
    BOOL ea = a->left >= a->right || a->top >= a->bottom, eb = b->left >= b->right || b->top >= b->bottom;
    if (ea && eb) { memset(dst, 0, sizeof(*dst)); return FALSE; }
    if (ea) { *dst = *b; return TRUE; }
    if (eb) { *dst = *a; return TRUE; }
    dst->left = min(a->left, b->left); dst->top = min(a->top, b->top);
    dst->right = max(a->right, b->right); dst->bottom = max(a->bottom, b->bottom);
    return TRUE;
}

static unsigned long pixel_calls;

/* GdipBitmapGetPixel and GdipBitmapSetPixel as in Wine 11.17 image.c, for the formats used here */
GpStatus GdipBitmapGetPixel(GpBitmap *bitmap, INT x, INT y, ARGB *color)
{
    BYTE r, g, b, a, *row;

    pixel_calls++;
    if (!bitmap || !color || x < 0 || y < 0 || x >= bitmap->width || y >= bitmap->height)
        return InvalidParameter;
    row = bitmap->bits + bitmap->stride * y;
    switch (bitmap->format)
    {
    case PixelFormat24bppRGB: r = row[x*3+2]; g = row[x*3+1]; b = row[x*3]; a = 255; break;
    case PixelFormat32bppRGB: r = row[x*4+2]; g = row[x*4+1]; b = row[x*4]; a = 255; break;
    case PixelFormat32bppARGB: r = row[x*4+2]; g = row[x*4+1]; b = row[x*4]; a = row[x*4+3]; break;
    case PixelFormat32bppPARGB:
        a = row[x*4+3];
        if (a == 0) { r = row[x*4+2]; g = row[x*4+1]; b = row[x*4]; }
        else
        {
            DWORD scaled_q = (255 << 15) / a;
            r = (row[x*4+2] > a) ? 0xff : (row[x*4+2] * scaled_q) >> 15;
            g = (row[x*4+1] > a) ? 0xff : (row[x*4+1] * scaled_q) >> 15;
            b = (row[x*4] > a) ? 0xff : (row[x*4] * scaled_q) >> 15;
        }
        break;
    default: return NotImplemented;
    }
    *color = (ARGB)a << 24 | r << 16 | g << 8 | b;
    return Ok;
}

GpStatus GdipBitmapSetPixel(GpBitmap *bitmap, INT x, INT y, ARGB color)
{
    BYTE a = color >> 24, r = color >> 16, g = color >> 8, b = color, *row;

    pixel_calls++;
    if (!bitmap || x < 0 || y < 0 || x >= bitmap->width || y >= bitmap->height)
        return InvalidParameter;
    row = bitmap->bits + bitmap->stride * y;
    switch (bitmap->format)
    {
    case PixelFormat24bppRGB: row[x*3+2] = r; row[x*3+1] = g; row[x*3] = b; break;
    case PixelFormat32bppRGB: *((DWORD*)(row)+x) = (r<<16)|(g<<8)|b; break;
    case PixelFormat32bppARGB: *((DWORD*)(row)+x) = ((DWORD)a<<24)|(r<<16)|(g<<8)|b; break;
    case PixelFormat32bppPARGB:
        r = (r * a + 127) / 255; g = (g * a + 127) / 255; b = (b * a + 127) / 255;
        *((DWORD*)(row)+x) = ((DWORD)a<<24)|(r<<16)|(g<<8)|b;
        break;
    default: return NotImplemented;
    }
    return Ok;
}

static const REAL RGN_ROUND_OFS = 0.03;

#include "extracted.h"

/* ---------- random numbers ---------- */
static uint64_t rng = 88172645463325252ull;
static uint32_t rnd(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return (uint32_t)rng; }
static int rndi(int lo, int hi) { return lo + (int)(rnd() % (uint32_t)(hi - lo + 1)); }
static float rndf(float lo, float hi) { return lo + (hi - lo) * (rnd() / 4294967296.0f); }

/* ---------- region checks ---------- */
enum { W = 640, H = 480 };

struct figure { GpPointF pts[4096]; int count; BOOL closed; };

static int make_shape(struct figure *figs, int kind)
{
    int f, i, nfig = 1;
    struct figure *fig = &figs[0];

    switch (kind)
    {
    case 0: /* random polygon */
        fig->count = rndi(3, 60);
        for (i = 0; i < fig->count; i++)
            fig->pts[i] = (GpPointF){ rndf(-40, W + 40), rndf(-40, H + 40) };
        fig->closed = TRUE;
        break;
    case 1: /* rounded rectangle, as a flattened path of a panel or button */
    {
        float x = rndf(-20, W / 2), y = rndf(-20, H / 2), w = rndf(4, W), h = rndf(4, H), r = rndf(0, 12);
        float cx[4] = { x + w - r, x + w - r, x + r, x + r }, cy[4] = { y + r, y + h - r, y + h - r, y + r };
        int c, k = 0;
        for (c = 0; c < 4; c++)
            for (i = 0; i <= 8; i++)
            {
                float t = (float)M_PI / 2 * (c - 1 + i / 8.0f);
                fig->pts[k++] = (GpPointF){ cx[c] + r * cosf(t), cy[c] + r * sinf(t) };
            }
        fig->count = k;
        fig->closed = TRUE;
        break;
    }
    case 2: /* audio waveform: many crossings on each scanline */
    {
        int n = rndi(200, 1800);
        float mid = rndf(100, H - 100), amp = rndf(10, 90);
        for (i = 0; i < n; i++)
            fig->pts[i] = (GpPointF){ W * i / (float)n, mid - amp * fabsf(sinf(i * 0.37f) * rndf(0.2f, 1)) };
        for (i = 0; i < n; i++)
            fig->pts[n + i] = (GpPointF){ W * (n - 1 - i) / (float)n, mid + amp * fabsf(cosf(i * 0.29f) * rndf(0.2f, 1)) };
        fig->count = 2 * n;
        fig->closed = TRUE;
        break;
    }
    default: /* several figures, some left open, as text outlines or a path with open figures */
        nfig = rndi(2, 6);
        for (f = 0; f < nfig; f++)
        {
            float x = rndf(0, W), y = rndf(0, H), r = rndf(2, 120);
            fig = &figs[f];
            fig->count = rndi(3, 40);
            for (i = 0; i < fig->count; i++)
            {
                float t = 2 * (float)M_PI * i / fig->count, rr = r * rndf(0.4f, 1);
                fig->pts[i] = (GpPointF){ x + rr * cosf(t), y + rr * sinf(t) };
            }
            fig->closed = rndi(0, 3) != 0;
        }
        break;
    }
    return nfig;
}

/* the edges flat_path_to_edge_list makes for these figures: the last figure is always closed */
static void figures_to_edges(struct figure *figs, int nfig, const RECT *bounds, struct edge_list *edges)
{
    int f, i;
    for (f = 0; f < nfig; f++)
    {
        for (i = 1; i < figs[f].count; i++)
            line_to_edge_list(figs[f].pts[i - 1], figs[f].pts[i], bounds, edges);
        if (figs[f].closed || f == nfig - 1)
            line_to_edge_list(figs[f].pts[figs[f].count - 1], figs[f].pts[0], bounds, edges);
    }
}

static void paint(const RGNDATA *data, BYTE *mask)
{
    const RECT *r = (const RECT *)data->Buffer;
    DWORD i;
    int x, y;
    memset(mask, 0, W * H);
    for (i = 0; i < data->rdh.nCount; i++)
        for (y = max(r[i].top, 0); y < min(r[i].bottom, H); y++)
            for (x = max(r[i].left, 0); x < min(r[i].right, W); x++)
                mask[y * W + x] = 1;
}

static struct edge_list copy_edges(const struct edge_list *e)
{
    struct edge_list c = { malloc(max(e->length, 1) * sizeof(struct edge)), e->length, e->length };
    if (e->length) memcpy(c.edges, e->edges, e->length * sizeof(struct edge));
    return c;
}

static int spans_equal(const struct span_list *a, const struct span_list *b)
{
    return a->length == b->length && (!a->length || !memcmp(a->spans, b->spans, a->length * sizeof(struct span)));
}

static int check_regions(int cases)
{
    static struct figure figs[8];
    static BYTE mask_old[W * H], mask_new[W * H];
    RECT bounds = { 0, 0, W, H };
    int c, bad = 0;
    unsigned long rects_old = 0, rects_new = 0, edges_total = 0, spans_checked = 0, unordered = 0;
    unsigned long kind_old[4] = { 0 }, kind_new[4] = { 0 };

    for (c = 0; c < cases; c++)
    {
        int kind = c % 4, nfig = make_shape(figs, kind);
        FillMode mode = (c / 4) % 2 ? FillModeWinding : FillModeAlternate;
        struct edge_list edges = { 0 }, e1, e2;
        RGNDATA *d_old = NULL, *d_new = NULL;
        struct span_list s1 = { 0 }, s2 = { 0 };
        RECT *ro, *rn;
        DWORD i, rows_old = 0;

        figures_to_edges(figs, nfig, &bounds, &edges);
        edges_total += edges.length;

        /* region path: get_path_hrgn */
        e1 = copy_edges(&edges);
        e2 = copy_edges(&edges);
        old_edge_list_to_rgndata(&e1, mode, &d_old);
        new_edge_list_to_rgndata(&e2, mode, &d_new);
        rects_old += d_old->rdh.nCount;
        rects_new += d_new->rdh.nCount;
        kind_old[kind] += d_old->rdh.nCount;
        kind_new[kind] += d_new->rdh.nCount;
        if (memcmp(&d_old->rdh, &d_new->rdh, sizeof(DWORD) * 2) || memcmp(&d_old->rdh.rcBound, &d_new->rdh.rcBound,
                                                                          sizeof(RECT)))
        {
            printf("case %d: header differs\n", c);
            bad++;
        }
        paint(d_old, mask_old);
        paint(d_new, mask_new);
        if (memcmp(mask_old, mask_new, sizeof(mask_old)))
        {
            printf("case %d (kind %d, mode %d): region differs\n", c, kind, mode);
            bad++;
        }
        /* the merged rectangles keep the order of the original ones, and only the bottom of a band grows */
        ro = (RECT *)d_old->Buffer;
        rn = (RECT *)d_new->Buffer;
        for (i = 1; i < d_old->rdh.nCount; i++)
            if (ro[i].top < ro[i - 1].top || (ro[i].top == ro[i - 1].top && ro[i].left < ro[i - 1].left))
                break;
        if (i < d_old->rdh.nCount)
            unordered++;  /* figures left open: the original rectangles are not in order either */
        else for (i = 1; i < d_new->rdh.nCount; i++)
            if (rn[i].top < rn[i - 1].top || (rn[i].top == rn[i - 1].top && rn[i].left < rn[i - 1].left))
            {
                printf("case %d: merged rectangles out of order at %u\n", c, i);
                bad++;
                break;
            }
        for (i = 0; i < d_old->rdh.nCount; i++)
            if (ro[i].bottom != ro[i].top + 1) rows_old++;
        if (rows_old)
        {
            printf("case %d: an original rectangle is not one scanline tall\n", c);
            bad++;
        }
        free(d_old);
        free(d_new);
        free(e1.edges);
        free(e2.edges);

        /* span path: region_element_to_spans; Wine 11.17 asserts on figures left open there (12.0 closes them) */
        for (i = 0; i < (DWORD)nfig; i++)
            if (!figs[i].closed && i != (DWORD)nfig - 1) break;
        if (i != (DWORD)nfig)
        {
            free(edges.edges);
            continue;
        }
        spans_checked++;
        e1 = copy_edges(&edges);
        e2 = copy_edges(&edges);
        qsort(e1.edges, e1.length, sizeof(e1.edges[0]), cmp_edges);
        sort_edges(&e2);
        if (mode == FillModeWinding)
        {
            edge_list_to_spans_winding(&e1, &s1);
            edge_list_to_spans_winding(&e2, &s2);
        }
        else
        {
            edge_list_to_spans_alternate(&e1, &s1);
            edge_list_to_spans_alternate(&e2, &s2);
        }
        if (!spans_equal(&s1, &s2))
        {
            printf("case %d (kind %d, mode %d): spans differ (%zu, %zu)\n", c, kind, mode, s1.length, s2.length);
            bad++;
        }
        /* sorted by y, then x */
        for (i = 1; i < e2.length; i++)
            if (cmp_edges(&e2.edges[i - 1], &e2.edges[i]) > 0)
            {
                printf("case %d: edges out of order at %u\n", c, i);
                bad++;
                break;
            }
        free(s1.spans);
        free(s2.spans);
        free(e1.edges);
        free(e2.edges);
        free(edges.edges);
        if (bad > 20) break;
    }
    printf("regions: %d cases (%lu also as spans), %lu edges, rectangles for ExtCreateRegion %lu -> %lu (%.1f%%), "
           "%d differences\n", cases, spans_checked, edges_total, rects_old, rects_new, 100.0 * rects_new / rects_old, bad);
    printf("  rectangles by shape: random polygon %.1f%%, rounded rectangle %.1f%%, waveform %.1f%%, several figures "
           "%.1f%%; cases with open figures whose rectangles are out of order already: %lu\n",
           100.0 * kind_new[0] / kind_old[0], 100.0 * kind_new[1] / kind_old[1], 100.0 * kind_new[2] / kind_old[2],
           100.0 * kind_new[3] / kind_old[3], unordered);
    return bad;
}

/* ---------- rectangles: flat_path_to_rect against the edge list of the same path ---------- */
static float rect_coord(int span)
{
    static const float fracs[] = { 0.0f, 0.03f, 0.029999f, 0.030001f, 0.5f, 0.97f, 0.96999f, 0.970001f, 0.99999f,
                                   0.25f, -0.03f, 0.75f };
    switch (rnd() % 8)
    {
    case 0: return rndf(-span, span);
    case 1: return (float)rndi(-span, span);
    case 2: return (rnd() % 2 ? 1 : -1) * rndf(1e3f, 1.2e9f);       /* out of the bounds, sometimes out of +-2^30 */
    case 3: return (rnd() % 2 ? 1 : -1) * (float)(1 << 30);          /* the limit itself */
    case 4: return (rnd() % 2 ? 1 : -1) * 1.0737419e9f;               /* just past it */
    default: return (float)rndi(-span, span) + fracs[rnd() % (sizeof(fracs) / sizeof(fracs[0]))];
    }
}

static int check_rects(int cases)
{
    static BYTE mask_old[W * H], mask_new[W * H];
    int c, bad = 0;
    unsigned long taken = 0, empty = 0, refused = 0, nonrect = 0;

    for (c = 0; c < cases; c++)
    {
        float x0 = rect_coord(W + 60), x1 = rect_coord(W + 60), y0 = rect_coord(H + 60), y1 = rect_coord(H + 60);
        GpPointF corner[4] = { { x0, y0 }, { x1, y0 }, { x1, y1 }, { x0, y1 } }, pts[4];
        BYTE types[4] = { PathPointTypeStart, PathPointTypeLine, PathPointTypeLine, PathPointTypeLine };
        GpPath path = { (c / 16) % 2 ? FillModeWinding : FillModeAlternate, { 4, pts, types } };
        int start = c % 4, dir = (c / 4) % 2 ? 1 : 3, i, open = (c / 8) % 2;
        RECT bounds, rc;
        struct figure fig;
        struct edge_list edges = { 0 }, e1;
        RGNDATA *d_old = NULL;
        struct span_list s1 = { 0 }, s2 = { 0 };

        if (rnd() % 4 == 0) { x1 = x0; corner[1].X = corner[2].X = x0; }                 /* no width */
        if (rnd() % 8 == 0) { y1 = y0; corner[2].Y = corner[3].Y = y0; }                 /* no height */
        if (rnd() % 16 == 0) corner[rnd() % 4].X += rnd() % 2 ? 0.5f : 1e-3f;            /* not a rectangle */
        if (rnd() % 32 == 0) corner[rnd() % 4].Y = NAN;
        if (rnd() % 32 == 0) corner[rnd() % 4].X = (rnd() % 2 ? 1 : -1) * INFINITY;
        for (i = 0; i < 4; i++)
            pts[i] = corner[(start + dir * i) % 4];
        if (!open) types[3] |= PathPointTypeCloseSubpath;
        if (rnd() % 8 == 0) types[1 + rnd() % 3] |= rnd() % 2 ? PathPointTypeDashMode : PathPointTypePathMarker;
        if (rnd() % 16 == 0) types[1 + rnd() % 2] |= PathPointTypeCloseSubpath;              /* closes early */
        if (rnd() % 16 == 0) types[rnd() % 4] = PathPointTypeBezier;
        bounds.left = rndi(0, W / 3);
        bounds.top = rndi(0, H / 3);
        bounds.right = rndi(bounds.left, W);
        bounds.bottom = rndi(bounds.top, H);

        if (!flat_path_to_rect(&path, &bounds, &rc))
        {
            refused++;
            continue;
        }
        taken++;
        /* only straight lines of one closed figure get here: its edges are those of figures_to_edges */
        for (i = 0; i < 4; i++)
            if ((types[i] & PathPointTypePathTypeMask) != (i ? PathPointTypeLine : PathPointTypeStart)
                || (i && i < 3 && (types[i] & PathPointTypeCloseSubpath)))
            {
                printf("rect case %d: path types %x %x %x %x taken\n", c, types[0], types[1], types[2], types[3]);
                bad++;
            }
        if (!(pts[0].Y == pts[1].Y && pts[1].X == pts[2].X && pts[2].Y == pts[3].Y && pts[3].X == pts[0].X) &&
            !(pts[0].X == pts[1].X && pts[1].Y == pts[2].Y && pts[2].X == pts[3].X && pts[3].Y == pts[0].Y))
            nonrect++;
        memcpy(fig.pts, pts, sizeof(pts));
        fig.count = 4;
        fig.closed = TRUE;
        figures_to_edges(&fig, 1, &bounds, &edges);

        /* HRGN: the original edge_list_to_rgndata (qsort, a rectangle per scan) */
        e1 = copy_edges(&edges);
        old_edge_list_to_rgndata(&e1, path.fill, &d_old);
        /* the same pixels: a scan of [left, right) on each scanline from top to bottom, nothing when empty */
        {
            const RECT *r = (const RECT *)d_old->Buffer;
            DWORD rows = (rc.left < rc.right && rc.top < rc.bottom) ? rc.bottom - rc.top : 0, k;
            int same = d_old->rdh.nCount == rows;
            for (k = 0; same && k < rows; k++)
                same = r[k].left == rc.left && r[k].right == rc.right && r[k].top == rc.top + (LONG)k
                       && r[k].bottom == rc.top + (LONG)k + 1;
            memset(mask_old, 0, 1);
            mask_new[0] = !same;
        }
        if (rc.left >= rc.right || rc.top >= rc.bottom)
        {
            empty++;
            if (rc.left || rc.top || rc.right || rc.bottom)
            {
                printf("rect case %d: empty rectangle not all zero\n", c);
                bad++;
            }
        }
        if (mask_new[0])
        {
            printf("rect case %d: (%.9g,%.9g)-(%.9g,%.9g) bounds %d,%d,%d,%d: region differs, got %d,%d,%d,%d\n", c,
                   x0, y0, x1, y1, (int)bounds.left, (int)bounds.top, (int)bounds.right, (int)bounds.bottom,
                   (int)rc.left, (int)rc.top, (int)rc.right, (int)rc.bottom);
            bad++;
        }
        free(d_old);
        free(e1.edges);

        /* spans: the original sort (qsort) and span builders against rect_to_spans */
        e1 = copy_edges(&edges);
        qsort(e1.edges, e1.length, sizeof(e1.edges[0]), cmp_edges);
        if (path.fill == FillModeWinding)
            edge_list_to_spans_winding(&e1, &s1);
        else
            edge_list_to_spans_alternate(&e1, &s1);
        if (rc.right > rc.left)
            rect_to_spans(&rc, &s2);
        if (!spans_equal(&s1, &s2))
        {
            printf("rect case %d: spans differ (%zu, %zu)\n", c, s1.length, s2.length);
            bad++;
        }
        free(s1.spans);
        free(s2.spans);
        free(e1.edges);
        free(edges.edges);
        if (bad > 20) break;
    }
    printf("rectangles: %d cases, %lu taken (%lu empty), %lu left to the edge list, %lu taken that are no rectangle, "
           "%d differences\n", cases, taken, empty, refused, nonrect, bad);
    return bad + (nonrect != 0);
}

/* ---------- pixel checks ---------- */
static int check_pixels(int rounds)
{
    static const PixelFormat formats[] = { PixelFormat32bppARGB, PixelFormat32bppPARGB, PixelFormat32bppRGB,
                                           PixelFormat24bppRGB };
    static const PixelFormat src_formats[] = { PixelFormat32bppARGB, PixelFormat32bppPARGB };
    enum { BW = 37, BH = 23 };
    BYTE *a = malloc(BW * 4 * BH), *b = malloc(BW * 4 * BH), *src = malloc(64 * 4 * 64);
    int r, bad = 0;
    unsigned long slow_calls = 0, fast_calls = 0;

    for (r = 0; r < rounds; r++)
    {
        PixelFormat format = formats[r % 4], fmt = src_formats[(r / 4) % 2];
        CompositingMode mode = (r / 8) % 2 ? CompositingModeSourceCopy : CompositingModeSourceOver;
        GpBitmap ba = { { 0 }, BW, BH, format, a, BW * 4 }, bb = { { 0 }, BW, BH, format, b, BW * 4 };
        GpGraphics ga = { &ba.image, mode }, gb = { &bb.image, mode };
        int w = rndi(1, 64), h = rndi(1, 64), x = rndi(-70, BW + 5), y = rndi(-70, BH + 5), i, stride = 64 * 4;
        int sy = rndi(-5, BH + 5), sx0 = rndi(-10, BW + 5), sx1 = sx0 + rndi(0, 60);

        if (format == PixelFormat24bppRGB) ba.stride = bb.stride = BW * 3;
        for (i = 0; i < BW * 4 * BH; i++) a[i] = rnd();
        /* opaque destinations, as an interface's panels are */
        if ((r / 48) % 2 && format != PixelFormat24bppRGB)
            for (i = 0; i < BW * BH; i++) a[4 * i + 3] = 255;
        memcpy(b, a, BW * 4 * BH);
        for (i = 0; i < 64 * 64; i++)
        {
            /* fully transparent, opaque and partly transparent sources, premultiplied ones valid for PARGB; every
             * third group of rounds mostly transparent, in runs */
            uint32_t c = rnd(), al = ((r / 16) % 3 == 1 && (i / 5 + r) % 7) ? 0 :
                                     (rnd() % 3 == 0) ? 0 : (rnd() % 3 == 0) ? 255 : (c >> 24);
            if (fmt == PixelFormat32bppPARGB)
            {
                uint32_t rr = ((c >> 16) & 0xff) * al / 255, gg = ((c >> 8) & 0xff) * al / 255, bb2 = (c & 0xff) * al / 255;
                c = rr << 16 | gg << 8 | bb2;
            }
            ((uint32_t *)src)[i] = (c & 0xffffff) | al << 24;
        }

        pixel_calls = 0;
        old_alpha_blend_bmp_pixels(&ga, x, y, src, w, h, stride, fmt);
        old_bitmap_scanline_span_fill(&ba, (const DWORD *)src, sx0 - 3, sx0, sx1, sy, mode);
        slow_calls += pixel_calls;
        pixel_calls = 0;
        new_alpha_blend_bmp_pixels(&gb, x, y, src, w, h, stride, fmt);
        new_bitmap_scanline_span_fill(&bb, (const DWORD *)src, sx0 - 3, sx0, sx1, sy, mode);
        fast_calls += pixel_calls;

        /* spans of one colour, as a solid brush fills them: bitmap_span_fill_color, which blends again only where the
         * pixel under it changes, against the original with a row of that colour */
        if (format != PixelFormat24bppRGB)
        {
            DWORD row[64], last_dst = 0, last_result = 0;
            BOOL have_last = FALSE;
            ARGB color = ((uint32_t *)src)[rndi(0, 64 * 64 - 1)];
            int k, spans = rndi(1, 6);

            for (i = 0; i < 64; i++) row[i] = color;
            for (k = 0; k < spans; k++)
            {
                int y2 = rndi(-3, BH + 2), x0 = rndi(-10, BW + 5), x1 = x0 + rndi(0, 60);

                old_bitmap_scanline_span_fill(&ba, row, x0, x0, x1, y2, mode);
                bitmap_span_fill_color(&bb, color, x0, x1, y2, mode, &last_dst, &last_result, &have_last);
            }
        }
        if (memcmp(a, b, BW * 4 * BH))
        {
            printf("round %d: format %#x, source %#x, mode %d, rect %d,%d %dx%d: pixels differ\n", r, format, fmt,
                   mode, x, y, w, h);
            if (++bad > 20) break;
        }
    }

    /* every source value against every destination alpha and channel value */
    {
        PixelFormat format;
        int k;
        for (k = 0; k < 3; k++)
        {
            format = formats[k];
            for (uint32_t al = 0; al < 256; al++)
                for (uint32_t ch = 0; ch < 256; ch++)
                {
                    DWORD px = al << 24 | ch << 16 | (255 - ch) << 8 | (ch * 7 & 0xff), v = 0;
                    ARGB c1, c2;
                    GpBitmap bm = { { 0 }, 1, 1, format, (BYTE *)&v, 4 };
                    v = px;
                    GdipBitmapGetPixel(&bm, 0, 0, &c1);
                    c2 = get_32bpp_pixel(format, px);
                    if (c1 != c2) { printf("get %#x %08x: %08x %08x\n", format, px, c1, c2); bad++; }
                    GdipBitmapSetPixel(&bm, 0, 0, px);
                    if (v != make_32bpp_pixel(format, px)) { printf("set %#x %08x\n", format, px); bad++; }
                    if (bad > 20) goto done;
                }
        }
    }
done:
    printf("pixels: %d rounds, GdipBitmapGet/SetPixel calls %lu -> %lu, %d differences\n", rounds, slow_calls,
           fast_calls, bad);
    free(a); free(b); free(src);
    return bad;
}

/* ---------- speed ---------- */
static double now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void timing(void)
{
    static struct figure figs[8];
    RECT bounds = { 0, 0, W, H };
    int kind;
    const char *names[] = { "random polygon", "rounded rectangle", "waveform", "several figures" };

    for (kind = 0; kind < 4; kind++)
    {
        double t_qsort = 0, t_new = 0, t0;
        unsigned long n = 0;
        int c;
        for (c = 0; c < 400; c++)
        {
            int nfig = make_shape(figs, kind);
            struct edge_list edges = { 0 }, e1, e2;
            figures_to_edges(figs, nfig, &bounds, &edges);
            n += edges.length;
            e1 = copy_edges(&edges);
            e2 = copy_edges(&edges);
            t0 = now();
            qsort(e1.edges, e1.length, sizeof(e1.edges[0]), cmp_edges);
            t_qsort += now() - t0;
            t0 = now();
            sort_edges(&e2);
            t_new += now() - t0;
            free(e1.edges); free(e2.edges); free(edges.edges);
        }
        printf("sort %-18s %6lu edges per shape: glibc qsort %7.1f us, sort_edges %6.1f us\n", names[kind], n / 400,
               t_qsort / 400 * 1e6, t_new / 400 * 1e6);
    }
}

int main(int argc, char **argv)
{
    int bad = 0;
    bad += check_regions(argc > 1 ? atoi(argv[1]) : 20000);
    bad += check_pixels(argc > 2 ? atoi(argv[2]) : 200000);
    bad += check_rects(argc > 4 ? atoi(argv[4]) : 2000000);
    if (argc > 3 && atoi(argv[3])) timing();
    printf(bad ? "FAILED\n" : "all equal\n");
    return bad != 0;
}
