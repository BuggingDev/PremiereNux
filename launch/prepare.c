// SPDX-License-Identifier: GPL-3.0-or-later
// Read-only checks for an already configured prefix. Any unknown state,
// incomplete read or required change goes through launch_prepare.py. Its
// result for third-party extensions is used again until one of them changes.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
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

// The identity of everything that premiere_extensions.py reads, without
// reading it here: launch_prepare.py stores this number with its log lines
// when a check had nothing to change, and the next start repeats the lines
// while the number stays the same. It detects changes, it is no signature.
struct scan { uint64_t sum; unsigned entries; };

static uint64_t mix(uint64_t hash, const void *data, size_t length)
{
    const unsigned char *p = data;
    while (length--) hash = (hash ^ *p++) * 0x100000001b3ULL;
    return hash;
}

// Records are added up, so the order of readdir does not matter.
static void record(struct scan *scan, const char *path, const char *extra, const struct stat *st)
{
    uint64_t hash = mix(0xcbf29ce484222325ULL, path, strlen(path) + 1);
    hash = mix(hash, extra, strlen(extra) + 1);
    if (st) {
        // An installer can preserve size and mtime when replacing a file.
        const int64_t id[] = {st->st_size, st->st_mtim.tv_sec, st->st_mtim.tv_nsec, st->st_ctim.tv_sec,
                              st->st_ctim.tv_nsec, st->st_ino, st->st_mode};
        hash = mix(hash, id, sizeof(id));
    }
    hash = (hash ^ hash >> 30) * 0xbf58476d1ce4e5b9ULL;
    hash = (hash ^ hash >> 27) * 0x94d049bb133111ebULL;
    scan->sum += hash ^ hash >> 31;
}

// --ext-location links whole extensions into the folders that Adobe reads.
// A linked folder anywhere else would hide changes, so it fails the scan.
static int walk(struct scan *scan, const char *path, int depth)
{
    DIR *dir = opendir(path);
    if (!dir) {
        record(scan, path, "absent", NULL);
        return errno == ENOENT && !depth;
    }
    const char *base = strrchr(path, '/');
    int links = base && (!strcmp(base, "/extensions") || !strcmp(base, "/External")), ok = depth < 32;
    struct dirent *e;
    while (ok && (errno = 0, e = readdir(dir))) {
        char name[PATH_MAX], target[PATH_MAX] = "";
        struct stat st, own;
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        ok = ++scan->entries < 200000 &&
             snprintf(name, sizeof(name), "%s/%s", path, e->d_name) < (int)sizeof(name) &&
             !fstatat(dirfd(dir), e->d_name, &own, AT_SYMLINK_NOFOLLOW);
        if (!ok) break;
        st = own;
        if (S_ISLNK(own.st_mode) && fstatat(dirfd(dir), e->d_name, &st, 0)) {
            ok = links && errno == ENOENT;
            record(scan, name, "broken", &own);
        } else if (!S_ISDIR(st.st_mode)) record(scan, name, "", &st);
        else {
            if (S_ISLNK(own.st_mode)) ok = links && realpath(name, target);
            record(scan, name, target, NULL);
            ok = ok && walk(scan, name, depth + 1);
        }
    }
    if (errno) ok = 0;
    closedir(dir);
    return ok;
}

static int extensions_id(const char *prefix, const char *user, const char *pp, uint64_t *id)
{
    // The helper itself is in the list: an update rebuilds it, and may log
    // the same extensions in other words.
    const char *files[] = {"AMT/application.xml", "Adobe Premiere Pro.exe", "PlugPlug.dll", "/proc/self/exe"};
    const char *roots[] = {"drive_c/Program Files (x86)/Common Files/Adobe",
                           "drive_c/Program Files/Common Files/Adobe", "AppData/Roaming/Adobe"};
    char root[PATH_MAX], path[PATH_MAX];
    struct scan scan = {0};
    struct stat st;
    if (stat(user, &st) || !S_ISDIR(st.st_mode)) return 0;
    for (size_t i = 0; i < COUNT(files); i++) {
        int n = *files[i] == '/' ? snprintf(path, sizeof(path), "%s", files[i])
                                 : snprintf(path, sizeof(path), "%s/%s", pp, files[i]);
        if (n >= (int)sizeof(path)) return 0;
        int missing = stat(path, &st);
        if (missing && errno != ENOENT) return 0;
        record(&scan, path, missing ? "absent" : "", missing ? NULL : &st);
    }
    for (size_t i = 0; i < COUNT(roots); i++) {
        if (snprintf(root, sizeof(root), "%s/%s", i == 2 ? user : prefix, roots[i]) >= (int)sizeof(root) ||
            snprintf(path, sizeof(path), "%s/CEP/extensions", root) >= (int)sizeof(path) ||
            !walk(&scan, path, 0)) return 0;
        if (i == 0) continue;
        if (snprintf(path, sizeof(path), "%s/UXP/Plugins", root) >= (int)sizeof(path) ||
            !walk(&scan, path, 0)) return 0;
        // UXP may write the same list again: compare what it says.
        if (snprintf(path, sizeof(path), "%s/UXP/PluginsInfo/v1/premierepro.json", root) >= (int)sizeof(path))
            return 0;
        int missing = lstat(path, &st);
        if (missing && errno != ENOENT) return 0;
        char *list = missing ? NULL : load(root, "UXP/PluginsInfo/v1/premierepro.json");
        if (!missing && !list) return 0;
        record(&scan, path, list ? list : "", NULL);
        free(list);
    }
    *id = scan.sum;
    return 1;
}

// CEP names the extensions that it refused in a log in the user's Temp.
static int cep_refused(const char *user, int csxs)
{
    char dir[PATH_MAX], name[64];
    if (snprintf(dir, sizeof(dir), "%s/AppData/Local/Temp", user) >= (int)sizeof(dir)) return 1;
    snprintf(name, sizeof(name), "CEP%d-PPRO.log", csxs);
    DIR *temp = opendir(dir);
    if (!temp) return errno != ENOENT;
    struct dirent *e;
    int refused = 0;
    while (!refused && (errno = 0, e = readdir(temp))) {
        if (strcasecmp(e->d_name, name)) continue;
        struct stat st;
        if (!fstatat(dirfd(temp), e->d_name, &st, 0) && !st.st_size) continue;
        char *log = load(dir, e->d_name);
        refused = !log || strstr(log, "Signature verification failed");
        free(log);
    }
    if (errno) refused = 1;
    closedir(temp);
    return refused;
}

// The stored state is "ID CSXS DEBUG" and the log lines of that check.
static char *known_extensions(const char *prefix, const char *user, uint64_t id)
{
    const char *home = getenv("PRNUX_HOME");
    char *state = home ? load(home, "cache/extensions.state") : NULL, *lines = NULL;
    unsigned long long saved;
    int csxs, debug, used = 0;
    if (!state || sscanf(state, "%16llx %d %d%n", &saved, &csxs, &debug, &used) != 3 || saved != id ||
        state[used] != '\n' || !state[used + 1]) goto end;
    char *reg = load(prefix, "user.reg"), key[64];
    snprintf(key, sizeof(key), "[Software\\\\Adobe\\\\CSXS.%d]", csxs);
    int on = reg && reg_value(section(reg, key), "PlayerDebugMode", "1", 1);
    int off = reg && !on && !strcasestr(reg, "\"PlayerDebugMode\"");
    free(reg);
    if (debug ? on : off && !cep_refused(user, csxs)) lines = strdup(state + used + 1);
end:
    free(state);
    return lines;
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

// Wine's crash dialog is off, or PRNUX_CRASH_DIALOG=1 has it on (launch_prepare.py says why).
static int crash_ok(const char *reg)
{
    int off = reg_value(section(reg, "[Software\\\\Wine\\\\WineDbg]"), "ShowCrashDialog", "dword:00000000", 0);
    return option("PRNUX_CRASH_DIALOG", "1") ? !off : off;
}

static int database_ok(char *data, int version)
{
    const struct pair *buffer = NULL;
    if (version == 27) {
        if (option("PRNUX_PLAYBACK_BUFFER", "1")) buffer = buffer_on;
        if (option("PRNUX_PLAYBACK_BUFFER", "0")) buffer = buffer_off;
    }
    size_t count = COUNT(database) + (buffer ? COUNT(buffer_on) : 0);
    int seen[COUNT(database) + COUNT(buffer_on)] = {0};
    char *line;
    while ((line = strsep(&data, "\n"))) {
        char *key = strsep(&line, "\t");
        if (!line) continue;
        for (size_t i = 0; i < count; i++) {
            const struct pair *row = i < COUNT(database) ? &database[i] : &buffer[i - COUNT(database)];
            if (strcmp(key, row->key)) continue;
            line[strcspn(line, "\t\r")] = 0;
            if (strcmp(line, row->value)) return 0;
            seen[i] = 1;
        }
    }
    for (size_t i = 0; i < count; i++) if (!seen[i]) return 0;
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
    int ok = db && database_ok(db, version);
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

// On a miss, *id is what the extensions looked like before Python reads them.
static int prepared(int argc, char **argv, uint64_t *id, char **lines)
{
    const char *prefix = getenv("WINEPREFIX"), *pp = getenv("PP_DIR"), *name = getenv("USER");
    if (argc != 3 || !prefix || !pp || !name || !*name || strchr(name, '/')) return 0;
    if (strcmp(argv[2], "auto") && strcmp(argv[2], "20") && strcmp(argv[2], "30")) return 0;
    char *xml = load(pp, "AMT/application.xml");
    if (!xml) return 0;
    const char *key = "<Data key=\"ProductVersion\">";
    const char *value = strstr(xml, key);
    int version = 0;
    if (value) {
        value += strlen(key);
        if (!strncmp(value, "27.", 3)) version = 27;
        if (!strncmp(value, "26.", 3)) version = 26;
    }
    free(xml);
    if (!version) return 0;
    if (enabled("PRNUX_EXT_CHECK") && !no_extensions(prefix, argv[1], name)) {
        if (!extensions_id(prefix, argv[1], pp, id)) return 0;
        *lines = known_extensions(prefix, argv[1], *id);
        if (!*lines) return 0;
    }
    char *reg = load(prefix, "user.reg");
    int ok = crash_ok(reg ? reg : "") && (!enabled("PRNUX_DARK_MENU") || (reg && menu_ok(reg)));
    free(reg);
    if (!ok) return 0;
    int mme = atoi(argv[2]);
    if (!mme) {
        const char *bin = getenv("WINE_BIN_DIR");
        mme = has_marker(bin, "x86_64-windows/winmm.dll", "due back by the audio clock") &&
              has_marker(bin, "x86_64-unix/winepulse.so", "steady clock offset") ? 20 : 30;
    }
    return settings_ok(argv[1], name, version, mme);
}

// Success prints the Import filter, then the log lines of the extensions.
// Status 1 prints the number for launch_prepare.py, when there is one.
int main(int argc, char **argv)
{
    uint64_t id = 0;
    char *lines = NULL;
    int ok = prepared(argc, argv, &id, &lines);
    if (!ok) {
        if (id) printf("%016llx\n", (unsigned long long)id);
    } else {
        if (!option("PRNUX_IMPORT_CONVERT", "0")) puts(import_types);
        else if (lines) putchar('\n');
        if (lines) fputs(lines, stdout);
    }
    free(lines);
    return !ok;
}
