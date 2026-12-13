#if defined(__linux__) && !defined(__ANDROID__)
#define _GNU_SOURCE
#include "selection_internal.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/eventfd.h>
#include <unistd.h>
#include <wayland-client.h>

/* Detached transfer clients have no surface or input serial. Prefer the
   staging data-control protocol, then wlroots' version. The two protocols
   share the following operations. Interfaces are defined by wayland_primary. */
extern const struct wl_interface rune_ext_manager_interface, rune_ext_device_interface, rune_ext_source_interface;
extern const struct wl_interface rune_wlr_manager_interface, rune_wlr_device_interface, rune_wlr_source_interface;
enum { MAKE_SOURCE, GET_DEVICE, RELEASE_MANAGER };
enum { SET_SELECTION, RELEASE_DEVICE, SET_PRIMARY };
enum { OFFER_MIME, RELEASE_SOURCE };
enum { RECEIVE, RELEASE_OFFER };
enum { NEW_OFFER, SELECTION, FINISHED, PRIMARY_SELECTION };
enum { SEND, CANCELLED };

struct Control {
    RuneSelection base;
    struct wl_display *display;
    struct wl_registry *registry;
    uint32_t ext, wlr, wlr_version;
    struct wl_proxy *manager;
    const struct wl_interface *device_type, *source_type;
    GPtrArray *seats, *writers;
    GHashTable *offers;
    gboolean primary, failed;
};

struct Seat {
    struct Control *board;
    uint32_t name;
    struct wl_seat *seat;
    struct wl_proxy *device;
    struct wl_proxy *offer[2];
    struct wl_proxy *source[2];
};

struct Writer {
    GThread *thread;
    GBytes *bytes;
    int pipe, cancel, done;
};

static int milliseconds(gint64 deadline) {
    return (int)CLAMP((deadline - g_get_monotonic_time() + 999) / 1000, 0, G_MAXINT);
}

/* Never block servicing the compositor while an untrusted reader is
   stalled. Writers own a byte snapshot, so losing ownership can dispose
   the offer immediately, even in the middle of a large transfer. */
static gpointer write_pipe(gpointer data) {
    struct Writer *job = data;
    sigset_t signals;
    sigemptyset(&signals);
    sigaddset(&signals, SIGPIPE);
    pthread_sigmask(SIG_BLOCK, &signals, NULL);
    struct pollfd fds[] = {{job->cancel, POLLIN, 0}, {job->pipe, POLLOUT, 0}};
    gint64 end = g_get_monotonic_time() + 5 * G_TIME_SPAN_SECOND;
    gsize length;
    const guint8 *bytes = g_bytes_get_data(job->bytes, &length);
    gsize sent = 0;
    while (sent < length && g_get_monotonic_time() < end) {
        int n = poll(fds, 2, milliseconds(end));
        if (n < 0 && errno == EINTR) continue;
        if (n < 1 || fds[0].revents || fds[1].revents != POLLOUT) break;
        ssize_t size = write(job->pipe, bytes + sent, length - sent);
        if (size < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        if (size <= 0) break;
        sent += size;
    }
    close(job->pipe);
    g_atomic_int_set(&job->done, 1);
    return NULL;
}

static void close_writer(gpointer data) {
    struct Writer *job = data;
    if (job->thread) {
        if (!g_atomic_int_get(&job->done)) {
            eventfd_t stop = 1;
            while (eventfd_write(job->cancel, stop) < 0 && errno == EINTR) {}
        }
        g_thread_join(job->thread);
    } else close(job->pipe);
    if (job->cancel >= 0) close(job->cancel);
    g_bytes_unref(job->bytes);
    g_free(job);
}

static void reap_writers(struct Control *board) {
    for (guint i = board->writers->len; i > 0; --i) {
        struct Writer *job = g_ptr_array_index(board->writers, i - 1);
        if (g_atomic_int_get(&job->done)) g_ptr_array_remove_index_fast(board->writers, i - 1);
    }
}

static void send_to(struct Control *board, int primary, const char *name, int fd) {
    reap_writers(board);
    int flags = fcntl(fd, F_GETFL);
    if (board->writers->len >= 8 || flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
        close(fd);
        return;
    }
    GBytes *bytes = rune_selection_bytes(board->base.owned[primary], board->base.secret[primary], name);
    if (!bytes) { close(fd); return; }
    struct Writer *job = g_new0(struct Writer, 1);
    job->bytes = bytes;
    job->pipe = fd;
    job->cancel = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    if (job->cancel >= 0) job->thread = g_thread_try_new("rune-wl-clip", write_pipe, job, NULL);
    if (job->thread) g_ptr_array_add(board->writers, job);
    else close_writer(job);
}

static void release(struct wl_proxy *proxy, uint32_t request) {
    if (proxy) wl_proxy_marshal_flags(proxy, request, NULL, wl_proxy_get_version(proxy), WL_MARSHAL_FLAG_DESTROY);
}

static void release_offer(gpointer offer) { release(offer, RELEASE_OFFER); }
static void release_names(gpointer names) { rune_mime_free(names); }

static gboolean has_source(struct Control *board, int primary) {
    for (guint i = 0; i < board->seats->len; ++i) {
        struct Seat *seat = g_ptr_array_index(board->seats, i);
        if (seat->source[primary]) return TRUE;
    }
    return FALSE;
}

static void detach_source(struct Seat *seat, int primary) {
    if (!seat->source[primary]) return;
    release(seat->source[primary], RELEASE_SOURCE);
    seat->source[primary] = NULL;
    if (!has_source(seat->board, primary)) rune_selection_lost(&seat->board->base, primary);
}

/* An offer can remain attached to a different seat, or to its primary
   device, even after its first selection has been replaced. */
static void install_offer(struct Seat *seat, int primary, struct wl_proxy *offer) {
    struct Control *board = seat->board;
    struct wl_proxy *old = seat->offer[primary];
    if (old == offer) return;
    seat->offer[primary] = offer;
    if (!has_source(board, primary)) rune_selection_changed(&board->base, primary);
    if (!old) return;
    for (guint i = 0; i < board->seats->len; ++i) {
        struct Seat *other = g_ptr_array_index(board->seats, i);
        if (other->offer[0] == old || other->offer[1] == old) return;
    }
    g_hash_table_remove(board->offers, old);
}

static void end_device(struct Seat *seat) {
    for (int i = 0; i < 2; ++i) {
        detach_source(seat, i);
        install_offer(seat, i, NULL);
    }
    release(seat->device, RELEASE_DEVICE);
    seat->device = NULL;
}

static void release_seat(struct Seat *seat) {
    end_device(seat);
    if (wl_seat_get_version(seat->seat) >= WL_SEAT_RELEASE_SINCE_VERSION) wl_seat_release(seat->seat);
    else wl_seat_destroy(seat->seat);
    g_free(seat);
}

static int source_event(const void *impl, void *target, uint32_t opcode,
                        const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message;
    struct Seat *seat = wl_proxy_get_user_data(target);
    int index = target == seat->source[1];
    if (opcode == SEND) {
        if (target == seat->source[index]) send_to(seat->board, index, args[0].s, args[1].h);
        else close(args[1].h);
    } else if (opcode == CANCELLED && target == seat->source[index]) detach_source(seat, index);
    return 0;
}

static int mime_event(const void *impl, void *target, uint32_t opcode,
                      const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message;
    RuneMimeData *names = wl_proxy_get_user_data(target);
    if (opcode == 0 && !rune_mime_find(names, args[0].s)) rune_mime_add(names, args[0].s, NULL, 0);
    return 0;
}

static int device_event(const void *impl, void *target, uint32_t opcode,
                        const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message;
    struct Seat *seat = wl_proxy_get_user_data(target);
    struct Control *board = seat->board;
    switch (opcode) {
    case NEW_OFFER: {
        struct wl_proxy *offer = (void *)args[0].o;
        RuneMimeData *names = rune_mime_create();
        if (!names || wl_proxy_add_dispatcher(offer, mime_event, NULL, names) != 0) {
            rune_mime_free(names);
            release_offer(offer);
            board->failed = TRUE;
        } else g_hash_table_insert(board->offers, offer, names);
        break;
    }
    case SELECTION:
    case PRIMARY_SELECTION:
        install_offer(seat, opcode == PRIMARY_SELECTION, (void *)args[0].o);
        break;
    case FINISHED:
        end_device(seat);
        break;
    }
    return 0;
}

static void attach(struct Seat *seat) {
    struct Control *board = seat->board;
    seat->device = wl_proxy_marshal_flags(board->manager, GET_DEVICE, board->device_type,
        wl_proxy_get_version(board->manager), 0, NULL, seat->seat);
    if (!seat->device || wl_proxy_add_dispatcher(seat->device, device_event, NULL, seat) != 0)
        board->failed = TRUE;
}

static int ignore(const void *impl, void *target, uint32_t opcode,
                  const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)target; (void)opcode; (void)message; (void)args;
    return 0;
}

static void add_global(void *data, struct wl_registry *registry, uint32_t name,
                       const char *interface, uint32_t version) {
    struct Control *board = data;
    if (!strcmp(interface, rune_ext_manager_interface.name)) board->ext = name;
    else if (!strcmp(interface, rune_wlr_manager_interface.name)) {
        board->wlr = name;
        board->wlr_version = MIN(2u, version);
    } else if (!strcmp(interface, wl_seat_interface.name)) {
        struct wl_seat *native = wl_registry_bind(registry, name, &wl_seat_interface, MIN(version, 5u));
        if (!native) return;
        wl_proxy_add_dispatcher((struct wl_proxy *)native, ignore, NULL, NULL);
        struct Seat *seat = g_new0(struct Seat, 1);
        seat->board = board;
        seat->name = name;
        seat->seat = native;
        g_ptr_array_add(board->seats, seat);
        if (board->manager) attach(seat);
    }
}

static void remove_global(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    struct Control *board = data;
    if (board->ext == name) board->ext = 0;
    if (board->wlr == name) board->wlr = 0;
    for (guint i = 0; i < board->seats->len; ++i) {
        struct Seat *seat = g_ptr_array_index(board->seats, i);
        if (seat->name == name) {
            release_seat(seat);
            g_ptr_array_remove_index(board->seats, i);
            return;
        }
    }
}

static const struct wl_registry_listener globals = {add_global, remove_global};

static int alive(RuneSelection *selection) {
    struct Control *board = (struct Control *)selection;
    return !board->failed && !wl_display_get_error(board->display);
}

/* A private connection has a single reader. Flush, wait for data on either
   pipe, and drain compositor events without blocking a sync or a MIME read. */
static int step(struct Control *board, int fd, int wait_ms) {
    struct wl_display *display = board->display;
    if (wl_display_dispatch_pending(display) < 0 || board->failed) return -1;
    if (wl_display_prepare_read(display) != 0) return 1;
    struct pollfd fds[] = {{wl_display_get_fd(display), POLLIN, 0}, {fd, POLLIN, 0}};
    if (wl_display_flush(display) < 0) {
        if (errno == EAGAIN) fds[0].events |= POLLOUT;
        else { wl_display_cancel_read(display); return -1; }
    }
    int n = poll(fds, 2, wait_ms);
    if (n <= 0 || (fds[0].revents & (POLLHUP | POLLERR | POLLNVAL))) {
        int interrupted = n < 0 && errno == EINTR;
        wl_display_cancel_read(display);
        return interrupted ? 1 : n == 0 ? 0 : -1;
    }
    if (fds[0].revents & POLLIN) {
        if (wl_display_read_events(display) < 0 || wl_display_dispatch_pending(display) < 0) return -1;
    } else wl_display_cancel_read(display);
    return 1;
}

static void reached(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)callback; (void)serial;
    *(gboolean *)data = TRUE;
}
static const struct wl_callback_listener done = {reached};

static gboolean sync_control(struct Control *board) {
    gboolean arrived = FALSE;
    struct wl_callback *callback = wl_display_sync(board->display);
    if (!callback) return FALSE;
    wl_callback_add_listener(callback, &done, &arrived);
    gint64 deadline = g_get_monotonic_time() + RUNE_TRANSFER_TIMEOUT;
    while (!arrived && g_get_monotonic_time() < deadline) {
        if (step(board, -1, milliseconds(deadline)) <= 0) break;
    }
    wl_callback_destroy(callback);
    return arrived && alive(&board->base);
}

static int pump(RuneSelection *base) {
    struct Control *board = (struct Control *)base;
    reap_writers(board);
    for (int i = 0; i < 64; ++i) {
        int result = step(board, -1, 0);
        if (!result) break;
        if (result < 0) { board->failed = TRUE; break; }
    }
    return board->writers->len > 0;
}

static int flush(struct Control *board) {
    if (wl_display_flush(board->display) >= 0 || errno == EAGAIN) return 1;
    board->failed = TRUE;
    return 0;
}

static int write_selection(RuneSelection *base, int primary, const RuneMimeData *list, int secret) {
    struct Control *board = (struct Control *)base;
    if (primary && !board->primary) return 0;
    RuneMimeData *names = rune_mime_create();
    if (!names) return 0;
    rune_selection_targets(names, list, secret);
    int count = 0;
    for (guint i = 0; i < board->seats->len; ++i) {
        struct Seat *seat = g_ptr_array_index(board->seats, i);
        if (!seat->device) continue;
        struct wl_proxy *source = wl_proxy_marshal_flags(board->manager, MAKE_SOURCE,
            board->source_type, wl_proxy_get_version(board->manager), 0, NULL);
        if (!source) continue;
        if (wl_proxy_add_dispatcher(source, source_event, NULL, seat) != 0) {
            release(source, RELEASE_SOURCE);
            continue;
        }
        for (size_t j = 0; j < names->count; ++j) {
            wl_proxy_marshal_flags(source, OFFER_MIME, NULL, wl_proxy_get_version(source), 0, names->entries[j].type);
        }
        wl_proxy_marshal_flags(seat->device, primary ? SET_PRIMARY : SET_SELECTION,
            NULL, wl_proxy_get_version(seat->device), 0, source);
        release(seat->source[primary], RELEASE_SOURCE);
        seat->source[primary] = source;
        ++count;
    }
    rune_mime_free(names);
    return count && flush(board);
}

static int clear_selection(RuneSelection *base, int primary) {
    struct Control *board = (struct Control *)base;
    if (primary && !board->primary) return 0;
    int count = 0;
    for (guint i = 0; i < board->seats->len; ++i) {
        struct Seat *seat = g_ptr_array_index(board->seats, i);
        if (!seat->device) continue;
        wl_proxy_marshal_flags(seat->device, primary ? SET_PRIMARY : SET_SELECTION,
            NULL, wl_proxy_get_version(seat->device), 0, NULL);
        release(seat->source[primary], RELEASE_SOURCE);
        seat->source[primary] = NULL;
        install_offer(seat, primary, NULL);
        ++count;
    }
    return count && flush(board);
}

static struct wl_proxy *current(struct Control *board, int primary) {
    for (guint i = 0; i < board->seats->len; ++i) {
        struct Seat *seat = g_ptr_array_index(board->seats, i);
        if (seat->offer[primary]) return seat->offer[primary];
    }
    return NULL;
}

static void targets(RuneSelection *base, int primary, RuneMimeData *names) {
    struct Control *board = (struct Control *)base;
    struct wl_proxy *proxy = current(board, primary);
    if (!proxy) return;
    RuneMimeData *formats = g_hash_table_lookup(board->offers, proxy);
    if (formats) for (size_t i = 0; i < formats->count; ++i)
        rune_mime_add(names, formats->entries[i].type, NULL, 0);
}

static GBytes *receive(RuneSelection *base, int primary, const char *name, size_t max, gint64 end) {
    struct Control *board = (struct Control *)base;
    struct wl_proxy *offer = current(board, primary);
    if (!offer) return NULL;
    RuneMimeData *formats = g_hash_table_lookup(board->offers, offer);
    if (!formats || !rune_mime_find(formats, name)) return NULL;
    int fds[2];
    if (pipe2(fds, O_CLOEXEC) < 0) return NULL;
    if (fcntl(fds[0], F_SETFL, O_NONBLOCK)) { close(fds[0]); close(fds[1]); return NULL; }
    wl_proxy_marshal_flags(offer, RECEIVE, NULL, wl_proxy_get_version(offer), 0, name, fds[1]);
    close(fds[1]);
    GByteArray *bytes = g_byte_array_new();
    gboolean ok = FALSE;
    while (g_get_monotonic_time() < end) {
        guint8 part[16384];
        ssize_t n = read(fds[0], part, sizeof(part));
        if (n > 0) {
            if ((gsize)n > max - bytes->len) break;
            g_byte_array_append(bytes, part, (guint)n);
        } else if (!n) { ok = TRUE; break; }
        else if (errno != EINTR) {
            if (errno != EAGAIN || step(board, fds[0], milliseconds(end)) <= 0) break;
        }
    }
    close(fds[0]);
    if (ok) return g_byte_array_free_to_bytes(bytes);
    g_byte_array_unref(bytes);
    return NULL;
}

static void close_control(RuneSelection *base) {
    struct Control *board = (struct Control *)base;
    g_ptr_array_unref(board->writers);
    while (board->seats->len) {
        guint last = board->seats->len - 1;
        release_seat(g_ptr_array_index(board->seats, last));
        g_ptr_array_remove_index(board->seats, last);
    }
    g_ptr_array_unref(board->seats);
    g_hash_table_unref(board->offers);
    release(board->manager, RELEASE_MANAGER);
    if (board->registry) wl_registry_destroy(board->registry);
    wl_display_flush(board->display);
    wl_display_disconnect(board->display);
}

static const struct RuneSelectionOps ops = {
    alive, pump, close_control, write_selection, clear_selection, targets, receive
};

RuneSelection *rune_control_selection_open(void) {
    struct wl_display *display = wl_display_connect(NULL);
    if (!display) return NULL;
    struct Control *board = g_new0(struct Control, 1);
    board->base.ops = &ops;
    board->display = display;
    board->writers = g_ptr_array_new_with_free_func(close_writer);
    board->seats = g_ptr_array_new();
    board->offers = g_hash_table_new_full(g_direct_hash, g_direct_equal, release_offer, release_names);
    board->registry = wl_display_get_registry(display);
    if (!board->registry || wl_registry_add_listener(board->registry, &globals, board) != 0 ||
        !sync_control(board)) goto fail;
    if (board->ext) {
        board->manager = wl_registry_bind(board->registry, board->ext, &rune_ext_manager_interface, 1);
        board->device_type = &rune_ext_device_interface;
        board->source_type = &rune_ext_source_interface;
        board->primary = TRUE;
    } else if (board->wlr) {
        board->manager = wl_registry_bind(board->registry, board->wlr, &rune_wlr_manager_interface, board->wlr_version);
        board->device_type = &rune_wlr_device_interface;
        board->source_type = &rune_wlr_source_interface;
        board->primary = board->wlr_version >= 2;
    }
    if (!board->manager) goto fail;
    for (guint i = 0; i < board->seats->len; ++i) attach(g_ptr_array_index(board->seats, i));
    if (!sync_control(board)) goto fail;
    return &board->base;
fail:
    rune_selection_close(&board->base);
    return NULL;
}
#endif
