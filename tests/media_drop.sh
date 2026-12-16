#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Exercise the Wine format parser and the worker handshake with no live X server.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cat > "$tmp/test.c" <<'C'
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/wait.h>
struct client_message { unsigned long window; };
#include "media_drop.h"
int main(int argc, char **argv)
{
    const uint32_t item[] = { 15, 32, 20, 0, 0, 0, 1, 0x003a005a, 0x0041005c, 0 };
    struct full { struct client_message head; long data[5]; } event = { {77}, {99} };
    assert(argc == 2);
    setenv("PRNUX_MEDIA_SOCKET", argv[1], 1);
    remember_media(0, sizeof(item)-1, (intptr_t)item);
    assert(!media_names);
    remember_media(0, sizeof(item), (intptr_t)item);
    assert(media_length == 12 && !queue_media(&event.head));
    remember_media(1, 0, 0);
    assert(!media_names && !have_point);
    remember_media(0, sizeof(item), (intptr_t)item);
    remember_media(2, 42, 0);
    assert(!queue_media(&event.head)); /* no worker */
    int fd = socket(AF_UNIX, SOCK_SEQPACKET, 0);
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    strcpy(address.sun_path, argv[1]);
    assert(!bind(fd, (void *)&address, sizeof(address)) && !listen(fd, 2));
    pid_t child = fork();
    assert(child >= 0);
    if (!child)
    {
        for (int ready=0; ready<=1; ++ready)
        {
            int peer = accept(fd, NULL, NULL);
            uint32_t packet[6];
            assert(recv(peer, packet, sizeof(packet), 0) == sizeof(packet));
            assert(packet[0] == 77 && packet[1] == 99 && packet[2] == 42);
            assert(!memcmp(packet+3, item+7, 12));
            if (ready)
            {
                char ack;
                assert(send(peer, "Q", 1, 0) == 1);
                assert(recv(peer, &ack, 1, 0) == 1 && ack == 'Y');
            }
            close(peer);
        }
        return 0;
    }
    assert(!queue_media(&event.head));
    assert(queue_media(&event.head));
    int status;
    assert(waitpid(child,&status,0) == child && status == 0);
    clear_media();
    return 0;
}
C
"${CC:-cc}" -Wall -Wextra -O2 -I x11-drop "$tmp/test.c" -o "$tmp/test"
timeout 5 "$tmp/test" "$tmp/socket"
echo 'media_drop: passed'
