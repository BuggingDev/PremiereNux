/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * One installed font cannot be read while gdiplus makes its list of them: the others must stay, and a search for a
 * family must not go through a list that is gone (gdiplus-fontlist.patch). Built by ../build.sh with FONTLIST_EXE=FILE.
 */
#include <windows.h>
#include <gdiplus.h>
#include <stdio.h>

static int calls, fail_at;

static UINT WINAPI failing_metrics(HDC hdc, UINT size, OUTLINETEXTMETRICW *otm)
{
    return ++calls == fail_at ? 0 : GetOutlineTextMetricsW(hdc, size, otm);
}

/* Puts failing_metrics in place of the function that gdiplus imports. */
static int hook(void)
{
    char *base = (char *)GetModuleHandleA("gdiplus.dll");
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_IMPORT_DESCRIPTOR *d = (IMAGE_IMPORT_DESCRIPTOR *)(base +
        nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress);
    int found = 0;

    for (; d->Name; d++)
    {
        IMAGE_THUNK_DATA *name = (IMAGE_THUNK_DATA *)(base + d->OriginalFirstThunk);
        IMAGE_THUNK_DATA *at = (IMAGE_THUNK_DATA *)(base + d->FirstThunk);
        for (; name->u1.AddressOfData; name++, at++)
        {
            DWORD old;
            if (IMAGE_SNAP_BY_ORDINAL(name->u1.Ordinal) ||
                strcmp((char *)((IMAGE_IMPORT_BY_NAME *)(base + name->u1.AddressOfData))->Name,
                       "GetOutlineTextMetricsW")) continue;
            if (!VirtualProtect(at, sizeof(*at), PAGE_READWRITE, &old)) return 0;
            at->u1.Function = (ULONG_PTR)failing_metrics;
            VirtualProtect(at, sizeof(*at), old, &old);
            found = 1;
        }
    }
    return found;
}

int main(int argc, char **argv)
{
    struct GdiplusStartupInput input = {1};
    GpFontCollection *fonts = NULL;
    GpFontFamily *family = NULL;
    ULONG_PTR token;
    GpStatus first, second, search;
    INT count = 0;

    fail_at = argc > 1 ? atoi(argv[1]) : 3;
    if (GdiplusStartup(&token, &input, NULL) != Ok || !hook()) return 2;
    /* which DLL ran: the check gives its own as a Windows one, without the mark of Wine's */
    fprintf(stderr, "gdiplus.dll %s\n",
        memcmp((char *)GetModuleHandleA("gdiplus.dll") + 0x40, "Wine builtin DLL", 16) ? "native" : "builtin");
    first = GdipNewInstalledFontCollection(&fonts);
    second = GdipNewInstalledFontCollection(&fonts);
    if (second == Ok) GdipGetFontCollectionFamilyCount(fonts, &count);
    printf("first %d, second %d, %d families\n", first, second, count);
    fflush(stdout);
    search = GdipCreateFontFamilyFromName(L"Tahoma", NULL, &family);
    printf("search %d\n", search);
    return first == Ok && second == Ok && count > 1 && search == Ok ? 0 : 1;
}
