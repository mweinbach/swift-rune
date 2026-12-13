#if defined(__linux__) && !defined(__ANDROID__)
/* Detached X11 clipboard owner. XCB isolates a disconnected selection
   connection from GTK and the caller's display. Incoming conversions keep
   serving other clients, including both directions of ICCCM INCR. */
#include "selection_internal.h"
#include <errno.h>
#include <poll.h>
#include <xcb/xcbext.h>
#include <X11/extensions/xfixesproto.h>

#define TRANSFERS 8
#define ATOM_LIMIT 512
#define MAX_TARGETS (64u * 1024u)

typedef struct {
    xcb_window_t requestor;
    xcb_atom_t property, target;
    GBytes *data;
    size_t offset;
    gint64 expires;
    int primary;
} Transfer;

typedef struct {
    RuneSelection base;
    xcb_connection_t *conn;
    xcb_window_t window;
    xcb_atom_t kind[2], targets, timestamp, multiple, atom_pair, incr, time_prop, data_prop;
    xcb_atom_t manager, save_targets, save_prop;
    xcb_timestamp_t acquired[2];
    xcb_window_t last_owner;
    int fixes_event;
    uint32_t chunk;
    Transfer sends[TRANSFERS];
    GHashTable *atoms, *names;
    GQueue order;
} XBoard;

static int alive(RuneSelection *base) {
    XBoard *x = (XBoard *)base;
    return x->conn && !xcb_connection_has_error(x->conn);
}

static void cache(XBoard *x, xcb_atom_t atom, const char *name) {
    if (!atom || g_hash_table_contains(x->names, GUINT_TO_POINTER(atom))) return;
    while (g_queue_get_length(&x->order) >= ATOM_LIMIT) {
        gpointer key = g_queue_pop_head(&x->order);
        const char *old = g_hash_table_lookup(x->names, key);
        g_hash_table_remove(x->atoms, old);
        g_hash_table_remove(x->names, key);
    }
    char *copy = g_strdup(name);
    g_hash_table_insert(x->atoms, copy, GUINT_TO_POINTER(atom));
    g_hash_table_insert(x->names, GUINT_TO_POINTER(atom), copy);
    g_queue_push_tail(&x->order, GUINT_TO_POINTER(atom));
}

static xcb_atom_t intern(XBoard *x, const char *name) {
    xcb_atom_t atom = GPOINTER_TO_UINT(g_hash_table_lookup(x->atoms, name));
    if (atom) return atom;
    size_t length = strlen(name);
    if (!length || length > 1024) return XCB_NONE;
    xcb_intern_atom_reply_t *reply = xcb_intern_atom_reply(x->conn,
        xcb_intern_atom(x->conn, 0, (uint16_t)length, name), NULL);
    if (!reply) return XCB_NONE;
    atom = reply->atom;
    free(reply);
    cache(x, atom, name);
    return atom;
}

static const char *name_of(XBoard *x, xcb_atom_t atom) {
    const char *known = g_hash_table_lookup(x->names, GUINT_TO_POINTER(atom));
    if (known) return known;
    xcb_get_atom_name_reply_t *reply = xcb_get_atom_name_reply(x->conn,
        xcb_get_atom_name(x->conn, atom), NULL);
    if (!reply) return NULL;
    int length = xcb_get_atom_name_name_length(reply);
    const char *text = xcb_get_atom_name_name(reply);
    if (length > 0 && length <= 1024 && !memchr(text, 0, (size_t)length) &&
        g_utf8_validate(text, length, NULL)) {
        char *copy = g_strndup(text, (size_t)length);
        cache(x, atom, copy);
        g_free(copy);
    }
    free(reply);
    return g_hash_table_lookup(x->names, GUINT_TO_POINTER(atom));
}

static int metadata(const char *type) {
    static const char *reserved[] = {
        "TARGETS", "TIMESTAMP", "MULTIPLE", "SAVE_TARGETS", "DELETE",
        "INSERT_SELECTION", "INSERT_PROPERTY", "ATOM_PAIR"
    };
    for (size_t i = 0; i < G_N_ELEMENTS(reserved); ++i)
        if (!strcmp(type, reserved[i])) return 1;
    return 0;
}

static xcb_window_t owner(XBoard *x, xcb_atom_t selection) {
    xcb_get_selection_owner_reply_t *reply = xcb_get_selection_owner_reply(x->conn,
        xcb_get_selection_owner(x->conn, selection), NULL);
    xcb_window_t window = reply ? reply->owner : XCB_NONE;
    free(reply);
    return window;
}

static void stop_transfer(Transfer *send) {
    if (send->data) g_bytes_unref(send->data);
    *send = (Transfer){0};
}

static void cancel_sends(XBoard *x, int primary) {
    for (size_t i = 0; i < TRANSFERS; ++i)
        if (x->sends[i].primary == primary) stop_transfer(&x->sends[i]);
}

static int active_sends(XBoard *x) {
    gint64 now = g_get_monotonic_time();
    int count = 0;
    for (size_t i = 0; i < TRANSFERS; ++i) {
        Transfer *s = &x->sends[i];
        if (!s->data) continue;
        if (s->expires <= now) stop_transfer(s);
        else ++count;
    }
    return count;
}

static void send_next(XBoard *x, const xcb_property_notify_event_t *event) {
    for (size_t i = 0; i < TRANSFERS; ++i) {
        Transfer *s = &x->sends[i];
        if (!s->data || s->property != event->atom || s->requestor != event->window) continue;
        size_t length;
        const uint8_t *bytes = g_bytes_get_data(s->data, &length);
        uint32_t count = MIN(length - s->offset, x->chunk);
        xcb_change_property(x->conn, XCB_PROP_MODE_REPLACE, s->requestor,
                            s->property, s->target, 8, count, bytes + s->offset);
        s->offset += count;
        s->expires = g_get_monotonic_time() + RUNE_TRANSFER_TIMEOUT;
        if (!count) stop_transfer(s);
        xcb_flush(x->conn);
        return;
    }
}

static uint32_t target_atoms(XBoard *x, int primary, int save, xcb_atom_t *atoms) {
    uint32_t count = 0;
    if (!save) {
        atoms[count++] = x->targets;
        atoms[count++] = x->timestamp;
        atoms[count++] = x->multiple;
        atoms[count++] = x->save_targets;
    }
    RuneMimeData *names = rune_mime_create();
    if (!names) return count;
    rune_selection_targets(names, x->base.owned[primary], x->base.secret[primary]);
    for (size_t i = 0; i < names->count; ++i) {
        const char *type = names->entries[i].type;
        if (metadata(type) || (save && !strcmp(type, RUNE_PASSWORD_HINT))) continue;
        xcb_atom_t a = intern(x, type);
        if (a) atoms[count++] = a;
    }
    rune_mime_free(names);
    return count;
}

static int answer(XBoard *x, int primary, xcb_window_t requestor, xcb_atom_t target, xcb_atom_t prop) {
    if (!prop || !target || !x->base.owned[primary]) return 0;
    if (target == x->targets) {
        xcb_atom_t names[RUNE_CLIPBOARD_TYPES + 4];
        uint32_t count = target_atoms(x, primary, 0, names);
        xcb_change_property(x->conn, XCB_PROP_MODE_REPLACE, requestor, prop, XCB_ATOM_ATOM, 32, count, names);
        return 1;
    }
    if (target == x->timestamp) {
        xcb_change_property(x->conn, XCB_PROP_MODE_REPLACE, requestor, prop, XCB_ATOM_INTEGER, 32, 1,
                            &x->acquired[primary]);
        return 1;
    }
    const char *type = name_of(x, target);
    if (!type || metadata(type)) return 0;
    GBytes *data = rune_selection_bytes(x->base.owned[primary], x->base.secret[primary], type);
    if (!data) return 0;
    size_t length;
    const void *bytes = g_bytes_get_data(data, &length);
    if (length <= x->chunk) {
        xcb_change_property(x->conn, XCB_PROP_MODE_REPLACE, requestor, prop, target, 8, (uint32_t)length, bytes);
        g_bytes_unref(data);
        return 1;
    }
    active_sends(x);
    Transfer *free_slot = NULL;
    for (size_t i = 0; i < TRANSFERS; ++i) {
        if (!x->sends[i].data) free_slot = &x->sends[i];
        else if (x->sends[i].requestor == requestor && x->sends[i].property == prop) {
            g_bytes_unref(data);
            return 0;
        }
    }
    if (!free_slot) { g_bytes_unref(data); return 0; }
    uint32_t mask = XCB_EVENT_MASK_PROPERTY_CHANGE, hint = (uint32_t)length;
    xcb_change_window_attributes(x->conn, requestor, XCB_CW_EVENT_MASK, &mask);
    xcb_change_property(x->conn, XCB_PROP_MODE_REPLACE, requestor, prop, x->incr, 32, 1, &hint);
    *free_slot = (Transfer){requestor, prop, target, data, 0, g_get_monotonic_time() + RUNE_TRANSFER_TIMEOUT, primary};
    return 1;
}

static int multiple(XBoard *x, int primary, xcb_window_t requestor, xcb_atom_t prop) {
    if (!prop) return 0;
    xcb_get_property_reply_t *reply = xcb_get_property_reply(x->conn,
        xcb_get_property(x->conn, 0, requestor, prop, XCB_ATOM_ANY, 0, 1024), NULL);
    if (!reply || reply->format != 32 || reply->bytes_after || reply->value_len % 2) {
        free(reply);
        return 0;
    }
    xcb_atom_t *pairs = xcb_get_property_value(reply);
    for (uint32_t i = 0; i < reply->value_len; i += 2)
        if (pairs[i + 1] == prop || !answer(x, primary, requestor, pairs[i], pairs[i + 1])) pairs[i + 1] = XCB_NONE;
    xcb_change_property(x->conn, XCB_PROP_MODE_REPLACE, requestor, prop, x->atom_pair, 32, reply->value_len, pairs);
    free(reply);
    return 1;
}

static void request(XBoard *x, const xcb_selection_request_event_t *req) {
    int primary = req->selection == XCB_ATOM_PRIMARY;
    xcb_atom_t prop = req->property ? req->property : req->target;
    int valid = req->owner == x->window && req->selection == x->kind[primary] && x->base.owned[primary];
    int ok = valid && (req->target == x->multiple ? multiple(x, primary, req->requestor, req->property)
                           : answer(x, primary, req->requestor, req->target, prop));
    /* xcb_send_event copies a full 32-byte event, while selection_notify is 24 bytes. */
    union { xcb_selection_notify_event_t notify; char bytes[32]; } event = {0};
    event.notify = (xcb_selection_notify_event_t){
        .response_type = XCB_SELECTION_NOTIFY, .time = req->time,
        .requestor = req->requestor, .selection = req->selection,
        .target = req->target, .property = ok ? prop : XCB_NONE
    };
    xcb_send_event(x->conn, 0, req->requestor, XCB_EVENT_MASK_NO_EVENT, event.bytes);
    xcb_flush(x->conn);
}

static void handle(XBoard *x, xcb_generic_event_t *event) {
    int kind = event->response_type & 0x7f;
    if (kind == XCB_SELECTION_REQUEST) {
        request(x, (void *)event);
    } else if (kind == XCB_PROPERTY_NOTIFY) {
        xcb_property_notify_event_t *prop = (void *)event;
        if (prop->state == XCB_PROPERTY_DELETE) send_next(x, prop);
    } else if (kind == XCB_SELECTION_CLEAR) {
        xcb_selection_clear_event_t *clear = (void *)event;
        int primary = clear->selection == XCB_ATOM_PRIMARY;
        if (clear->selection == x->kind[primary] && clear->owner == x->window &&
            owner(x, clear->selection) != x->window) {
            rune_selection_lost(&x->base, primary);
        }
    } else if (x->fixes_event && kind == x->fixes_event) {
        xXFixesSelectionNotifyEvent *change = (void *)event;
        if (change->selection == x->kind[0]) {
            x->last_owner = change->owner;
            if (change->owner != x->window) rune_selection_changed(&x->base, 0);
        }
    }
}

static int pump(RuneSelection *base) {
    XBoard *x = (XBoard *)base;
    xcb_generic_event_t *event;
    for (int count = 0; count < 1024 && (event = xcb_poll_for_event(x->conn)); ++count) {
        handle(x, event);
        free(event);
    }
    if (!x->fixes_event) {
        xcb_window_t current = owner(x, x->kind[0]);
        if (current != x->last_owner) {
            x->last_owner = current;
            rune_selection_changed(base, 0);
        }
    }
    return active_sends(x);
}

static xcb_generic_event_t *next_event(XBoard *x, gint64 deadline) {
    struct pollfd fd = {xcb_get_file_descriptor(x->conn), POLLIN, 0};
    while (alive(&x->base)) {
        gint64 remaining = deadline - g_get_monotonic_time();
        if (remaining <= 0) return NULL;
        xcb_generic_event_t *event = xcb_poll_for_event(x->conn);
        if (event) return event;
        int ready = poll(&fd, 1, (int)((remaining + 999) / 1000));
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0 || !(fd.revents & POLLIN)) return NULL;
    }
    return NULL;
}

static xcb_timestamp_t server_time(XBoard *x) {
    xcb_change_property(x->conn, XCB_PROP_MODE_REPLACE, x->window, x->time_prop, XCB_ATOM_STRING, 8, 0, NULL);
    xcb_flush(x->conn);
    gint64 limit = g_get_monotonic_time() + 100 * G_TIME_SPAN_MILLISECOND;
    xcb_generic_event_t *event;
    while ((event = next_event(x, limit))) {
        xcb_property_notify_event_t *prop = (void *)event;
        if ((event->response_type & 0x7f) == XCB_PROPERTY_NOTIFY &&
            prop->window == x->window && prop->atom == x->time_prop) {
            xcb_timestamp_t time = prop->time;
            free(event);
            return time;
        }
        handle(x, event);
        free(event);
    }
    return XCB_CURRENT_TIME;
}

static int assign(RuneSelection *base, int primary, const RuneMimeData *offer, int secret) {
    XBoard *x = (XBoard *)base;
    xcb_timestamp_t time = server_time(x);
    xcb_set_selection_owner(x->conn, x->window, x->kind[primary], time);
    if (owner(x, x->kind[primary]) != x->window) return 0;
    cancel_sends(x, primary);
    x->acquired[primary] = time;
    if (!primary) x->last_owner = x->window;
    return 1;
}

static int clear_selection(RuneSelection *base, int primary) {
    XBoard *x = (XBoard *)base;
    /* A timed wipe never clears another process's replacement between the
       final owner comparison and the SetSelectionOwner request. */
    xcb_grab_server(x->conn);
    int ours = owner(x, x->kind[primary]) == x->window;
    if (ours || !base->owned[primary]) xcb_set_selection_owner(x->conn, XCB_NONE, x->kind[primary], XCB_CURRENT_TIME);
    xcb_ungrab_server(x->conn);
    xcb_flush(x->conn);
    cancel_sends(x, primary);
    return ours || !base->owned[primary];
}

static GBytes *convert(XBoard *x, int primary, xcb_atom_t target, uint32_t limit, gint64 deadline) {
    if (!target || !owner(x, x->kind[primary])) return NULL;
    xcb_delete_property(x->conn, x->window, x->data_prop);
    xcb_convert_selection(x->conn, x->window, x->kind[primary], target, x->data_prop, XCB_CURRENT_TIME);
    xcb_flush(x->conn);
    GByteArray *chunks = NULL;
    xcb_generic_event_t *event;
    while ((event = next_event(x, deadline))) {
        int type = event->response_type & 0x7f;
        xcb_selection_notify_event_t *notice = (void *)event;
        xcb_property_notify_event_t *prop = (void *)event;
        if (!chunks && type == XCB_SELECTION_NOTIFY && notice->requestor == x->window &&
            notice->selection == x->kind[primary] && notice->target == target) {
            if (notice->property != x->data_prop) { free(event); break; }
        } else if (!(chunks && type == XCB_PROPERTY_NOTIFY && prop->window == x->window &&
                     prop->atom == x->data_prop && prop->state == XCB_PROPERTY_NEW_VALUE)) {
            handle(x, event);
            free(event);
            continue;
        }
        free(event);
        uint32_t remaining = limit - (chunks ? chunks->len : 0);
        xcb_get_property_reply_t *reply = xcb_get_property_reply(x->conn,
            xcb_get_property(x->conn, 1, x->window, x->data_prop, XCB_ATOM_ANY, 0, remaining / 4 + 1), NULL);
        if (!reply || reply->bytes_after || reply->type == XCB_NONE) { free(reply); break; }
        if (!chunks && reply->type == x->incr) {
            chunks = g_byte_array_new();
            free(reply);
            xcb_flush(x->conn);
            continue;
        }
        size_t length = (size_t)xcb_get_property_value_length(reply);
        if (length > remaining || (target == x->targets && (reply->format != 32 || reply->type != XCB_ATOM_ATOM))) {
            free(reply);
            break;
        }
        uint8_t *bytes = xcb_get_property_value(reply);
        if (!chunks) {
            GBytes *result = g_bytes_new(bytes, length);
            free(reply);
            return result;
        }
        if (length) g_byte_array_append(chunks, bytes, (guint)length);
        free(reply);
        if (!length) return g_byte_array_free_to_bytes(chunks);
        xcb_flush(x->conn);
    }
    if (chunks) g_byte_array_unref(chunks);
    xcb_delete_property(x->conn, x->window, x->data_prop);
    xcb_flush(x->conn);
    return NULL;
}

static void targets(RuneSelection *base, int primary, RuneMimeData *out) {
    XBoard *x = (XBoard *)base;
    GBytes *list = convert(x, primary, x->targets, MAX_TARGETS, g_get_monotonic_time() + RUNE_TRANSFER_TIMEOUT);
    if (!list) return;
    size_t length;
    const uint8_t *bytes = g_bytes_get_data(list, &length);
    for (size_t i = 0; i + 4 <= length && i < 4u * RUNE_CLIPBOARD_TYPES; i += 4) {
        xcb_atom_t atom;
        memcpy(&atom, bytes + i, sizeof(atom));
        const char *name = name_of(x, atom);
        if (name && !metadata(name) && !rune_mime_find(out, name)) rune_mime_add(out, name, NULL, 0);
    }
    g_bytes_unref(list);
}

static GBytes *read_target(RuneSelection *base, int primary, const char *name, size_t limit, gint64 deadline) {
    XBoard *x = (XBoard *)base;
    return convert(x, primary, intern(x, name), (uint32_t)limit, deadline);
}

static void close_selection(RuneSelection *base) {
    XBoard *x = (XBoard *)base;
    if (alive(base) && base->owned[0] && !base->secret[0] &&
        owner(x, x->kind[0]) == x->window && owner(x, x->manager)) {
        xcb_atom_t list[RUNE_CLIPBOARD_TYPES + 4];
        uint32_t count = target_atoms(x, 0, 1, list);
        xcb_change_property(x->conn, XCB_PROP_MODE_REPLACE, x->window, x->save_prop, XCB_ATOM_ATOM, 32, count, list);
        xcb_convert_selection(x->conn, x->window, x->manager, x->save_targets, x->save_prop, XCB_CURRENT_TIME);
        xcb_flush(x->conn);
        gint64 deadline = g_get_monotonic_time() + 200 * G_TIME_SPAN_MILLISECOND;
        xcb_generic_event_t *event;
        while ((event = next_event(x, deadline))) {
            xcb_selection_notify_event_t *notify = (void *)event;
            int done = (event->response_type & 0x7f) == XCB_SELECTION_NOTIFY &&
                       notify->selection == x->manager && notify->requestor == x->window;
            handle(x, event);
            free(event);
            if (done) break;
        }
    }
    if (x->conn) xcb_disconnect(x->conn);
    cancel_sends(x, 0);
    cancel_sends(x, 1);
    g_hash_table_unref(x->atoms);
    g_hash_table_unref(x->names);
    g_queue_clear(&x->order);
}

static void subscribe_fixes(XBoard *x) {
    static xcb_extension_t fixes = {"XFIXES", 0};
    const xcb_query_extension_reply_t *ext = xcb_get_extension_data(x->conn, &fixes);
    if (!ext || !ext->present) return;
    xXFixesQueryVersionReq query = {.majorVersion = 5};
    struct iovec query_parts[3] = {{0}, {0}, {&query, sizeof(query)}};
    xcb_protocol_request_t probe = {1, &fixes, X_XFixesQueryVersion, 0};
    unsigned seq = xcb_send_request(x->conn, XCB_REQUEST_CHECKED, &query_parts[2], &probe);
    xXFixesQueryVersionReply *version = xcb_wait_for_reply(x->conn, seq, NULL);
    int supported = version && version->majorVersion >= 1;
    free(version);
    if (!supported) return;
    xXFixesSelectSelectionInputReq selection = {
        .window = x->window, .selection = x->kind[0],
        .eventMask = XFixesSetSelectionOwnerNotifyMask | XFixesSelectionWindowDestroyNotifyMask |
                     XFixesSelectionClientCloseNotifyMask
    };
    struct iovec parts[3] = {{0}, {0}, {&selection, sizeof(selection)}};
    xcb_protocol_request_t request = {1, &fixes, X_XFixesSelectSelectionInput, 1};
    xcb_void_cookie_t cookie = {xcb_send_request(x->conn, XCB_REQUEST_CHECKED, &parts[2], &request)};
    xcb_generic_error_t *error = xcb_request_check(x->conn, cookie);
    if (!error) x->fixes_event = ext->first_event + XFixesSelectionNotify;
    free(error);
}

RuneSelection *rune_xcb_selection_open(void) {
    static const struct RuneSelectionOps ops = {
        alive, pump, close_selection, assign, clear_selection, targets, read_target
    };
    XBoard *x = g_new0(XBoard, 1);
    x->base.ops = &ops;
    x->names = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, g_free);
    x->atoms = g_hash_table_new(g_str_hash, g_str_equal);
    int screen = 0;
    x->conn = xcb_connect(NULL, &screen);
    if (!alive(&x->base)) goto fail;
    xcb_screen_iterator_t screens = xcb_setup_roots_iterator(xcb_get_setup(x->conn));
    while (screen-- > 0 && screens.rem) xcb_screen_next(&screens);
    if (!screens.rem) goto fail;
    x->window = xcb_generate_id(x->conn);
    uint32_t mask = XCB_EVENT_MASK_PROPERTY_CHANGE;
    xcb_create_window(x->conn, 0, x->window, screens.data->root, 0, 0, 1, 1, 0,
                      XCB_WINDOW_CLASS_INPUT_ONLY, XCB_COPY_FROM_PARENT, XCB_CW_EVENT_MASK, &mask);
    x->kind[1] = XCB_ATOM_PRIMARY;
    x->kind[0] = intern(x, "CLIPBOARD");
    x->targets = intern(x, "TARGETS");
    x->timestamp = intern(x, "TIMESTAMP");
    x->multiple = intern(x, "MULTIPLE");
    x->atom_pair = intern(x, "ATOM_PAIR");
    x->incr = intern(x, "INCR");
    x->time_prop = intern(x, "RUNE_SELECTION_TIME");
    x->data_prop = intern(x, "RUNE_SELECTION_DATA");
    x->manager = intern(x, "CLIPBOARD_MANAGER");
    x->save_targets = intern(x, "SAVE_TARGETS");
    x->save_prop = intern(x, "RUNE_SAVE_TARGETS");
    if (!x->kind[0] || !x->targets || !x->incr || !x->data_prop || !x->time_prop) goto fail;
    x->last_owner = owner(x, x->kind[0]);
    x->chunk = CLAMP(xcb_get_maximum_request_length(x->conn), 4096u, 256u * 1024u);
    subscribe_fixes(x);
    return &x->base;
fail:
    rune_selection_close(&x->base);
    return NULL;
}
#endif
