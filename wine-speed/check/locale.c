/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * Four threads read numbers while a fifth changes the locale: no read may use locale data that is gone
 * (ucrtbase-locale.patch). Then strlen and wcslen for each length up to 80, in front of a page that cannot be read
 * (ucrtbase-strlen.patch). The library is C:\crt.dll, a copy of the ucrtbase.dll to check. Built by ../build.sh with
 * LOCALE_EXE=FILE.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

static double (CDECL *p_strtod)(const char *, char **);
static double (CDECL *p_wcstod)(const wchar_t *, wchar_t **);
static int (CDECL *p_mbtowc)(wchar_t *, const char *, size_t);
static char *(CDECL *p_setlocale)(int, const char *);
static size_t (CDECL *p_strlen)(const char *);
static size_t (CDECL *p_wcslen)(const wchar_t *);
static volatile LONG stop, wrong;

static DWORD WINAPI reader(void *arg)
{
    wchar_t c;

    while (!stop)
    {
        if (p_strtod("   12.5", NULL) != 12.5 || p_wcstod(L"   12.5", NULL) != 12.5) InterlockedIncrement(&wrong);
        if (p_mbtowc(&c, "a", 2) != 1 || c != 'a') InterlockedIncrement(&wrong);
    }
    return 0;
}

static LONG CALLBACK crashed(EXCEPTION_POINTERS *e)
{
    if (e->ExceptionRecord->ExceptionCode != EXCEPTION_ACCESS_VIOLATION) return EXCEPTION_CONTINUE_SEARCH;
    printf("access violation while a number was read\n");
    fflush(stdout);
    TerminateProcess(GetCurrentProcess(), 1);
    return EXCEPTION_CONTINUE_SEARCH;
}

static int wrong_lengths(void)
{
    static const WORD fill[] = {1, 0x7f, 0x80, 0x81, 0xff, 0x100, 0x7fff, 0x8000, 0x8001, 0xff00, 0xffff};
    BYTE *page = VirtualAlloc(NULL, 8192, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE), *end = page + 4096;
    int bad = 0, gap, i, k;
    size_t len;
    DWORD old;

    VirtualProtect(end, 4096, PAGE_NOACCESS, &old);
    for (k = 0; k < sizeof(fill) / sizeof(*fill); k++)
        for (len = 0; len <= 80; len++)
            for (gap = 0; gap <= 16; gap++)
            {
                char *s = (char *)end - gap - len - 1;
                wchar_t *w = (wchar_t *)(end - gap - 2 * len - 2);

                memset(page, (BYTE)fill[k] ? (BYTE)fill[k] : 1, 4096);
                s[len] = 0;
                bad += p_strlen(s) != len;
                for (i = gap & 1; i < 4095; i += 2) memcpy(page + i, &fill[k], 2);
                memset(&w[len], 0, 2);
                bad += p_wcslen(w) != len;
            }
    return bad;
}

int main(void)
{
    HMODULE crt = LoadLibraryA("C:\\crt.dll");
    DWORD start = GetTickCount();
    HANDLE threads[4];
    int changes = 0, i;

    if (!crt) return printf("C:\\crt.dll did not load\n"), 2;
    p_strtod = (void *)GetProcAddress(crt, "strtod");
    p_wcstod = (void *)GetProcAddress(crt, "wcstod");
    p_mbtowc = (void *)GetProcAddress(crt, "mbtowc");
    p_setlocale = (void *)GetProcAddress(crt, "setlocale");
    p_strlen = (void *)GetProcAddress(crt, "strlen");
    p_wcslen = (void *)GetProcAddress(crt, "wcslen");
    if ((i = wrong_lengths())) return printf("%d wrong lengths\n", i), 1;
    AddVectoredExceptionHandler(1, crashed);
    for (i = 0; i < 4; i++) threads[i] = CreateThread(NULL, 0, reader, NULL, 0, NULL);
    for (; GetTickCount() - start < 5000; changes += 2)
    {
        p_setlocale(0, "en-US");
        p_setlocale(0, "C");
    }
    stop = 1;
    WaitForMultipleObjects(4, threads, TRUE, INFINITE);
    printf("%d changes of the locale, %ld wrong numbers\n", changes, wrong);
    return wrong != 0;
}
