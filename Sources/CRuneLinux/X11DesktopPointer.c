#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include <X11/extensions/XI2proto.h>
#include <xcb/xcb.h>
#include <xcb/xcbext.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/uio.h>

struct RuneDesktopMouseWatch {
    xcb_connection_t *connection;
    xcb_window_t root;
    int opcode, x, y;
    bool positioned;
    pthread_t reader;
    atomic_bool closing;
    void *context;
    RuneLinuxDesktopPointerSample sample;
};

// Xlib's I/O error handler can exit the entire application when a private
// connection goes away. Use XCB and the public XI2 wire definitions, as for
// SHAPE in LinuxNativeView.c. No shared connection or global error handler.
static xcb_extension_t input = {"XInputExtension", 0};

static unsigned request(xcb_connection_t *connection, uint8_t opcode, void *data, size_t size) {
    const xcb_protocol_request_t info = {1, &input, opcode, opcode == X_XISelectEvents};
    struct iovec parts[3] = {{0}, {0}, {data, size}};
    return xcb_send_request(connection, XCB_REQUEST_CHECKED, parts + 2, &info);
}

static bool select_events(RuneDesktopMouseWatch *watch) {
    xcb_connection_t *connection = watch->connection;
    const xcb_query_extension_reply_t *ext = xcb_get_extension_data(connection, &input);
    if (!ext || !ext->present) return false;
    watch->opcode = ext->major_opcode;
    // XI 2.1 and later deliver raw releases during an implicit button grab.
    // Older servers negotiate their supported minor version.
    xXIQueryVersionReq query = {.major_version = 2, .minor_version = 2};
    unsigned sequence = request(connection, X_XIQueryVersion, &query, sizeof query);
    if (!sequence) return false;
    xXIQueryVersionReply *version = xcb_wait_for_reply(connection, sequence, NULL);
    bool supported = version && version->major_version >= 2;
    free(version);
    if (!supported) return false;

    struct {
        xXISelectEventsReq select;
        xXIEventMask mask;
        uint8_t bits[4];
    } events = {
        .select = {.win = watch->root, .num_masks = 1},
        .mask = {.deviceid = XIAllMasterDevices, .mask_len = 1}
    };
    _Static_assert(sizeof events == sz_xXISelectEventsReq + 8, "XI2 event mask layout");
    XISetMask(events.bits, XI_RawMotion);
    XISetMask(events.bits, XI_RawButtonPress);
    XISetMask(events.bits, XI_RawButtonRelease);
    xcb_void_cookie_t selected = {request(connection, X_XISelectEvents, &events, sizeof events)};
    if (!selected.sequence) return false;
    xcb_generic_error_t *error = xcb_request_check(connection, selected);
    bool ok = !error && !xcb_connection_has_error(connection);
    free(error);
    return ok;
}

static void sample_position(RuneDesktopMouseWatch *watch) {
    xcb_connection_t *connection = watch->connection;
    xcb_query_pointer_reply_t *pos = xcb_query_pointer_reply(connection, xcb_query_pointer(connection, watch->root), NULL);
    watch->positioned = pos && pos->same_screen;
    if (watch->positioned) {
        watch->x = pos->root_x;
        watch->y = pos->root_y;
    }
    free(pos);
}

static void *desktop_pointer_reader(void *raw) {
    RuneDesktopMouseWatch *watch = raw;
    while (!atomic_load_explicit(&watch->closing, memory_order_acquire)) {
        xcb_generic_event_t *event = xcb_wait_for_event(watch->connection);
        if (!event) break;
        xXIRawEvent data;
        _Static_assert(sizeof data == 32, "XI2 raw event header");
        memcpy(&data, event, sizeof data);
        free(event);
        if ((data.type & 0x7f) != XCB_GE_GENERIC || data.extension != watch->opcode) continue;
        int kind = data.evtype == XI_RawMotion ? 0 : data.evtype == XI_RawButtonPress ? 1 :
                   data.evtype == XI_RawButtonRelease ? 2 : -1;
        if (kind < 0) continue;
        // Raw XI2 events don't contain root coordinates. Cache on motion so
        // back-to-back edges stay paired even if the server has moved on.
        if (kind == 0 || !watch->positioned) sample_position(watch);
        if (watch->positioned && !atomic_load_explicit(&watch->closing, memory_order_acquire))
            watch->sample(watch->context, watch->x, watch->y, kind, data.detail);
    }
    return NULL;
}

RuneDesktopMouseWatch *rune_linux_observe_desktop_pointer(void *context, RuneLinuxDesktopPointerSample sample) {
    if (!sample) return NULL;
    RuneDesktopMouseWatch *watch = calloc(1, sizeof *watch);
    if (!watch) return NULL;
    watch->context = context;
    watch->sample = sample;
    atomic_init(&watch->closing, false);
    int screen = 0;
    watch->connection = xcb_connect(NULL, &screen);
    if (!watch->connection || xcb_connection_has_error(watch->connection)) goto fail;
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(watch->connection));
    for (int i = 0; i < screen && it.rem; ++i) xcb_screen_next(&it);
    if (!it.rem) goto fail;
    watch->root = it.data->root;
    if (!select_events(watch)) goto fail;
    sample_position(watch);
    if (xcb_connection_has_error(watch->connection)) goto fail;
    if (pthread_create(&watch->reader, NULL, desktop_pointer_reader, watch)) goto fail;
    return watch;
fail:
    if (watch->connection) xcb_disconnect(watch->connection);
    free(watch);
    return NULL;
}

void rune_linux_unobserve_desktop_pointer(RuneDesktopMouseWatch *watch) {
    if (!watch) return;
    atomic_store_explicit(&watch->closing, true, memory_order_release);
    // Interrupt both an idle reader and an in-flight QueryPointer. XCB owns
    // the descriptor until the reader exits and the connection is released.
    int fd = xcb_get_file_descriptor(watch->connection);
    if (fd >= 0) shutdown(fd, SHUT_RDWR);
    pthread_join(watch->reader, NULL);
    xcb_disconnect(watch->connection);
    free(watch);
}
#endif
