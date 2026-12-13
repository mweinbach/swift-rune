/* Exercise the xdg-foreign wire on the app's display. The local peer consumes
   exactly one registry+sync on discovery, then only show and hide requests. */
#include "RuneWaylandExport.h"
#include <wayland-client.h>
#include <assert.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static int peer;
static uint32_t data[128];

static uint32_t receive(uint32_t object, uint16_t opcode) {
    struct pollfd wait = {peer, POLLIN, 0};
    assert(poll(&wait, 1, 1000) == 1);
    assert(recv(peer, data, 8, MSG_WAITALL) == 8);
    assert(data[0] == object && (uint16_t)data[1] == opcode);
    uint32_t size = data[1] >> 16;
    assert(size >= 8 && size <= sizeof(data) && !(size % 4));
    if (size > 8) assert(recv(peer, data + 2, size - 8, MSG_WAITALL) == (ssize_t)size - 8);
    return size;
}
static void empty(void) {
    struct pollfd wait = {peer, POLLIN, 0};
    assert(poll(&wait, 1, 0) == 0);
}
static void event(uint32_t object, uint16_t opcode, uint32_t words) {
    data[0] = object;
    data[1] = ((words * 4) << 16) | opcode;
    assert(write(peer, data, words * 4) == (ssize_t)(words * 4));
}
static uint32_t put_string(uint32_t index, const char *text) {
    uint32_t length = (uint32_t)strlen(text) + 1;
    data[index++] = length;
    memcpy(data + index, text, length);
    return index + (length + 3) / 4;
}
static void *discover(void *available) {
    assert(receive(1, WL_DISPLAY_GET_REGISTRY) == 12);
    uint32_t registry = data[2];
    assert(receive(1, WL_DISPLAY_SYNC) == 12);
    uint32_t sync = data[2];
    if (available) {
        data[2] = 19;
        uint32_t end = put_string(3, "zxdg_exporter_v2");
        data[end++] = 1;
        event(registry, 0, end);
    }
    data[2] = 42;
    event(sync, 0, 3);
    data[2] = sync;
    event(1, 1, 3);
    return (void *)(uintptr_t)registry;
}
static RuneWaylandExport *open_controller(struct wl_display *display, int available, uint32_t *registry) {
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, discover, available ? display : NULL));
    RuneWaylandExport *driver = rune_wayland_export_open((uintptr_t)display);
    void *id;
    assert(!pthread_join(thread, &id));
    *registry = (uint32_t)(uintptr_t)id;
    assert(available == (driver != NULL));
    return driver;
}
static uint32_t bind_exporter(uint32_t registry) {
    const uint32_t bytes = receive(registry, WL_REGISTRY_BIND);
    assert(data[2] == 19 && !strcmp((const char *)(data + 4), "zxdg_exporter_v2"));
    assert(data[bytes / 4 - 2] == 1);
    return data[bytes / 4 - 1];
}
static void expect_export(uint32_t exporter, uint32_t id, struct wl_proxy *surface) {
    assert(receive(exporter, 1) == 16);
    assert(data[2] == id && data[3] == wl_proxy_get_id(surface));
}
static void consume_input(struct wl_display *display) {
    struct pollfd fd = {wl_display_get_fd(display), POLLIN, 0};
    assert(!wl_display_prepare_read(display));
    assert(poll(&fd, 1, 1000) == 1);
    assert(!wl_display_read_events(display));
}
static void expect_handle(RuneWaylandExport *driver, uint32_t id, const char *value) {
    char *incoming = rune_wayland_export_take_handle(driver, id);
    assert(incoming && !strcmp(incoming, value));
    free(incoming);
    assert(!rune_wayland_export_take_handle(driver, id));
}
int main(void) {
    int sockets[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, sockets));
    peer = sockets[1];
    struct wl_display *display = wl_display_connect_to_fd(sockets[0]);
    assert(display);
    struct wl_proxy *s1 = wl_proxy_create((void *)display, &wl_surface_interface);
    struct wl_proxy *s2 = wl_proxy_create((void *)display, &wl_surface_interface);
    assert(s1 && s2);
    uint32_t registry;
    assert(!open_controller(display, 0, &registry));
    RuneWaylandExport *driver = open_controller(display, 1, &registry);
    uint32_t first = rune_wayland_export_toplevel(driver, (uintptr_t)s1);
    uint32_t exporter = bind_exporter(registry);
    expect_export(exporter, first, s1);
    uint32_t second = rune_wayland_export_toplevel(driver, (uintptr_t)s2);
    expect_export(exporter, second, s2);
    empty();
    event(second, 0, put_string(2, "handle-2"));
    event(first, 0, put_string(2, "handle-1"));
    /* The exporter drains only already-read events on its private queue. */
    assert(!rune_wayland_export_take_handle(driver, first));
    consume_input(display);
    expect_handle(driver, first, "handle-1");
    expect_handle(driver, second, "handle-2");
    event(first, 0, put_string(2, "late"));
    consume_input(display);
    rune_wayland_export_destroy(driver, first, 1);
    assert(receive(first, 0) == 8);
    uint32_t reopened = rune_wayland_export_toplevel(driver, (uintptr_t)s1);
    expect_export(exporter, reopened, s1);
    assert(!rune_wayland_export_take_handle(driver, reopened));
    rune_wayland_export_close(driver);
    assert(receive(reopened, 0) == 8);
    assert(receive(second, 0) == 8);
    assert(receive(exporter, 0) == 8);
    empty();

    driver = open_controller(display, 1, &registry);
    first = rune_wayland_export_toplevel(driver, (uintptr_t)s1);
    exporter = bind_exporter(registry);
    expect_export(exporter, first, s1);
    rune_wayland_export_disarm(driver);
    assert(rune_wayland_export_dead(driver));
    assert(!rune_wayland_export_toplevel(driver, (uintptr_t)s2));
    assert(!rune_wayland_export_take_handle(driver, first));
    rune_wayland_export_destroy(driver, first, 1);
    assert(wl_display_flush(display) >= 0);
    empty();
    wl_proxy_destroy(s1);
    wl_proxy_destroy(s2);
    wl_display_disconnect(display);
    rune_wayland_export_close(driver);
    close(peer);
    puts("Shared Wayland exporter, per-surface handles, late reply and dead-display teardown passed.");
    return 0;
}
