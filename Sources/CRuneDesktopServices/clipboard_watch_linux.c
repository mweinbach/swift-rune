#if defined(__linux__) && !defined(__ANDROID__)
#define _GNU_SOURCE
#include "clipboard_watch_linux.h"
#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <sys/eventfd.h>
#include <unistd.h>
#include <xcb/xcbext.h>
#include <X11/extensions/xfixesproto.h>

/* A private connection never drains a Rune or application display queue. Each
   session owns one public handle and one worker reference. The worker is
   interruptible by eventfd, including when a callback cancels its own guard. */
static GMutex active_lock;
static RuneClipboardWatch *active;
static uint64_t revision;

static void release(RuneClipboardWatch *watch) {
    if (!g_atomic_int_dec_and_test(&watch->references)) return;
    close(watch->stop_fd);
    g_cond_clear(&watch->ready);
    g_mutex_clear(&watch->lock);
    if (watch->selections) g_hash_table_unref(watch->selections);
    g_free(watch);
}

static void deactivate(RuneClipboardWatch *watch) {
    g_mutex_lock(&active_lock);
    if (active == watch) active = NULL;
    g_mutex_unlock(&active_lock);
}

int rune_clipboard_watch_revision(uint64_t *out) {
    g_mutex_lock(&active_lock);
    int ok = active != NULL;
    if (ok && out) *out = revision;
    g_mutex_unlock(&active_lock);
    return ok;
}

void rune_clipboard_watch_focused_selection(uint32_t seat, int has_offer) {
    RuneClipboardChanged changed = NULL;
    uint64_t session = 0, next = 0;
    g_mutex_lock(&active_lock);
    if (active && active->selections) {
        gpointer key = GUINT_TO_POINTER(seat);
        /* A fresh non-empty offer counts even if its MIME types are unchanged.
           Clearing an empty seat (e.g. a second focus-out) is a no-op. */
        if (has_offer || g_hash_table_remove(active->selections, key)) {
            if (has_offer) g_hash_table_add(active->selections, key);
            session = active->session;
            changed = active->changed;
            next = ++revision;
        }
    }
    g_mutex_unlock(&active_lock);
    if (changed) changed(session, next);
}

void rune_clipboard_watch_changed(RuneClipboardWatch *watch) {
    g_mutex_lock(&active_lock);
    gboolean live = active == watch;
    uint64_t next = live ? ++revision : 0;
    g_mutex_unlock(&active_lock);
    if (live) watch->changed(watch->session, next);
}

gboolean rune_clipboard_watch_listening(RuneClipboardWatch *watch, gboolean focused) {
    g_mutex_lock(&watch->lock);
    gboolean live = !g_atomic_int_get(&watch->stopped);
    if (live) {
        if (focused) watch->selections = g_hash_table_new(g_direct_hash, g_direct_equal);
        g_mutex_lock(&active_lock);
        active = watch;
        watch->initial_revision = ++revision;
        g_mutex_unlock(&active_lock);
        watch->state = focused ? FOCUSED : LISTENING;
        g_cond_signal(&watch->ready);
    }
    g_mutex_unlock(&watch->lock);
    return live;
}

/* XFixes 1 is sufficient. Use xcb's extension interface so a disconnected
   X server closes only this observer, without Xlib's fatal I/O handler or a
   new link-time dependency on libxcb-xfixes. */
static xcb_extension_t fixes = { "XFIXES", 0 };

static unsigned send_fixes(xcb_connection_t *conn, uint8_t opcode, int no_reply,
                           void *body, size_t length) {
    struct iovec parts[3] = { {0}, {0}, {body, length} };
    xcb_protocol_request_t request = {1, &fixes, opcode, no_reply};
    return xcb_send_request(conn, XCB_REQUEST_CHECKED, &parts[2], &request);
}

static void watch_x11(RuneClipboardWatch *watch, xcb_connection_t *conn, int screen) {
    const xcb_query_extension_reply_t *ext = xcb_get_extension_data(conn, &fixes);
    if (!ext || !ext->present) return;
    xXFixesQueryVersionReq query = { .majorVersion = 5 };
    unsigned seq = send_fixes(conn, X_XFixesQueryVersion, 0, &query, sizeof(query));
    xXFixesQueryVersionReply *version = xcb_wait_for_reply(conn, seq, NULL);
    gboolean supported = version && version->majorVersion >= 1;
    free(version);
    if (!supported) return;
    xcb_screen_iterator_t screens = xcb_setup_roots_iterator(xcb_get_setup(conn));
    while (screen-- > 0 && screens.rem) xcb_screen_next(&screens);
    if (!screens.rem) return;
    xcb_window_t window = xcb_generate_id(conn);
    xcb_create_window(conn, 0, window, screens.data->root, 0, 0, 1, 1, 0,
                      XCB_WINDOW_CLASS_INPUT_ONLY, XCB_COPY_FROM_PARENT, 0, NULL);
    xcb_intern_atom_reply_t *atom = xcb_intern_atom_reply(conn, xcb_intern_atom(conn, 0, 9, "CLIPBOARD"), NULL);
    if (!atom) return;
    xcb_atom_t clipboard = atom->atom;
    free(atom);
    xcb_get_selection_owner_reply_t *reply = xcb_get_selection_owner_reply(
        conn, xcb_get_selection_owner(conn, clipboard), NULL);
    if (!reply) return;
    gboolean had_owner = reply->owner != XCB_NONE;
    free(reply);
    xXFixesSelectSelectionInputReq select = {
        .window = window, .selection = clipboard,
        .eventMask = XFixesSetSelectionOwnerNotifyMask | XFixesSelectionWindowDestroyNotifyMask |
                     XFixesSelectionClientCloseNotifyMask
    };
    xcb_void_cookie_t selected = {
        send_fixes(conn, X_XFixesSelectSelectionInput, 1, &select, sizeof(select))
    };
    xcb_generic_error_t *error = xcb_request_check(conn, selected);
    if (error) { free(error); return; }
    if (xcb_connection_has_error(conn) || !rune_clipboard_watch_listening(watch, FALSE)) return;
    struct pollfd fds[] = {
        {watch->stop_fd, POLLIN, 0}, {xcb_get_file_descriptor(conn), POLLIN, 0}
    };
    while (!g_atomic_int_get(&watch->stopped)) {
        xcb_generic_event_t *event;
        while (!g_atomic_int_get(&watch->stopped) && (event = xcb_poll_for_event(conn))) {
            if ((event->response_type & 0x7f) == ext->first_event + XFixesSelectionNotify) {
                xXFixesSelectionNotifyEvent *change = (void *)event;
                if (change->selection == clipboard) {
                    gboolean has_owner = change->owner != XCB_NONE;
                    if (has_owner || had_owner) rune_clipboard_watch_changed(watch);
                    had_owner = has_owner;
                }
            }
            free(event);
        }
        if (xcb_connection_has_error(conn)) break;
        int n = poll(fds, 2, -1);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0 || fds[0].revents || !(fds[1].revents & POLLIN)) break;
    }
}

static gpointer worker(gpointer data) {
    RuneClipboardWatch *watch = data;
    gboolean wayland = getenv("WAYLAND_DISPLAY") && rune_clipboard_watch_wayland(watch);
    if (!wayland && !g_atomic_int_get(&watch->stopped) && getenv("DISPLAY")) {
        int screen = 0;
        xcb_connection_t *conn = xcb_connect(NULL, &screen);
        if (conn && !xcb_connection_has_error(conn)) watch_x11(watch, conn, screen);
        if (conn) xcb_disconnect(conn);
    }
    g_mutex_lock(&watch->lock);
    if (watch->state == STARTING) {
        watch->state = FAILED;
        g_cond_signal(&watch->ready);
    }
    /* The focused fallback uses the host's existing wl_data_device, so there
       is no worker to keep alive once the binding has been selected. */
    if (watch->state != FOCUSED) deactivate(watch);
    g_mutex_unlock(&watch->lock);
    release(watch);
    return NULL;
}

RuneClipboardWatch *rune_clipboard_watch_start(uint64_t session, RuneClipboardChanged changed,
                                                uint64_t *initial_revision) {
    if (!changed || !initial_revision || (!getenv("DISPLAY") && !getenv("WAYLAND_DISPLAY"))) return NULL;
    int fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    if (fd < 0) return NULL;
    RuneClipboardWatch *watch = g_new0(RuneClipboardWatch, 1);
    g_mutex_init(&watch->lock);
    g_cond_init(&watch->ready);
    watch->session = session;
    watch->changed = changed;
    watch->stop_fd = fd;
    watch->references = 2;
    GThread *thread = g_thread_try_new("rune-clip-watch", worker, watch, NULL);
    if (!thread) {
        release(watch);
        release(watch);
        return NULL;
    }
    g_thread_unref(thread);
    gint64 deadline = g_get_monotonic_time() + 2 * G_TIME_SPAN_SECOND;
    g_mutex_lock(&watch->lock);
    while (watch->state == STARTING && g_cond_wait_until(&watch->ready, &watch->lock, deadline)) {}
    gboolean ok = watch->state == LISTENING || watch->state == FOCUSED;
    if (ok) *initial_revision = watch->initial_revision;
    else g_atomic_int_set(&watch->stopped, TRUE);
    g_mutex_unlock(&watch->lock);
    if (!ok) { rune_clipboard_watch_stop(watch); return NULL; }
    return watch;
}

void rune_clipboard_watch_stop(RuneClipboardWatch *watch) {
    if (!watch) return;
    g_atomic_int_set(&watch->stopped, TRUE);
    deactivate(watch);
    uint64_t signal = 1;
    while (write(watch->stop_fd, &signal, sizeof(signal)) < 0 && errno == EINTR) {}
    release(watch);
}
#endif
