// SPDX-License-Identifier: GPL-3.0-or-later
// Read-only checks for an already configured prefix. Any unknown state,
// incomplete read or required change goes through launch_prepare.py.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <json-c/json.h>

struct pair { const char *key, *value; };
#include "defaults.h"
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

static int enabled(const char *name)
{
    const char *s = getenv(name);
    return !s || !*s || !strcmp(s, "1");
}

static int option(const char *key, const char *value)
{
    const char *s = getenv(key);
    return s && !strcmp(s, value);
}

static char *load(const char *dir, const char *file)
{
    char path[PATH_MAX];
    if (snprintf(path, sizeof(path), "%s/%s", dir, file) >= (int)sizeof(path)) return NULL;
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    struct stat st;
    char *data = NULL;
    if (fstat(fileno(f), &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 16 * 1024 * 1024)
        goto end;
    size_t length = st.st_size;
    data = malloc(length + 1);
    if (!data) goto end;
    if (fread(data, 1, length, f) != length || fgetc(f) != EOF || ferror(f) || memchr(data, 0, length)) {
        free(data);
        data = NULL;
    } else data[length] = 0;
end:
    fclose(f);
    return data;
}

// Match the two Wine audio patches without starting a grep process per
// library. Keep enough bytes to catch a marker split across two reads.
static int has_marker(const char *bin, const char *library, const char *marker)
{
    char path[PATH_MAX], buf[32768];
    size_t length = strlen(marker), keep = 0, n;
    if (!bin || !length || length > sizeof(buf) ||
        snprintf(path, sizeof(path), "%s/../lib/wine/%s", bin, library) >= (int)sizeof(path)) return 0;
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    int found = 0;
    while ((n = fread(buf + keep, 1, sizeof(buf) - keep, f))) {
        n += keep;
        if (memmem(buf, n, marker, length)) { found = 1; break; }
        keep = n < length ? n : length - 1;
        memmove(buf, buf + n - keep, keep);
    }
    fclose(f);
    return found;
}

static int empty_folder(const char *path)
{
    DIR *dir = opendir(path);
    if (!dir) return errno == ENOENT;
    struct dirent *e;
    errno = 0;
    while ((e = readdir(dir)))
        if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) break;
    int empty = !e && !errno;
    closedir(dir);
    return empty;
}

static int no_extensions(const char *prefix, const char *user, const char *name)
{
    // No cache of this result. A newly installed panel must be visible on
    // the very next start, including a linked folder or a UXP list entry.
    const char *roots[] = {"drive_c/Program Files (x86)/Common Files/Adobe",
                           "drive_c/Program Files/Common Files/Adobe", "AppData/Roaming/Adobe"};
    char root[PATH_MAX], path[PATH_MAX];
    struct stat st;
    const char *home = getenv("PRNUX_HOME");
    if (!home || snprintf(path, sizeof(path), "%s/cache/extensions.json", home) >= (int)sizeof(path)) return 0;
    // Let Python prune stale entries after the last panel is removed.
    if (stat(path, &st) ? errno != ENOENT : st.st_size > 2) return 0;
    if (stat(user, &st) || !S_ISDIR(st.st_mode)) return 0;
    for (size_t i = 0; i < COUNT(roots); i++) {
        if (snprintf(root, sizeof(root), "%s/%s", i == 2 ? user : prefix, roots[i]) >= (int)sizeof(root)) return 0;
        if (snprintf(path, sizeof(path), "%s/CEP/extensions", root) >= (int)sizeof(path) || !empty_folder(path))
            return 0;
        if (i == 0) continue;
        if (snprintf(path, sizeof(path), "%s/UXP/PluginsInfo/v1/premierepro.json", root) >= (int)sizeof(path)
            || !lstat(path, &st) || errno != ENOENT) return 0;
        if (snprintf(path, sizeof(path), "%s/UXP/Plugins/External", root) >= (int)sizeof(path)
            || !empty_folder(path)) return 0;
        if (i == 1 && (snprintf(path, sizeof(path), "%s/UXP/Plugins/%s/External", root, name) >= (int)sizeof(path)
            || !empty_folder(path))) return 0;
    }
    return 1;
}

static const char *section(const char *reg, const char *header)
{
    const char *p = strstr(reg, header);
    if (!p || (p != reg && p[-1] != '\n')) return NULL;
    return strchr(p, '\n');
}

static int reg_value(const char *section, const char *key, const char *value, int quoted)
{
    char line[192];
    if (!section) return 0;
    const char *end = strstr(section, "\n\n");
    snprintf(line, sizeof(line), "\n\"%s\"=", key);
    const char *p = strstr(section, line);
    if (!p || (end && p >= end)) return 0;
    p += strlen(line);
    if (quoted && *p++ != '"') return 0;
    size_t n = strlen(value);
    if (strncmp(p, value, n)) return 0;
    p += n;
    if (quoted && *p++ != '"') return 0;
    return *p == '\n' || !*p;
}

static int menu_ok(const char *reg)
{
    const char *color = section(reg, "[Control Panel\\\\Colors]");
    const char *desktop = section(reg, "[Control Panel\\\\Desktop]");
    const char *theme = section(reg, "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\ThemeManager]");
    if (!reg_value(desktop, "UserPreferencesMask", flat_mask, 0)) return 0;
    for (size_t i = 0; i < COUNT(colors); i++)
        if (!reg_value(color, colors[i].key, colors[i].value, 1)) return 0;
    int active = reg_value(theme, "ThemeActive", "1", 1);
    if (active) {
        const char *dll = strstr(theme, "\n\"DllName\"=\""), *end = strstr(theme, "\n\n");
        if (!dll || (end && dll >= end) || reg_value(theme, "DllName", "", 1)) return 0;
    } else if (!reg_value(theme, "ThemeActive", "0", 1)) return 0;
    return reg_value(color, "ButtonText", active ? button_dark : button_light, 1);
}

static int database_ok(char *data)
{
    int seen[COUNT(database)] = {0};
    char *line;
    while ((line = strsep(&data, "\n"))) {
        char *key = strsep(&line, "\t");
        if (!line) continue;
        for (size_t i = 0; i < COUNT(database); i++) {
            if (strcmp(key, database[i].key)) continue;
            line[strcspn(line, "\t\r")] = 0;
            if (strcmp(line, database[i].value)) return 0;
            seen[i] = 1;
        }
    }
    for (size_t i = 0; i < COUNT(database); i++) if (!seen[i]) return 0;
    return 1;
}

static struct json_object *parse_object(const char *data)
{
    struct json_tokener *tok = json_tokener_new();
    if (!tok) return NULL;
    json_tokener_set_flags(tok, JSON_TOKENER_STRICT);
    struct json_object *obj = json_tokener_parse_ex(tok, data, -1);
    if (json_tokener_get_error(tok) != json_tokener_success || !json_object_is_type(obj, json_type_object)) {
        json_object_put(obj);
        obj = NULL;
    }
    json_tokener_free(tok);
    return obj;
}

static int report_ok(const char *data)
{
    struct json_object *obj = parse_object(data), *field;
    int ok = obj && json_object_object_get_ex(obj, "warn_matches", &field) &&
        json_object_object_get_ex(obj, "last_match_job", &field) &&
        json_object_object_get_ex(obj, "show_issues_at_startup", &field) &&
        json_object_is_type(field, json_type_boolean) && !json_object_get_boolean(field);
    json_object_put(obj);
    return ok;
}

static char *property(char *data, const char *key)
{
    char tag[96];
    snprintf(tag, sizeof(tag), "<%s>", key);
    char *start = strstr(data, tag);
    if (!start) return NULL;
    start += strlen(tag);
    char *end = strchr(start, '<');
    snprintf(tag, sizeof(tag), "</%s>", key);
    if (!end || strncmp(end, tag, strlen(tag))) return NULL;
    return strndup(start, end - start);
}

static int matches(char *data, const char *key, const char *wanted)
{
    char *value = property(data, key);
    int ok = value && !strcmp(value, wanted);
    free(value);
    return ok;
}

static int prefs_ok(char *data, int mme)
{
    if (!matches(data, gpu_ui, "false")) return 0;
    const char *divisor = getenv("PRNUX_PREVIEW_DIVISOR");
    if (divisor && (!matches(data, "MZ.Sequence.PlaybackFractionalResolution", divisor) ||
                    !matches(data, "MZ.Sequence.ScrubbingFractionalResolution", divisor))) return 0;
    char *raw = property(data, audio_tag);
    if (!raw) return 0;
    struct json_object *obj = strchr(raw, '&') ? NULL : parse_object(raw), *classes;
    free(raw);
    int ok = obj && json_object_object_get_ex(obj, "abe.io.audio.classes", &classes) &&
             json_object_is_type(classes, json_type_array);
    if (ok) {
        for (size_t i = 0; i < json_object_array_length(classes); i++) {
            struct json_object *value, *item = json_object_array_get_idx(classes, i);
            if (!json_object_is_type(item, json_type_object)) { ok = 0; break; }
            if (!json_object_object_get_ex(item, "abe.io.audio.mme.latency", &value)) continue;
            if (!json_object_is_type(value, json_type_int) || json_object_get_int(value) != mme) { ok = 0; break; }
        }
    }
    json_object_put(obj);
    return ok;
}

static int settings_ok(const char *user, const char *name, int version, int mme)
{
    char dir[PATH_MAX], path[PATH_MAX];
    if (snprintf(dir, sizeof(dir), "%s/AppData/Roaming/Adobe/Premiere Pro/%d.0", user, version)
            >= (int)sizeof(dir)) return 0;
    if (!option("PRNUX_SCR_DIALOG", "1")) {
        char *data = load(dir, "SCRPriorState.json");
        int ok = data && report_ok(data);
        free(data);
        if (!ok) return 0;
    }
    if (option("PRNUX_PREMIERE_SETTINGS", "0")) return 1;
    char *db = load(dir, "Debug Database.txt");
    int ok = db && database_ok(db);
    free(db);
    if (!ok) return 0;
    if (snprintf(dir, sizeof(dir), "%s/Documents/Adobe/Premiere Pro/%d.0", user, version) >= (int)sizeof(dir) ||
        snprintf(path, sizeof(path), "Profile-%s", name) >= (int)sizeof(path)) return 0;
    DIR *profiles = opendir(dir);
    if (!profiles) return 0;
    struct dirent *entry;
    int found = 0;
    errno = 0;
    while ((entry = readdir(profiles))) {
        if (strncmp(entry->d_name, "Profile-", 8)) continue;
        if (strcmp(path, entry->d_name)) break;  // Python checks every profile.
        found = 1;
    }
    ok = found && !entry && !errno;
    closedir(profiles);
    if (!ok || snprintf(path, sizeof(path), "Profile-%s/Adobe Premiere Pro Prefs", name) >= (int)sizeof(path))
        return 0;
    char *prefs = load(dir, path);
    ok = prefs && prefs_ok(prefs, mme);
    free(prefs);
    return ok;
}

int main(int argc, char **argv)
{
    const char *prefix = getenv("WINEPREFIX"), *pp = getenv("PP_DIR"), *name = getenv("USER");
    if (argc != 3 || !prefix || !pp || !name || !*name || strchr(name, '/')) return 1;
    if (strcmp(argv[2], "auto") && strcmp(argv[2], "20") && strcmp(argv[2], "30")) return 1;
    char *xml = load(pp, "AMT/application.xml");
    if (!xml) return 1;
    const char *key = "<Data key=\"ProductVersion\">";
    const char *value = strstr(xml, key);
    int version = 0;
    if (value) {
        value += strlen(key);
        if (!strncmp(value, "27.", 3)) version = 27;
        if (!strncmp(value, "26.", 3)) version = 26;
    }
    free(xml);
    if (!version || (enabled("PRNUX_EXT_CHECK") && !no_extensions(prefix, argv[1], name))) return 1;
    if (enabled("PRNUX_DARK_MENU")) {
        char *reg = load(prefix, "user.reg");
        int ok = reg && menu_ok(reg);
        free(reg);
        if (!ok) return 1;
    }
    int mme = atoi(argv[2]);
    if (!mme) {
        const char *bin = getenv("WINE_BIN_DIR");
        mme = has_marker(bin, "x86_64-windows/winmm.dll", "due back by the audio clock") &&
              has_marker(bin, "x86_64-unix/winepulse.so", "steady clock offset") ? 20 : 30;
    }
    if (!settings_ok(argv[1], name, version, mme)) return 1;
    if (!option("PRNUX_IMPORT_CONVERT", "0")) puts(import_types);
    return 0;
}
