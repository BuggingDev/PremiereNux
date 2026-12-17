/* SPDX-License-Identifier: LGPL-2.1-or-later
 * uricheck.c: the file lists of winewayland-dnd.patch, on test input. tests/wine_speed.sh copies import_uri_list,
 * export_hdrop and their helpers out of the patched dlls/winewayland.drv/wayland_data_device.c into extracted.h
 * (check/extract.py) and builds this program with them. Wine's file name functions are stand-ins here: /path is
 * Z:\path, and only Z: paths have a Linux name. Prints one line per check and returns 1 if one fails. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef int BOOL;
typedef unsigned int UINT;
typedef uint32_t DWORD;
typedef uint16_t WCHAR;
typedef struct { int32_t x, y; } POINT;
#define TRUE 1
#define FALSE 0
#define FILE_OPEN 1
#define max(a, b) ((a) > (b) ? (a) : (b))
#define TRACE_(channel) if (0) printf
#define wcslen test_wcslen

/* include/ntuser.h */
struct drop_files
{
    DWORD pFiles;
    POINT pt;
    BOOL  fNC;
    BOOL  fWide;
};

static size_t test_wcslen(const WCHAR *s)
{
    size_t n = 0;
    while (s[n]) n++;
    return n;
}

static const char *debugstr_an(const char *s, size_t n) { (void)s; (void)n; return ""; }
static const char *debugstr_w(const WCHAR *s) { (void)s; return ""; }

/* UTF-8 to UTF-16 and back, enough for the names here */
static WCHAR *utf8_to_w(const char *s, const char *prefix)
{
    WCHAR *out = malloc((strlen(prefix) + strlen(s) + 1) * sizeof(WCHAR)), *o = out;
    const unsigned char *p = (const unsigned char *)s;
    while (*prefix) *o++ = (unsigned char)*prefix++;
    while (*p)
    {
        unsigned int c = *p++;
        if (c >= 0xe0) { c = (c & 0x0f) << 12; c |= (*p++ & 0x3f) << 6; c |= *p++ & 0x3f; }
        else if (c >= 0xc0) { c = (c & 0x1f) << 6; c |= *p++ & 0x3f; }
        *o++ = c == '/' ? '\\' : c;
    }
    *o = 0;
    return out;
}

static char *w_to_utf8(const WCHAR *s)
{
    char *out = malloc(test_wcslen(s) * 3 + 1), *o = out;
    for (; *s; s++)
    {
        unsigned int c = *s == '\\' ? '/' : *s;
        if (c < 0x80) *o++ = c;
        else if (c < 0x800) { *o++ = 0xc0 | c >> 6; *o++ = 0x80 | (c & 0x3f); }
        else { *o++ = 0xe0 | c >> 12; *o++ = 0x80 | ((c >> 6) & 0x3f); *o++ = 0x80 | (c & 0x3f); }
    }
    *o = 0;
    return out;
}

static UINT ntdll_get_dos_file_name(const char *unix_name, WCHAR **dos, UINT disposition)
{
    (void)disposition;
    if (unix_name[0] != '/') return 1;
    *dos = utf8_to_w(unix_name, "Z:");
    return 0;
}

static UINT ntdll_get_unix_file_name(const WCHAR *dos, char **unix_name, UINT disposition)
{
    (void)disposition;
    if (dos[0] != 'Z' || dos[1] != ':' || dos[2] != '\\') return 1;
    *unix_name = w_to_utf8(dos + 2);
    return 0;
}

#include "extracted.h"

static int failed;

static void report(int ok, const char *what)
{
    printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    failed |= !ok;
}

/* the names in a DROPFILES as UTF-8, one per line, or "none" */
static char *drop_names(const void *drop, size_t size)
{
    const struct drop_files *df = drop;
    const WCHAR *name;
    char *out, *u;
    size_t used = 0;

    if (!drop) return strdup("none");
    if (size < sizeof(*df) + 2 || df->pFiles != sizeof(*df) || !df->fWide) return strdup("bad header");
    out = calloc(1, size * 2 + 16);
    for (name = (const WCHAR *)((const char *)drop + df->pFiles); *name; name += test_wcslen(name) + 1)
    {
        if ((const char *)(name + test_wcslen(name) + 2) > (const char *)drop + size) { free(out); return strdup("overrun"); }
        u = w_to_utf8(name);
        used += sprintf(out + used, "%s\n", u);
        free(u);
    }
    if ((const char *)(name + 1) != (const char *)drop + size) { free(out); return strdup("bad size"); }
    return out;
}

static void check_import(const char *what, const char *list, const char *want)
{
    size_t size = 0;
    void *data = strdup(list), *drop = import_uri_list(data, strlen(list), &size);
    char *got = drop_names(drop, size);
    int ok = !strcmp(got, want);
    report(ok, what);
    if (!ok) printf("     got:  %s\n     want: %s\n", got, want);
    free(got);
    free(drop);
    free(data);
}

/* a DROPFILES of Windows names, given as one string with '|' between them */
static void *make_drop(const char *names, size_t *size)
{
    WCHAR *w = utf8_to_w(names, "");
    size_t n = test_wcslen(w), i;
    struct drop_files *df;

    *size = sizeof(*df) + (n + 2) * sizeof(WCHAR);
    df = calloc(1, *size);
    df->pFiles = sizeof(*df);
    df->fWide = TRUE;
    for (i = 0; i < n; i++) ((WCHAR *)(df + 1))[i] = w[i] == '|' ? 0 : w[i];
    free(w);
    return df;
}

static void check_export(const char *what, const char *names, const char *want)
{
    size_t size, ret_size = 0;
    void *drop = make_drop(names, &size);
    char *got = export_hdrop(drop, size, &ret_size);
    int ok = want ? got && ret_size == strlen(want) && !memcmp(got, want, ret_size) : !got;
    report(ok, what);
    if (!ok) printf("     got:  %.*s\n     want: %s\n", got ? (int)ret_size : 4, got ? got : "none", want ? want : "none");
    free(got);
    free(drop);
}

int main(void)
{
    char host[256], list[1024];
    size_t size, ret_size;
    void *drop, *uris, *back;
    char *a, *b;

    check_import("CR LF lines, escapes and Turkish letters",
                 "file:///home/u/klip%201.mp4\r\nfile:///home/u/ma%C3%A7%20%C4%9F%C3%BC%C5%9Fi%C3%B6%C3%A7%20%C4%B0.mov\r\n"
                 "file:///home/u/a%23b%25c&d.png\r\n",
                 "Z:/home/u/klip 1.mp4\nZ:/home/u/maç ğüşiöç İ.mov\nZ:/home/u/a#b%c&d.png\n");
    check_import("LF lines (Chromium, Electron)", "file:///a/b.mp4\nfile:///a/c.mp4\n", "Z:/a/b.mp4\nZ:/a/c.mp4\n");
    check_import("no line end after the last URI", "file:///a/b.mp4\r\nfile:///a/c.mp4", "Z:/a/b.mp4\nZ:/a/c.mp4\n");
    check_import("comments and empty lines", "# from a file manager\r\n\r\nfile:///a/b.mp4\r\n\r\n", "Z:/a/b.mp4\n");
    check_import("file:/path, file://localhost/path, upper case scheme",
                 "file:/a/1.mp4\nfile://localhost/a/2.mp4\nFILE:///a/3.mp4\nfile://LOCALHOST/a/4.mp4\n",
                 "Z:/a/1.mp4\nZ:/a/2.mp4\nZ:/a/3.mp4\nZ:/a/4.mp4\n");
    if (!gethostname(host, sizeof(host)) && host[0])
    {
        snprintf(list, sizeof(list), "file://%s/a/here.mp4\r\nfile://not-%s/a/there.mp4\r\n", host, host);
        check_import("this machine's name is taken, another one is not", list, "Z:/a/here.mp4\n");
    }
    check_import("other schemes are left out", "http://example.com/a.mp4\r\nsmb://nas/a.mp4\r\nfile:///a/b.mp4\r\n",
                 "Z:/a/b.mp4\n");
    check_import("bad escapes and NUL are left out", "file:///a/x%2\nfile:///a/x%zz.mp4\nfile:///a/x%00y\nfile:///a/ok%2e\n",
                 "Z:/a/ok.\n");
    check_import("'?' and '#' belong to the name", "file:///a/what?.mp4\r\nfile:///a/b#1.mp4\r\n",
                 "Z:/a/what?.mp4\nZ:/a/b#1.mp4\n");
    check_import("broken URIs are left out", "file:\r\nfile://\r\nfile://host\r\nfile:a/b\r\n", "none");
    check_import("a list of nothing", "", "none");
    check_import("only comments", "# a\r\n# b\r\n", "none");
    /* a list that outgrows the first buffer */
    {
        char *big = malloc(200 * 64 + 1), *want = malloc(200 * 64 + 1);
        size_t bl = 0, wl = 0;
        int i;
        for (i = 0; i < 200; i++)
        {
            bl += sprintf(big + bl, "file:///media/a-long-folder-name/clip%03d.mp4\r\n", i);
            wl += sprintf(want + wl, "Z:/media/a-long-folder-name/clip%03d.mp4\n", i);
        }
        check_import("200 files", big, want);
        free(big);
        free(want);
    }

    check_export("CF_HDROP to text/uri-list", "Z:\\home\\u\\klip 1.mp4|Z:\\x\\maç #%&.mov",
                 "file:///home/u/klip%201.mp4\r\nfile:///x/ma%C3%A7%20%23%25%26.mov\r\n");
    check_export("names without a Linux name are left out", "C:\\a.mp4|Z:\\b.mp4", "file:///b.mp4\r\n");
    check_export("no Linux name at all", "C:\\a.mp4", NULL);
    /* round trip */
    drop = make_drop("Z:\\a b\\ç İ#%.mov|Z:\\c\\d?.mp4", &size);
    uris = export_hdrop(drop, size, &ret_size);
    back = uris ? import_uri_list(uris, ret_size, &ret_size) : NULL;
    a = drop_names(drop, size);
    b = drop_names(back, ret_size);
    report(!strcmp(a, b), "CF_HDROP to text/uri-list and back");
    free(a); free(b); free(back); free(uris);
    /* malformed DROPFILES */
    ((struct drop_files *)drop)->fWide = FALSE;
    report(!export_hdrop(drop, size, &ret_size), "an ANSI DROPFILES is left out");
    ((struct drop_files *)drop)->fWide = TRUE;
    ((struct drop_files *)drop)->pFiles = size;
    report(!export_hdrop(drop, size, &ret_size), "a DROPFILES whose names lie outside is left out");
    ((struct drop_files *)drop)->pFiles = sizeof(struct drop_files);
    a = export_hdrop(drop, size - 4, &ret_size);
    report(a && ret_size == strlen("file:///a%20b/%C3%A7%20%C4%B0%23%25.mov\r\n"),
           "a DROPFILES without its last NUL ends at its size");
    free(a);
    free(drop);
    return failed;
}
