// SPDX-License-Identifier: GPL-3.0-or-later
// Query server details and sinks over a single PulseAudio connection.
#include <pulse/pulseaudio.h>
#include <stdio.h>
#include <unistd.h>

struct result {
    unsigned outputs;
    int listed;
    char server[256];
};

static void info(pa_context *ctx, const pa_server_info *server, void *userdata)
{
    (void)ctx;
    struct result *r = userdata;
    if (server && server->server_name)
        snprintf(r->server, sizeof(r->server), "%s", server->server_name);
}

static void sink(pa_context *ctx, const pa_sink_info *item, int end, void *userdata)
{
    (void)ctx;
    struct result *r = userdata;
    if (end) r->listed = end;
    else if (item) r->outputs++;
}

int main(void)
{
    alarm(4);
    pa_mainloop *loop = pa_mainloop_new();
    if (!loop) return 2;
    pa_context *ctx = pa_context_new(pa_mainloop_get_api(loop), "PremiereNux");
    int status = 1;
    struct result r = {0};
    pa_operation *server = NULL, *outputs = NULL;
    if (!ctx || pa_context_connect(ctx, NULL, PA_CONTEXT_NOFLAGS, NULL) < 0) goto done;
    while (pa_context_get_state(ctx) != PA_CONTEXT_READY) {
        if (!PA_CONTEXT_IS_GOOD(pa_context_get_state(ctx)) || pa_mainloop_iterate(loop, 1, NULL) < 0)
            goto done;
    }
    server = pa_context_get_server_info(ctx, info, &r);
    outputs = pa_context_get_sink_info_list(ctx, sink, &r);
    if (!server || !outputs) goto done;
    while (pa_operation_get_state(server) == PA_OPERATION_RUNNING ||
           pa_operation_get_state(outputs) == PA_OPERATION_RUNNING) {
        if (pa_context_get_state(ctx) != PA_CONTEXT_READY || pa_mainloop_iterate(loop, 1, NULL) < 0)
            goto done;
    }
    if (r.listed > 0 && r.outputs && *r.server) {
        printf("%s, %u output(s)\n", r.server, r.outputs);
        status = 0;
    }
done:
    if (server) pa_operation_unref(server);
    if (outputs) pa_operation_unref(outputs);
    if (ctx) {
        pa_context_disconnect(ctx);
        pa_context_unref(ctx);
    }
    pa_mainloop_free(loop);
    return status;
}
