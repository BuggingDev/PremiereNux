// SPDX-License-Identifier: GPL-3.0-or-later
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <jansson.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/random.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static const char inspect[] =
    "var p=app.project,s=['Version '+app.version];if(!p)return 'No project';"
    "if(typeof p.activeSequence!=='undefined'){"
    "s.push(p.path||'Unsaved',p.sequences.numSequences+' sequences');"
    "var q=p.activeSequence;if(q){s.push(q.name,q.videoTracks.numTracks+' video tracks',"
    "q.audioTracks.numTracks+' audio tracks');var c=q.getSelection();"
    "for(var i=0;i<c.length;i++)s.push(c[i].name+' @ '+c[i].start.seconds);}}"
    "else{s.push(p.file?p.file.fsName:'Unsaved',p.numItems+' items');var a=p.activeItem;"
    "if(a){s.push(a.name);if(a instanceof CompItem){s.push(a.numLayers+' layers');"
    "for(var j=0;j<a.selectedLayers.length;j++)s.push(a.selectedLayers[j].name);}}}"
    "return s.join('\\n');";

static json_t *error_result(const char *message) { return json_pack("{s:b,s:s}", "ok", 0, "text", message); }

static long long ms(clockid_t clock) {
    struct timespec t;
    clock_gettime(clock, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static json_t *exchange_job(const char *host, const char *body) {
    char name[96], token[34] = {0}, reply[96], id[33];
    unsigned char raw[16];
    if (getrandom(raw, sizeof raw, 0) != sizeof raw)
        return error_result("Random source failed");
    for (int i = 0; i < 16; i++)
        sprintf(id + 2 * i, "%02x", raw[i]);
    snprintf(name, sizeof name, "%s.session", host);
    int fd = open(name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    ssize_t n = fd < 0 ? -1 : read(fd, token, 33);
    if (fd >= 0)
        close(fd);
    if (n != 32 || strspn(token, "0123456789abcdef") != 32)
        return error_result("Open Nux Control in the editor and allow access");
    snprintf(name, sizeof name, "%s.%s", host, token);
    snprintf(reply, sizeof reply, "%s.%s.json", host, id);
    json_t *job =
        json_pack("{s:s,s:s,s:I}", "id", id, "body", body, "until", (json_int_t)(ms(CLOCK_REALTIME) + 30000));
    char temp[] = ".job.XXXXXX";
    fd = mkstemp(temp);
    int failed = !job || fd < 0 || json_dumpfd(job, fd, JSON_COMPACT);
    json_decref(job);
    if (fd >= 0) {
        if (close(fd))
            failed = 1;
        if (!failed && link(temp, name))
            failed = 1;
        unlink(temp);
    }
    if (failed)
        return error_result("Cannot queue request. Check permissions and pending jobs");
    long long end = ms(CLOCK_MONOTONIC) + 30000;
    while (ms(CLOCK_MONOTONIC) < end) {
        fd = open(reply, O_RDONLY | O_NONBLOCK | O_NOFOLLOW);
        if (fd >= 0) {
            struct stat st;
            json_t *result = NULL;
            if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size <= 4194304)
                result = json_loadfd(fd, 0, NULL);
            close(fd);
            if (json_is_boolean(json_object_get(result, "ok")) &&
                json_is_string(json_object_get(result, "text"))) {
                unlink(reply);
                return result;
            }
            json_decref(result);
        }
        usleep(50000);
    }
    if (!unlink(name))
        return error_result("No response. Request withdrawn. Reopen Nux Control");
    return error_result("Timeout after dispatch. Check the editor before retrying");
}

static json_t *run(const char *host, const char *body) {
    if (!host || (strcmp(host, "pp") && strcmp(host, "ae")) || !body || !*body || strlen(body) > 65536)
        return error_result("Expected pp or ae and 1..65536 bytes of ExtendScript");
    char name[32];
    snprintf(name, sizeof name, "%s.lock", host);
    int fd = open(name, O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
    if (fd < 0)
        return error_result("Cannot open lock");
    json_t *result = flock(fd, LOCK_EX | LOCK_NB) ? error_result("Editor busy") : exchange_job(host, body);
    close(fd);
    return result;
}

static json_t *tool(int script) {
    json_t *props = json_pack("{s:{s:s,s:[s,s]}}", "host", "type", "string", "enum", "pp", "ae");
    json_t *required = json_pack("[s]", "host");
    if (script) {
        json_object_set_new(props, "body", json_pack("{s:s}", "type", "string"));
        json_array_append_new(required, json_string("body"));
    }
    return json_pack(
        "{s:s,s:s,s:{s:s,s:o,s:o,s:b}}", "name", script ? "nux_script" : "nux_inspect", "description",
        script ? "Execute arbitrary ExtendScript function body in Premiere (pp) or After Effects (ae). Use "
                 "return for text. Can modify files and projects. Only run trusted code with authorization."
               : "Read project, active timeline or composition and selection in Premiere (pp) or After Effects "
                 "(ae).",
        "inputSchema", "type", "object", "properties", props, "required", required, "additionalProperties", 0);
}

static void rpc(json_t *message) {
    json_t *id = json_object_get(message, "id"), *params = json_object_get(message, "params");
    const char *method = json_string_value(json_object_get(message, "method"));
    const char *version = json_string_value(json_object_get(message, "jsonrpc"));
    if (!version || strcmp(version, "2.0") || (id && !json_is_string(id) && !json_is_integer(id)))
        method = NULL;
    if (message && method && !id)
        return;
    json_t *res = NULL;
    int code = -32600;
    if (!message)
        code = -32700;
    else if (method && id) {
        code = -32601;
        if (!strcmp(method, "initialize")) {
            const char *v = json_string_value(json_object_get(params, "protocolVersion"));
            if (!v || (strcmp(v, "2024-11-05") && strcmp(v, "2025-03-26") && strcmp(v, "2025-11-25")))
                v = "2025-06-18";
            res = json_pack("{s:s,s:{s:{}},s:{s:s,s:s}}", "protocolVersion", v, "capabilities", "tools",
                            "serverInfo", "name", "nux", "version", "1.0");
        } else if (!strcmp(method, "ping"))
            res = json_object();
        else if (!strcmp(method, "tools/list"))
            res = json_pack("{s:[o,o]}", "tools", tool(0), tool(1));
        else if (!strcmp(method, "tools/call")) {
            const char *name = json_string_value(json_object_get(params, "name"));
            json_t *args = json_object_get(params, "arguments");
            code = -32602;
            if (name && (!strcmp(name, "nux_inspect") || !strcmp(name, "nux_script"))) {
                json_t *r = run(
                    json_string_value(json_object_get(args, "host")),
                    !strcmp(name, "nux_inspect") ? inspect : json_string_value(json_object_get(args, "body")));
                res = json_pack("{s:[{s:s,s:O}],s:b}", "content", "type", "text", "text",
                                json_object_get(r, "text"), "isError", !json_is_true(json_object_get(r, "ok")));
                json_decref(r);
            }
        }
    }
    json_t *out = json_pack("{s:s,s:O}", "jsonrpc", "2.0", "id", id ? id : json_null());
    if (res)
        json_object_set_new(out, "result", res);
    else
        json_object_set_new(out, "error",
                            json_pack("{s:i,s:s}", "code", code, "message",
                                      code == -32601   ? "Method not found"
                                      : code == -32602 ? "Invalid parameters"
                                      : code == -32700 ? "Parse error"
                                                       : "Invalid request"));
    json_dumpf(out, stdout, JSON_COMPACT);
    puts("");
    fflush(stdout);
    json_decref(out);
}

int main(int argc, char **argv) {
    umask(077);
    struct stat st;
    if (argc < 2 || chdir(argv[1]) || stat(".", &st) || st.st_uid != getuid() || (st.st_mode & 077)) {
        fprintf(stderr, "Expected private Nux Control directory (0700)\n");
        return 1;
    }
    if (argc == 3 && !strcmp(argv[2], "mcp")) {
        char *line = NULL;
        size_t size = 0;
        while (getline(&line, &size, stdin) > 0) {
            json_t *m = json_loads(line, JSON_REJECT_DUPLICATES, NULL);
            rpc(m);
            json_decref(m);
        }
        free(line);
        return 0;
    }
    const char *body = NULL;
    char buf[65538];
    if (argc == 4 && !strcmp(argv[3], "inspect"))
        body = inspect;
    if (argc == 5 && !strcmp(argv[3], "script")) {
        body = argv[4];
        if (!strcmp(body, "-")) {
            size_t n = fread(buf, 1, sizeof buf - 1, stdin);
            if (ferror(stdin) || memchr(buf, 0, n))
                return 1;
            buf[n] = 0;
            body = buf;
        }
    }
    json_t *r = run(argc > 2 ? argv[2] : NULL, body);
    json_dumpf(r, stdout, JSON_COMPACT);
    puts("");
    int status = !json_is_true(json_object_get(r, "ok"));
    json_decref(r);
    return status;
}
