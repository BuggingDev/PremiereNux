// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PremiereNux contributors
/* PremiereNux CCX bridge. Forward package installation requests to the local installer. */
typedef unsigned short W;
typedef void *H;
typedef unsigned int D;
#define API __declspec(dllimport)
API W *GetCommandLineW(void);
API W **CommandLineToArgvW(const W *, int *);
API H CreateFileW(const W *, D, D, void *, D, D, H);
API int WriteFile(H, const void *, D, D *, void *);
API int ReadFile(H, void *, D, D *, void *);
API int CloseHandle(H);
API D GetCurrentProcessId(void);
API D MoveFileW(const W *, const W *);
API D DeleteFileW(const W *);
API void ExitProcess(unsigned);
API void Sleep(unsigned);
API H GetStdHandle(D);
static W data[16384], path[240], request[240], response[240];
static char out[4096];
static void setpath(W *name, const W *suffix)
{
    const W *dir = L"C:\\pn-composer-setup\\";
    while (*dir)
        *name++ = *dir++;
    unsigned id = GetCurrentProcessId();
    for (int n = 28; n >= 0; n -= 4)
        *name++ = L"0123456789abcdef"[(id >> n) & 15];
    while ((*name++ = *suffix++))
    {
    }
}
void entry(void)
{
    int n = 0;
    W **args = CommandLineToArgvW(GetCommandLineW(), &n);
    if (!args || n != 3)
        ExitProcess(2);
    unsigned len = 0, count = 0;
    for (int i = 1; i < n; ++i)
    {
        const W *p = args[i];
        while (*p)
        {
            if (len >= 16380 || *p < 32)
                ExitProcess(2);
            data[len++] = *p++;
        }
        data[len++] = 10;
    }
    setpath(path, L".writing");
    setpath(request, L".request");
    setpath(response, L".reply");
    H h = CreateFileW(path, 0x40000000, 0, 0, 1, 0x80, 0);
    if (h == (H)-1)
        ExitProcess(3);
    if (!WriteFile(h, data, len * 2, &count, 0) || count != len * 2)
        ExitProcess(4);
    CloseHandle(h);
    if (!MoveFileW(path, request))
        ExitProcess(5);
    for (int i = 0; i < 1200; ++i)
    {
        h = CreateFileW(response, 0x80000000, 1, 0, 3, 0x80, 0);
        if (h != (H)-1)
        {
            int ok = ReadFile(h, out, sizeof(out), &count, 0) && count > 0 && out[0] == '0';
            CloseHandle(h);
            DeleteFileW(response);
            DeleteFileW(request);
            if (count > 1)
                WriteFile(GetStdHandle(ok ? -11 : -12), out + 1, count - 1, &count, 0);
            ExitProcess(ok ? 0 : 1);
        }
        Sleep(50);
    }
    DeleteFileW(request);
    ExitProcess(6);
}
