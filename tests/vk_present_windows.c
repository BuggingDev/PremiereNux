/* SPDX-License-Identifier: LGPL-2.1-or-later */
/* Real X DAMAGE events on a private display, with a stand-in Vulkan queue. */
#include "premierenux_present.c"
#include <X11/Xlib.h>
#include <assert.h>

static VkResult submit(void *queue, const struct vk_present_info *info)
{
    (void)queue;
    (void)info;
    return VK_SUCCESS;
}

static struct swapchain *make_chain(Display *display, int index)
{
    struct swapchain *sc = calloc(1, sizeof(*sc));
    unsigned int drawn;
    assert(sc);
    sc->handle = index + 1;
    sc->wake_fd = -1;
    sc->window = XCreateSimpleWindow(display, DefaultRootWindow(display), 50 * index, 0, 40, 40, 0, 0, 0);
    XMapWindow(display, sc->window);
    XSync(display, False);
    sc->next = swapchains;
    swapchains = sc;
    assert(before_present(sc, &drawn));
    return sc;
}

struct wait_job
{
    struct swapchain *sc;
    unsigned int drawn;
    int done;
};

static void *wait_window(void *arg)
{
    struct wait_job *job = arg;
    job->done = after_present(job->sc, job->drawn, now_ns() + 1000000000ll);
    return NULL;
}

int main(void)
{
    Display *display = XOpenDisplay(NULL);
    struct device dev = { .key = &dev, .present = submit };
    struct swapchain *sc[4];
    VkHandle handles[4] = {1, 2, 3, 4};
    struct vk_present_info info = { .count = 4, .swapchains = handles };
    long long start, elapsed;
    struct wait_job job;
    pthread_t thread;
    unsigned int drawn;
    int i, sleeping = 0;
    assert(display);
    opt_mode = 2;
    opt_timeout = 50000000ll;
    devices = &dev;
    for (i = 0; i < 4; i++) sc[i] = make_chain(display, i);
    /* Check the default path too. A mapped child of a 1x1 parent is
     * Wine's offscreen target. Top-level and unmapped windows pass through. */
    Window parent = XCreateSimpleWindow(display, DefaultRootWindow(display), 0, 100, 1, 1, 0, 0, 0);
    Window child = XCreateSimpleWindow(display, parent, 0, 0, 30, 30, 0, 0, 0);
    XMapWindow(display, parent);
    XMapWindow(display, child);
    XSync(display, False);
    assert(!window_offscreen(parent) && window_offscreen(child));
    XUnmapWindow(display, child);
    XSync(display, False);
    assert(!window_offscreen(child));
    XDestroyWindow(display, parent);
    XSync(display, False);
    assert(!window_offscreen(child));
    start = now_ns();
    assert(layer_QueuePresentKHR(&dev.key, &info) == VK_SUCCESS);
    elapsed = now_ns() - start;
    printf("vk present: four stalled windows, %.2f ms total (50 ms budget)\n", elapsed / 1e6);
    assert(elapsed >= opt_timeout && elapsed < opt_timeout * 3);
    for (i = 0; i < 4; i++)
    {
        assert(sc[i]->late && sc[i]->quiet_until > start);
        assert(!before_present(sc[i], &drawn));
        XClearWindow(display, sc[i]->window);
    }
    XSync(display, False);
    for (i = 0; i < 4; i++)
    {
        assert(before_present(sc[i], &drawn));
        assert(!sc[i]->late);
    }

    /* Leave one queue asleep. A second queue must still see its own
     * drawing. Consume the first queue's event here to exercise wakeup. */
    job.sc = sc[0];
    assert(before_present(job.sc, &job.drawn));
    assert(!pthread_create(&thread, NULL, wait_window, &job));
    for (i = 0; i < 500 && !sleeping; i++)
    {
        usleep(1000);
        pthread_mutex_lock(&x_lock);
        sleeping = watch_find(job.sc->window)->waiting == job.sc;
        pthread_mutex_unlock(&x_lock);
    }
    assert(sleeping);
    /* An old event for the same XID must not wake the new watch. */
    pthread_mutex_lock(&x_lock);
    uint32_t stale[8] = {(uint32_t)X.damage_event, job.sc->window, 0};
    x_event((const uint8_t *)stale);
    assert(!job.sc->notified);
    pthread_mutex_unlock(&x_lock);
    assert(before_present(sc[1], &drawn));
    XClearWindow(display, sc[1]->window);
    XSync(display, False);
    assert(after_present(sc[1], drawn, now_ns() + opt_timeout));
    pthread_mutex_lock(&x_lock);
    assert(watch_find(job.sc->window)->drawn == job.drawn);
    XClearWindow(display, job.sc->window);
    XSync(display, False);
    x_read_events();
    assert(job.sc->notified);
    pthread_mutex_unlock(&x_lock);
    assert(!pthread_join(thread, NULL) && job.done);
    assert(!job.sc->notified && !watch_find(job.sc->window)->waiting);

    for (i = 0; i < 4; i++)
    {
        XDestroyWindow(display, sc[i]->window);
        swapchain_forget(sc[i]);
    }
    XCloseDisplay(display);
    puts("vk present: independent waits, cross-queue notification and recovery passed");
    return 0;
}
