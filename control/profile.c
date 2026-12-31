// SPDX-License-Identifier: GPL-3.0-or-later
// Compile the native subset separately from browser CSS. Mount only for this launch.
#define _GNU_SOURCE
#include <err.h>
#include <glib.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static GHashTable *vars;
static GPtrArray *args;
static gboolean ae;
static const char *app, *drive;

static void arg(const char *s) { g_ptr_array_add(args, g_strdup(s)); }

// Six hex digits for each Win32 COLOR_* index. A dash leaves the original color alone.
static char palette[31 * 6 + 1];
static void style(const char *selector, const char *property, const char *value) {
    static const struct {
        const char *name;
        int bg, fg;
    } roles[] = {{"menu", 4, 7},      {"menubar", 30, 7},   {"menu:hover", 29, 14}, {"menu:disabled", -1, 17},
                 {"window", 5, 8},    {"dialog", 15, 18},   {"button", 15, 18},     {"selection", 13, 14},
                 {"tooltip", 24, 23}, {"scrollbar", 0, -1}, {"link", -1, 26}};
    int index = -1;
    for (guint i = 0; i < G_N_ELEMENTS(roles); i++) {
        if (strcmp(selector, roles[i].name))
            continue;
        if (!strcmp(property, "background") || !strcmp(property, "background-color"))
            index = roles[i].bg;
        if (!strcmp(property, "color"))
            index = roles[i].fg;
    }
    if (index < 0)
        errx(1, "Unsupported native rule: %s { %s }", selector, property);
    if (!g_regex_match_simple("^#([A-Fa-f0-9]{3}|[A-Fa-f0-9]{6})$", value, 0, 0))
        errx(1, "Expected #rgb or #rrggbb: %s", value);
    int scale = strlen(value) == 4 ? 2 : 1;
    for (int j = 0; j < 6; j++)
        palette[index * 6 + j] = g_ascii_tolower(value[1 + j / scale]);
    // Some Wine menus highlight entries with COLOR_HIGHLIGHT instead of COLOR_MENUHILIGHT.
    if (index == 29)
        memcpy(palette + 13 * 6, palette + 29 * 6, 6);
}

static void hide(const char *sel) {
    g_autoptr(GRegex) pattern =
        g_regex_new("^(cep|builtin|mediacore)\\[id=\"([a-zA-Z0-9_][a-zA-Z0-9_ .-]*)\"\\]$", 0, 0, NULL);
    g_autoptr(GMatchInfo) match = NULL;
    if (!g_regex_match(pattern, sel, 0, &match))
        errx(1, "Unsupported module: %s", sel);
    g_autofree char *type = g_match_info_fetch(match, 1), *id = g_match_info_fetch(match, 2);
    g_autofree char *path = NULL;
    if (!strcmp(type, "builtin"))
        path = g_build_filename(app, "CEP/extensions", id, NULL);
    else
        path = g_build_filename(drive,
                                !strcmp(type, "cep") ? "Program Files (x86)/Common Files/Adobe/CEP/extensions"
                                                     : "Program Files/Adobe/Common/Plug-ins/7.0/MediaCore",
                                id, NULL);
    if (g_file_test(path, G_FILE_TEST_IS_SYMLINK) || !g_file_test(path, G_FILE_TEST_IS_DIR))
        errx(1, "Expected an installed, non-symlink directory: %s", path);
    arg("--tmpfs");
    arg(path);
    fprintf(stderr, "Nux Control: hide %s\n", path);
}

// Each entry maps a solid GDI+ or Direct2D source RGB to a replacement RGBA.
// Keep these separate from Wine system colors and from CEP's browser stylesheet.
static char paints[128 * 14 + 1];
static unsigned paint_count;

static void paint(const char *selector, const char *property, const char *value) {
    if (strcmp(property, "color") && strcmp(property, "background-color"))
        errx(1, "Expected color for %s", selector);
    if (!g_regex_match_simple("^paint\\[color=\"#[0-9a-fA-F]{6}\"\\]$", selector, 0, 0))
        errx(1, "Expected paint[color=\"#rrggbb\"]");
    if (!strcmp(value, "transparent"))
        value = "#00000000";
    if (!g_regex_match_simple("^#([A-Fa-f0-9]{3}|[A-Fa-f0-9]{6}|[A-Fa-f0-9]{8})$", value, 0, 0))
        errx(1, "Expected #rgb, #rrggbb or #rrggbbaa: %s", value);
    const char *source = strchr(selector, '#') + 1;
    unsigned i = 0;
    while (i < paint_count && g_ascii_strncasecmp(paints + 14 * i, source, 6))
        i++;
    if (i == 128)
        errx(1, "At most 128 distinct paint colors");
    if (i == paint_count)
        paint_count++;
    char *entry = paints + i * 14;
    int scale = strlen(value) == 4 ? 2 : 1;
    for (int j = 0; j < 6; j++) {
        entry[j] = g_ascii_tolower(source[j]);
        entry[j + 6] = g_ascii_tolower(value[1 + j / scale]);
    }
    entry[12] = strlen(value) == 9 ? g_ascii_tolower(value[7]) : 'f';
    entry[13] = strlen(value) == 9 ? g_ascii_tolower(value[8]) : 'f';
}

// Keep the installed runner and editor files unchanged. The copy in the mount
// namespace is visible only to the launcher and its children.
static void mount_paints(void) {
    g_autofree char *exe = g_file_read_link("/proc/self/exe", NULL);
    if (!exe)
        errx(1, "Cannot locate Nux Control");
    g_autofree char *dir = g_path_get_dirname(exe);
    g_autofree char *source = g_build_filename(dir, ae ? "ae-paint.dll" : "paint/gdiplus.dll", NULL);
    g_autofree char *target = ae ? g_build_filename(app, "d2d1.dll", NULL)
                                 : g_build_filename(drive, "windows/system32/gdiplus.dll", NULL);
    g_autofree char *base =
        ae ? g_build_filename(app, "nuxfx_d2d1.dll", NULL) : g_build_filename(dir, "paint/nux_gdip.dll", NULL);
    if (!g_file_test(source, G_FILE_TEST_IS_REGULAR) || !g_file_test(base, G_FILE_TEST_IS_REGULAR))
        errx(1, "Missing paint library. Rebuild Nux Control with the current Wine runner and NuxFX checkout");
    if (g_file_test(target, G_FILE_TEST_IS_SYMLINK) || !g_file_test(target, G_FILE_TEST_IS_REGULAR))
        errx(1, "Expected a regular file: %s", target);
    if (!ae) {
        g_autofree char *path = g_build_filename(dir, "paint", NULL);
        if (strchr(path, ';'))
            errx(1, "A semicolon in the install path would split WINEPATH");
        g_strdelimit(path, "/", '\\');
        const char *old = g_getenv("WINEPATH");
        g_autofree char *search = g_strconcat("Z:", path, old ? ";" : "", old ? old : "", NULL);
        g_setenv("WINEPATH", search, TRUE);
        old = g_getenv("WINEDLLOVERRIDES");
        g_autofree char *override = g_strconcat(old ? old : "", old ? ";" : "", "gdiplus=n,b", NULL);
        g_setenv("WINEDLLOVERRIDES", override, TRUE);
    }
    arg("--ro-bind");
    arg(source);
    arg(target);
    g_setenv(ae ? "NUX_AE_PAINTS" : "NUX_PP_PAINTS", paints, TRUE);
}

static void declaration(char *sel, char *property, char *value) {
    if (!strcmp(sel, ":root") && g_str_has_prefix(property, "--")) {
        g_hash_table_replace(vars, g_strdup(property), g_strdup(value));
        return;
    }
    if (g_str_has_prefix(value, "var(") && g_str_has_suffix(value, ")")) {
        g_autofree char *key = g_strndup(value + 4, strlen(value) - 5);
        value = g_hash_table_lookup(vars, g_strstrip(key));
        if (!value)
            errx(1, "Unknown variable %s", key);
    }
    if (!strcmp(property, "display") && !strcmp(value, "none")) {
        if (!strcmp(sel, "nuxlink") && ae)
            g_setenv("NUX_HIDE_LINK", "1", TRUE);
        else if (!strcmp(sel, "nuxlink")) {
            g_autofree char *link = g_build_filename(
                drive, "Program Files (x86)/Common Files/Adobe/CEP/extensions/org.buggingdev.nuxlink", NULL);
            g_autofree char *target = realpath(link, NULL);
            if (!target || !g_str_has_suffix(target, "/nuxlink/panel"))
                errx(1, "Expected a linked NuxLink panel");
            arg("--tmpfs");
            arg(target);
        } else
            hide(sel);
        return;
    }
    if (ae && !strcmp(sel, "preview") && !strcmp(property, "--memory-mb")) {
        if (!g_regex_match_simple("^[1-9][0-9]{3,6}$", value, 0, 0))
            errx(1, "Expected preview budget in MiB");
        g_setenv("AEGNUX_MEMORY_MB", value, TRUE);
        return;
    }
    if (g_str_has_prefix(sel, "paint["))
        paint(sel, property, value);
    else
        style(sel, property, value);
}

static void parse(const char *path) {
    g_autofree char *css = NULL;
    gsize size;
    if (!g_file_get_contents(path, &css, &size, NULL) || size > 65536 || strlen(css) != size ||
        !g_utf8_validate(css, -1, NULL))
        errx(1, "Cannot read UTF-8 CSS up to 64 KiB: %s", path);
    g_autoptr(GRegex) comments = g_regex_new("/\\*.*?\\*/", G_REGEX_DOTALL, 0, NULL);
    g_autofree char *clean = g_regex_replace_literal(comments, css, -1, 0, " ", 0, NULL);
    char *p = clean;
    while (*(p = g_strstrip(p))) {
        char *open = strchr(p, '{'), *close = open ? strchr(open, '}') : NULL;
        if (!close)
            errx(1, "Missing CSS block near %.60s", p);
        *open = *close = 0;
        g_auto(GStrv) selectors = g_strsplit(p, ",", -1);
        g_auto(GStrv) entries = g_strsplit(open + 1, ";", -1);
        for (char **e = entries; *e; e++) {
            if (!*g_strstrip(*e))
                continue;
            char *colon = strchr(*e, ':');
            if (!colon)
                errx(1, "Missing colon: %s", *e);
            *colon = 0;
            for (char **s = selectors; *s; s++)
                declaration(g_strstrip(*s), g_strstrip(*e), g_strstrip(colon + 1));
        }
        p = close + 1;
    }
}

int main(int argc, char **argv) {
    if (argc < 7 || (strcmp(argv[1], "pp") && strcmp(argv[1], "ae")))
        errx(1, "Usage: profile pp|ae CSS PRIVATE_DIR DRIVE_C APP_DIR COMMAND ...");
    ae = !strcmp(argv[1], "ae");
    drive = argv[4];
    app = argv[5];
    struct stat st;
    if (lstat(argv[3], &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 077))
        errx(1, "Expected private Nux Control directory (0700)");
    vars = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    memset(palette, '-', sizeof(palette) - 1);
    args = g_ptr_array_new();
    arg("bwrap");
    arg("--dev-bind");
    arg("/");
    arg("/");
    parse(argv[2]);
    if (paint_count)
        mount_paints();
    if (strspn(palette, "-") != sizeof(palette) - 1)
        g_setenv("NUX_COLORS", palette, TRUE);
    if (args->len > 4) {
        arg("--");
        for (int i = 6; i < argc; i++)
            arg(argv[i]);
        g_ptr_array_add(args, NULL);
        execvp("bwrap", (char **)args->pdata);
    } else
        execvp(argv[6], argv + 6);
    err(1, "Cannot launch profile");
}
