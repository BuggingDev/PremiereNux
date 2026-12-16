/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Optional local media worker. Wine 11.17 passes its format entries on
 * ENTER and frees them immediately. Keep only the Unicode CF_HDROP names
 * until DROP. Never queue a conversion on hover or on a cancelled drag.
 */
#include <stdlib.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <poll.h>

#define MEDIA_LIMIT (128 * 1024)
static _Thread_local char *media_names;
static _Thread_local size_t media_length;
static _Thread_local uint32_t media_point;
static _Thread_local int have_point;

static void clear_media(void)
{
    free(media_names);
    media_names = NULL;
    media_length = 0;
    have_point = 0;
}

static void remember_media(unsigned int msg, uintptr_t size, intptr_t param)
{
    if (msg == 2) /* WINE_DRAG_DROP_DRAG */
    {
        media_point = size;
        have_point = 1;
        return;
    }
    if (msg > 1) return;
    clear_media();
    if (msg || !param || !size || size > MEDIA_LIMIT || !getenv("PRNUX_MEDIA_SOCKET")) return;

    /* Wine include/ntuser.h: format, byte count, payload, padding to 8 bytes. */
    const unsigned char *p = (const unsigned char *)param;
    while (size >= 8)
    {
        uint32_t header[2], drop[5];
        memcpy(header, p, sizeof(header));
        size_t bytes = header[1];
        if (bytes > size - 8) return;
        if (header[0] == 15 && bytes >= sizeof(drop)) /* CF_HDROP */
        {
            memcpy(drop, p + 8, sizeof(drop));
            if (!drop[4] || drop[0] < sizeof(drop) || drop[0] > bytes - 4 || (bytes - drop[0]) % 2) return;
            media_length = bytes - drop[0];
            media_names = malloc(media_length);
            if (media_names) memcpy(media_names, p + 8 + drop[0], media_length);
            return;
        }
        size_t next = (8 + bytes + 7) & ~(size_t)7;
        if (next >= size) return;
        size -= next;
        p += next;
    }
}

static int queue_media(const struct client_message *event)
{
    const char *path = getenv("PRNUX_MEDIA_SOCKET");
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (!media_names || !have_point || !path || !*path || strlen(path) >= sizeof(addr.sun_path)) return 0;
    strcpy(addr.sun_path, path);
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return 0;

    /* XClientMessageEvent.data.l[0] is the source. The worker lets its own
     * completed drops and already supported media pass through unchanged. */
    const struct full_message { struct client_message head; long data[5]; } *msg = (const void *)event;
    uint32_t meta[] = {event->window, msg->data[0], media_point};
    struct iovec vec[] = {{meta, sizeof(meta)}, {media_names, media_length}};
    struct msghdr packet = {.msg_iov = vec, .msg_iovlen = 2};
    struct pollfd pollfd = {.fd = fd, .events = POLLIN};
    char reply;
    int queued = !connect(fd, (struct sockaddr *)&addr, sizeof(addr)) &&
                 sendmsg(fd, &packet, MSG_NOSIGNAL) == (ssize_t)(sizeof(meta) + media_length) &&
                 poll(&pollfd, 1, 120) > 0 && recv(fd, &reply, 1, 0) == 1 && reply == 'Q' &&
                 send(fd, "Y", 1, MSG_NOSIGNAL) == 1;
    close(fd);
    return queued;
}
