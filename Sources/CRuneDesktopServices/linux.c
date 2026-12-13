#if defined(__linux__) && !defined(__ANDROID__)
#include "wayland_clipboard.h"
#include "wayland_touch.h"
#include "wayland_drag.h"
#include "wayland_payload.h"
#include "GtkAccessibility.h"
#include "linux_host_call.h"
#include <gtk/gtk.h>
#include <gdk/gdkx.h>
#include <SDL.h>
#include <SDL_syswm.h>
#include <X11/XKBlib.h>
#include <X11/keysym.h>
#include <string.h>

/* GTK and the AT-SPI bridge share GLib's default context. Every toolkit
   callback stays on the SDL host thread, including clipboard expiry requests
   originating on a Swift timer. */
static GMutex service_lock;
static GThread *owner_thread;
static unsigned hosts;
static int window_device_ready;
static int initialized, available;
static GtkClipboard *board;
static GtkClipboard *primary;
static GBytes *primary_owned;
static struct RuneWaylandBoard *wayland;
static struct RuneWaylandBoard *overlay_board;
static void *overlay_display;
static int overlay_scope;
static struct RuneWaylandBoard *last_writer;

static void refresh_boards(void) {
    rune_wayland_board_pump(wayland);
    rune_wayland_board_pump(overlay_board);
}
static struct RuneWaylandBoard *input_board(void) {
    refresh_boards();
    if (overlay_scope && overlay_display) return overlay_board;
    if (!wayland || (!rune_wayland_board_focused(wayland) && rune_wayland_board_focused(overlay_board)))
        return overlay_board;
    return wayland;
}
static struct RuneWaylandBoard *selection_board(void) {
    struct RuneWaylandBoard *input = input_board();
    /* Old and new copies can coexist briefly while the other queue awaits
       cancellation. A later copy on this display always takes precedence. */
    if (rune_wayland_board_owns(last_writer)) return last_writer;
    return input;
}
void rune_desktop_linux_overlay_scope(int delta) {
    overlay_scope = MAX(0, overlay_scope + delta);
}
static void check_unfocused(void *state) {
    struct RuneWaylandBoard *input = input_board();
    *(int *)state = (input || (overlay_scope && overlay_display)) && !rune_wayland_board_can_write(input);
}
int rune_desktop_linux_focused_write(void) {
    g_mutex_lock(&service_lock);
    int direct = hosts && owner_thread == g_thread_self();
    g_mutex_unlock(&service_lock);
    return direct && rune_wayland_board_can_write(input_board());
}
int rune_desktop_linux_unfocused_clipboard(void) {
    int unfocused = 0;
    rune_desktop_linux_call_bounded(check_unfocused, &unfocused, RUNE_LINUX_CLIPBOARD_TIMEOUT_MS);
    return unfocused;
}
void rune_desktop_linux_overlay_connect(void *display) {
    if (!display || display == overlay_display) return;
    if (overlay_display) rune_desktop_linux_overlay_end();
    /* Cache an unavailable manager too. Never rebind for every show. */
    overlay_display = display;
    overlay_board = rune_wayland_board_open_overlay(display);
    rune_desktop_linux_connect(0);
}
void rune_desktop_linux_overlay_activation_watch(void *display, void *surface, int enabled) {
    if (display == overlay_display) rune_wayland_board_activation_watch(overlay_board, surface, enabled);
}
void *rune_desktop_linux_overlay_activation_input(void *display, void *surface, uint32_t *serial) {
    if (display != overlay_display) return NULL;
    return rune_wayland_board_activation_input(overlay_board, surface, serial);
}
void rune_desktop_linux_overlay_end(void) {
    if (!overlay_display) return;
    if (last_writer == overlay_board) last_writer = NULL;
    rune_wayland_board_close(overlay_board);
    overlay_board = NULL;
    overlay_display = NULL;
    overlay_scope = 0;
    rune_desktop_linux_disconnect();
}
int rune_desktop_linux_wheel_points(uint32_t window_id, float x, float y, float *px, float *py) {
    int phase = 0;
    float dx = 0, dy = 0;
    if (!px || !py || rune_wayland_board_wheel(wayland, window_id, x, y, &dx, &dy, &phase) != 1) return 0;
    *px = dx; *py = dy;
    return 1;
}
int rune_desktop_linux_wheel(uint32_t window_id, float x, float y, float *dx, float *dy, int *phase) {
    return rune_wayland_board_wheel(wayland, window_id, x, y, dx, dy, phase);
}
int rune_desktop_wayland_pointer_position(uint32_t window_id, double x, double y) {
    return rune_wayland_board_position(wayland, window_id, x, y);
}
int rune_desktop_wayland_pointer_grab(uint32_t window_id, int mode) {
    return rune_wayland_board_grab(wayland, window_id, mode);
}
int rune_desktop_wayland_relative_motion(uint32_t window_id, uint32_t wake_type, RuneWaylandRelativeSink sink) {
    return rune_wayland_board_motion(wayland, window_id, wake_type, sink);
}
int rune_desktop_linux_right_alt_is_altgr(uint32_t window_id) {
    if (wayland) return rune_wayland_board_altgr(wayland);
    SDL_Window *window = SDL_GetWindowFromID(window_id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_X11) return 0;
    Display *display = info.info.x11.display;
    XkbStateRec state;
    if (XkbGetState(display, XkbUseCoreKbd, &state) != Success) return 0;
    XkbDescPtr map = XkbGetMap(display, XkbAllClientInfoMask, XkbUseCoreKbd);
    if (!map) return 0;
    KeySym symbol = NoSymbol;
    if (XkbGetNames(display, XkbKeyNamesMask, map) == Success && map->names && map->names->keys) {
        for (int code = map->min_key_code; code <= map->max_key_code; ++code) {
            if (memcmp(map->names->keys[code].name, "RALT", XkbKeyNameLength) == 0) {
                unsigned consumed;
                XkbTranslateKeyCode(map, code, XkbBuildCoreState(0, state.group), &consumed, &symbol);
                break;
            }
        }
    }
    XkbFreeKeyboard(map, XkbAllComponentsMask, True);
    return symbol == XK_ISO_Level3_Shift || symbol == XK_ISO_Level5_Shift || symbol == XK_Mode_switch;
}
int rune_wayland_drag_context(uint32_t window_id, struct RuneWaylandDragContext *out) {
    return rune_wayland_board_drag_context(wayland, window_id, out);
}
int rune_wayland_payload_context(uint32_t window_id, struct RuneWaylandDragContext *out) {
    return rune_wayland_board_payload_context(wayland, window_id, out);
}
static RuneMimeData *owned;
static Window owned_window, last_window;
static gint64 revision = 1;
static guint32 last_selection_time;
static SDL_atomic_t sdl_revision;
static GQueue pending = G_QUEUE_INIT;

static Window xowner(void) {
    GdkDisplay *display = gtk_clipboard_get_display(board);
    return XGetSelectionOwner(GDK_DISPLAY_XDISPLAY(display),
                               gdk_x11_get_xatom_by_name_for_display(display, "CLIPBOARD"));
}
static void refresh_owner(void) {
    Window owner = xowner();
    if (owner != last_window) { last_window = owner; ++revision; }
}
static void owner_changed(GtkClipboard *clipboard, GdkEventOwnerChange *event, gpointer unused) {
    (void)clipboard; (void)unused;
    Window previous = last_window;
    refresh_owner();
    if (last_window == previous && (!owned || last_window != owned_window) &&
        event->selection_time != last_selection_time) ++revision;
    last_selection_time = event->selection_time;
}
static int SDLCALL watch_clipboard(void *unused, SDL_Event *event) {
    (void)unused;
    if (event->type == SDL_CLIPBOARDUPDATE) SDL_AtomicAdd(&sdl_revision, 1);
    return 1;
}
static void initialize(void) {
    if (initialized) return;
    initialized = 1;
    /* The clipboard and layer-shell host share the SDL seat. Selecting XWayland
       first here would hide the native layer-shell global on Wayland desktops. */
    const char *driver = SDL_GetCurrentVideoDriver();
    gdk_set_allowed_backends(driver && !strcmp(driver, "wayland") ? "wayland,x11" : "x11,wayland");
    /* AT-SPI may already be active through Rune. GTK installs emission
       hooks for GtkWidget signals during startup; register the class first. */
    gpointer widget_class = g_type_class_ref(GTK_TYPE_WIDGET);
    available = gtk_init_check(NULL, NULL);
    g_type_class_unref(widget_class);
    if (available) rune_ax_watch_gtk_toplevels();
    SDL_AddEventWatch(watch_clipboard, NULL);
    if (available && GDK_IS_X11_DISPLAY(gdk_display_get_default())) {
        board = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
        g_signal_connect(board, "owner-change", G_CALLBACK(owner_changed), NULL);
        refresh_owner();
    }
}

int rune_desktop_linux_has_host(void) {
    g_mutex_lock(&service_lock);
    int active = hosts != 0;
    g_mutex_unlock(&service_lock);
    return active;
}
int rune_desktop_linux_window_device_ready(void) {
    return g_atomic_int_get(&window_device_ready);
}
void rune_desktop_linux_connect(uint32_t window_id) {
    rune_wayland_watch_touch_window(window_id);
    if (window_id && !wayland) wayland = rune_wayland_board_open(window_id);
    g_mutex_lock(&service_lock);
    if (!hosts) owner_thread = g_thread_self();
    ++hosts;
    g_atomic_int_set(&window_device_ready, wayland != NULL || overlay_board != NULL);
    g_mutex_unlock(&service_lock);
}
static void dispatch_pending(void) {
    rune_host_dispatch_pending(&pending, &service_lock);
}
int rune_desktop_linux_overlay_pump(void) {
    if (!overlay_display) return 0;
    dispatch_pending();
    rune_wayland_board_pump(overlay_board);
    rune_wayland_board_serve_primary(overlay_board);
    return rune_wayland_board_owns(overlay_board) || rune_wayland_board_owns_primary(overlay_board);
}
void rune_desktop_linux_pump(void) {
    dispatch_pending();
    refresh_boards();
    rune_wayland_board_serve_primary(wayland);
    rune_wayland_board_serve_primary(overlay_board);
    if (available) for (int i = 0; i < 32 && g_main_context_iteration(NULL, FALSE); ++i) {}
}

/* GtkClipboard routes request_contents asynchronously on the display's event
   loop. This board never participates in regular clipboard revisions or secret
   expiry. SDL's Wayland window uses its own primary-selection device instead. */
static GtkClipboard *x11_primary(void) {
    const char *driver = SDL_GetCurrentVideoDriver();
    if (!driver || strcmp(driver, "x11")) return NULL;
    if (primary) return primary;
    initialize();
    if (!available) return NULL;
    GdkDisplay *display = gdk_display_get_default();
    if (!GDK_IS_X11_DISPLAY(display)) {
        const char *name = g_getenv("DISPLAY");
        display = name ? gdk_display_open(name) : NULL;
    }
    if (display && GDK_IS_X11_DISPLAY(display))
        primary = gtk_clipboard_get_for_display(display, GDK_SELECTION_PRIMARY);
    return primary;
}
static void primary_get(GtkClipboard *clipboard, GtkSelectionData *selection, guint index, gpointer data) {
    (void)clipboard;
    gsize size;
    const guchar *bytes = g_bytes_get_data(data, &size);
    if (index == 0) gtk_selection_data_set(selection, gtk_selection_data_get_target(selection), 8, bytes, (int)size);
    else gtk_selection_data_set_text(selection, (const char *)bytes, (int)size);
}
static void primary_lost(GtkClipboard *clipboard, gpointer data) {
    (void)clipboard;
    if (primary_owned == data) primary_owned = NULL;
    g_bytes_unref(data);
}
int rune_linux_primary_offer(void *context, RunePrimaryProvide provide, RuneMimeDispose cancelled) {
    return rune_wayland_board_offer_primary(input_board(), context, provide, cancelled);
}
void rune_linux_primary_write(const uint8_t *bytes, size_t count) {
    if (!bytes || !count || count > RUNE_CLIPBOARD_LIMIT) return;
    struct RuneWaylandBoard *input = input_board();
    if (input) { rune_wayland_board_write_primary(input, bytes, count); return; }
    if (!x11_primary()) return;
    static const GtkTargetEntry targets[] = {
        {"UTF8_STRING", 0, 0}, {RUNE_PLAIN, 0, 0}, {"text/plain", 0, 0},
        {"COMPOUND_TEXT", 0, 1}, {"TEXT", 0, 1}, {"STRING", 0, 1}
    };
    GBytes *value = g_bytes_new(bytes, count);
    if (gtk_clipboard_set_with_data(primary, targets, G_N_ELEMENTS(targets), primary_get, primary_lost, value))
        primary_owned = value;
    else g_bytes_unref(value);
}
struct XPrimaryRead { RunePrimaryReply reply; void *context; unsigned format; };
static GQueue primary_reads = G_QUEUE_INIT;
static guintptr primary_id;
static const char *const primary_formats[] = {"UTF8_STRING", RUNE_PLAIN, "text/plain"};
static void request_primary_format(void);
static void finish_primary(const uint8_t *bytes, size_t count) {
    struct XPrimaryRead *request = g_queue_pop_head(&primary_reads);
    ++primary_id;
    gboolean queued = !g_queue_is_empty(&primary_reads);
    request->reply(request->context, bytes, count);
    g_free(request);
    if (queued) request_primary_format();
}
static void primary_legacy_text(GtkClipboard *clipboard, const gchar *text, gpointer data) {
    (void)clipboard;
    if (GPOINTER_TO_SIZE(data) != primary_id) return;
    size_t count = text ? strlen(text) : 0;
    int usable = count > 0 && count <= RUNE_CLIPBOARD_LIMIT;
    finish_primary(usable ? (const uint8_t *)text : NULL, usable ? count : 0);
}
static void primary_text(GtkClipboard *clipboard, GtkSelectionData *selection, gpointer data) {
    (void)clipboard;
    if (GPOINTER_TO_SIZE(data) != primary_id) return;
    int length;
    const guchar *bytes = gtk_selection_data_get_data_with_length(selection, &length);
    if (length < 0) {
        struct XPrimaryRead *request = g_queue_peek_head(&primary_reads);
        ++request->format;
        request_primary_format();
        return;
    }
    int usable = bytes && length > 0 && (size_t)length <= RUNE_CLIPBOARD_LIMIT;
    finish_primary(usable ? bytes : NULL, usable ? (size_t)length : 0);
}
static void request_primary_format(void) {
    struct XPrimaryRead *request = g_queue_peek_head(&primary_reads);
    if (!request) return;
    gpointer id = GSIZE_TO_POINTER(primary_id);
    if (request->format < G_N_ELEMENTS(primary_formats)) {
        GdkAtom target = gdk_atom_intern_static_string(primary_formats[request->format]);
        gtk_clipboard_request_contents(primary, target, primary_text, id);
    } else {
        /* GTK can convert legacy X11 STRING/COMPOUND_TEXT owners to UTF-8. */
        gtk_clipboard_request_text(primary, primary_legacy_text, id);
    }
}
void rune_linux_primary_read(RunePrimaryReply reply, void *context) {
    if (!reply) return;
    struct RuneWaylandBoard *input = input_board();
    if (input) { rune_wayland_board_read_primary(input, reply, context); return; }
    if (!x11_primary()) { reply(context, NULL, 0); return; }
    struct XPrimaryRead *request = g_new(struct XPrimaryRead, 1);
    *request = (struct XPrimaryRead){reply, context, 0};
    g_queue_push_tail(&primary_reads, request);
    if (primary_reads.length == 1) request_primary_format();
}
struct XPrimaryFormatRead { RunePrimaryReply reply; void *context; };
static void primary_format_received(GtkClipboard *clipboard, GtkSelectionData *selection, gpointer data) {
    (void)clipboard;
    struct XPrimaryFormatRead *request = data;
    int length = 0;
    const guchar *bytes = selection ? gtk_selection_data_get_data_with_length(selection, &length) : NULL;
    int usable = bytes && length > 0 && (size_t)length <= RUNE_CLIPBOARD_LIMIT;
    request->reply(request->context, usable ? bytes : NULL, usable ? (size_t)length : 0);
    g_free(request);
}
void rune_linux_primary_read_format(const char *mime, RunePrimaryReply reply, void *context) {
    if (!reply) return;
    if (!mime || !*mime) { reply(context, NULL, 0); return; }
    struct RuneWaylandBoard *input = input_board();
    if (input) { rune_wayland_board_read_primary_format(input, mime, reply, context); return; }
    if (!x11_primary()) { reply(context, NULL, 0); return; }
    struct XPrimaryFormatRead *request = g_new(struct XPrimaryFormatRead, 1);
    *request = (struct XPrimaryFormatRead){reply, context};
    gtk_clipboard_request_contents(primary, gdk_atom_intern(mime, FALSE), primary_format_received, request);
}
void rune_desktop_linux_disconnect(void) {
    g_mutex_lock(&service_lock);
    if (hosts) --hosts;
    int last = !hosts;
    g_atomic_int_set(&window_device_ready, !last && (wayland != NULL || overlay_board != NULL));
    g_mutex_unlock(&service_lock);
    /* Requests accepted before the last window closed must finish. */
    dispatch_pending();
    if (last) {
        ++primary_id; /* A later GTK reply must never target a reopened host. */
        struct XPrimaryRead *request;
        while ((request = g_queue_pop_head(&primary_reads))) {
            request->reply(request->context, NULL, 0);
            g_free(request);
        }
        if (primary_owned) {
            GdkDisplay *display = gtk_clipboard_get_display(primary);
            gdk_x11_display_grab(display);
            if (gdk_selection_owner_get_for_display(display, GDK_SELECTION_PRIMARY))
                gtk_clipboard_clear(primary);
            gdk_x11_display_ungrab(display);
            gdk_display_flush(display);
        }
        rune_wayland_close_touch_windows();
        if (last_writer == wayland) last_writer = NULL;
        rune_wayland_board_close(wayland);
        wayland = NULL;
        if (board && owned) {
            if (rune_mime_find(owned, "x-kde-passwordManagerHint")) rune_clipboard_clear(revision);
            else if (xowner() == owned_window) gtk_clipboard_store(board);
        }
    }
}
static int on_gtk(void (*work)(void *), void *argument, int64_t timeout_ms) {
    g_mutex_lock(&service_lock);
    if (!owner_thread) owner_thread = g_thread_self();
    if (owner_thread == g_thread_self()) {
        g_mutex_unlock(&service_lock);
        work(argument);
        return 1;
    }
    if (!hosts) { g_mutex_unlock(&service_lock); return 0; }
    int result = rune_host_call_locked(&pending, &service_lock, work, argument, timeout_ms);
    g_mutex_unlock(&service_lock);
    return result;
}

int rune_desktop_linux_call(void (*work)(void *), void *context) {
    return work && on_gtk(work, context, -1);
}
int rune_desktop_linux_call_bounded(void (*work)(void *), void *context, uint32_t timeout_ms) {
    return work ? on_gtk(work, context, timeout_ms) : 0;
}

static void get_data(GtkClipboard *clipboard, GtkSelectionData *selection, guint index, gpointer data) {
    (void)clipboard;
    RuneMimeData *list = data;
    if (index >= list->count) return;
    struct RuneMimeEntry *entry = &list->entries[index];
    if (!strcmp(entry->type, RUNE_PLAIN)) {
        gtk_selection_data_set_text(selection, (const char *)entry->bytes, (int)entry->length);
    } else {
        gtk_selection_data_set(selection, gtk_selection_data_get_target(selection), 8,
                               entry->bytes, (int)entry->length);
    }
}
static void lost_selection(GtkClipboard *clipboard, gpointer data) {
    (void)clipboard;
    if (owned == data) { owned = NULL; owned_window = None; }
    rune_mime_free(data);
}
struct Write { const RuneMimeData *list; int concealed; int64_t revision; };
static void write_gtk(void *arg) {
    struct Write *write = arg;
    GtkTargetList *targets = gtk_target_list_new(NULL, 0);
    RuneMimeData *copy = rune_mime_create();
    if (!copy) goto done;
    for (size_t i = 0; i < write->list->count; ++i) {
        const struct RuneMimeEntry *e = &write->list->entries[i];
        if (!rune_mime_add(copy, e->type, e->bytes, e->length)) goto done;
        if (!strcmp(e->type, RUNE_PLAIN)) {
            gtk_target_list_add_text_targets(targets, (guint)i);
        } else {
            gtk_target_list_add(targets, gdk_atom_intern(e->type, FALSE), 0, (guint)i);
        }
    }
    if (write->concealed) {
        static const guint8 secret_hint[] = "secret";
        guint index = (guint)copy->count;
        if (!rune_mime_add(copy, "x-kde-passwordManagerHint", secret_hint, sizeof(secret_hint) - 1)) goto done;
        gtk_target_list_add(targets, gdk_atom_intern_static_string("x-kde-passwordManagerHint"), 0, index);
    }
    gint count = 0;
    GtkTargetEntry *entries = gtk_target_table_new_from_list(targets, &count);
    if (count && gtk_clipboard_set_with_data(board, entries, count, get_data, lost_selection, copy)) {
        owned = copy;
        copy = NULL;
        owned_window = last_window = xowner();
        write->revision = ++revision;
        if (!write->concealed) gtk_clipboard_set_can_store(board, NULL, 0);
    }
    gtk_target_table_free(entries, count);
done:
    rune_mime_free(copy);
    gtk_target_list_unref(targets);
}
static int sdl_seat(void) {
    const char *driver = SDL_GetCurrentVideoDriver();
    return driver && !strcmp(driver, "wayland");
}
static void write_clipboard(void *arg) {
    struct Write *write = arg;
    struct RuneWaylandBoard *input = input_board();
    if (input) {
        write->revision = rune_wayland_board_write(input, write->list, write->concealed);
        if (write->revision >= 0) last_writer = input;
        return;
    }
    if (overlay_scope && overlay_display) return;
    initialize();
    if (board) { write_gtk(write); return; }
    /* SDL2's Wayland seat offers plain text, without a concealed MIME type or
       an ownership token. Reject concealed writes before exposing the text. */
    const struct RuneMimeEntry *plain = rune_mime_find(write->list, RUNE_PLAIN);
    if (write->concealed || !sdl_seat() || !plain || SDL_SetClipboardText((const char *)plain->bytes)) return;
    write->revision = SDL_AtomicGet(&sdl_revision);
}
int64_t rune_clipboard_write(const RuneMimeData *list, int concealed) {
    if (!list) return -1;
    struct Write write = {list, concealed, -1};
    on_gtk(write_clipboard, &write, RUNE_LINUX_CLIPBOARD_TIMEOUT_MS);
    return write.revision;
}
static void read_gtk(void *result) {
    RuneMimeData *list = result;
    char *text = gtk_clipboard_wait_for_text(board);
    if (text) { rune_mime_add(list, RUNE_PLAIN, (uint8_t *)text, strlen(text)); g_free(text); }
    GdkAtom *targets = NULL;
    gint count = 0;
    if (!gtk_clipboard_wait_for_targets(board, &targets, &count)) return;
    for (int i = 0; i < count && list->count < RUNE_CLIPBOARD_TYPES; ++i) {
        char *type = gdk_atom_name(targets[i]);
        if (!type) continue;
        if ((strchr(type, '/') || !strcmp(type, RUNE_CONCEALED) || !strcmp(type, "x-kde-passwordManagerHint")) &&
            !g_str_has_prefix(type, "text/plain") && !rune_mime_find(list, type)) {
            GtkSelectionData *selection = gtk_clipboard_wait_for_contents(board, targets[i]);
            if (selection) {
                gint length = gtk_selection_data_get_length(selection);
                if (length >= 0) rune_mime_add(list, type, gtk_selection_data_get_data(selection), length);
                gtk_selection_data_free(selection);
            }
        }
        g_free(type);
    }
    g_free(targets);
}
static void read_clipboard(void *arg) {
    RuneMimeData *list = arg;
    struct RuneWaylandBoard *current = selection_board();
    if (current) { rune_wayland_board_read(current, list); return; }
    initialize();
    if (board) read_gtk(list);
    else if (sdl_seat()) {
        char *text = SDL_GetClipboardText();
        if (text) { rune_mime_add(list, RUNE_PLAIN, (const uint8_t *)text, strlen(text)); SDL_free(text); }
    }
}
RuneMimeData *rune_clipboard_read(void) {
    RuneMimeData *list = rune_mime_create();
    if (list && on_gtk(read_clipboard, list, RUNE_LINUX_CLIPBOARD_TIMEOUT_MS) < 0) {
        rune_mime_free(list);
        return NULL;
    }
    return list;
}
static void get_revision(void *out) {
    struct RuneWaylandBoard *current = selection_board();
    if (current) { *(int64_t *)out = rune_wayland_board_revision(current); return; }
    initialize();
    if (board) { refresh_owner(); *(int64_t *)out = revision; }
    else *(int64_t *)out = SDL_AtomicGet(&sdl_revision);
}
int64_t rune_clipboard_revision(void) {
    int64_t value = -1;
    on_gtk(get_revision, &value, RUNE_LINUX_CLIPBOARD_TIMEOUT_MS);
    return value;
}
struct Clear { int64_t expected; int cleared; };
static void clear_gtk(void *arg) {
    struct Clear *clear = arg;
    struct RuneWaylandBoard *current = selection_board();
    if (current) { clear->cleared = rune_wayland_board_clear(current, clear->expected); return; }
    initialize();
    if (!board) {
        clear->cleared = clear->expected < 0 && sdl_seat() && SDL_SetClipboardText("") == 0;
        return;
    }
    if (clear->expected < 0) {
        /* Clear foreign data by taking ownership. gtk_clipboard_clear alone
           only releases this process's previous selection. */
        gtk_clipboard_set_text(board, "", 0);
        gtk_clipboard_clear(board);
        clear->cleared = 1;
        return;
    }
    GdkDisplay *display = gtk_clipboard_get_display(board);
    gdk_x11_display_grab(display);
    refresh_owner();
    if (owned && last_window == owned_window && revision == clear->expected) {
        gtk_clipboard_clear(board);
        clear->cleared = 1;
        ++revision;
    }
    gdk_x11_display_ungrab(display);
    gdk_display_flush(display);
}
int rune_clipboard_clear(int64_t expected) {
    struct Clear clear = {expected, 0};
    on_gtk(clear_gtk, &clear, RUNE_LINUX_CLIPBOARD_TIMEOUT_MS);
    return clear.cleared;
}

int rune_desktop_open_url(const char *url) {
    return url && g_app_info_launch_default_for_uri(url, NULL, NULL);
}
struct PickerCall {
    RuneDesktopPicker *picker;
    int save, folders, multiple, result;
    const char *title, *directory, *filename;
    GCancellable *cancel;
};
static gboolean dismiss_picker(gpointer data) {
    GtkNativeDialog *dialog = GTK_NATIVE_DIALOG(data);
    if (gtk_native_dialog_get_visible(dialog)) gtk_native_dialog_hide(dialog);
    return G_SOURCE_REMOVE;
}
static void cancel_picker(GCancellable *cancel, gpointer data) {
    (void)cancel;
    /* Cancellation may come from outside the nested GTK event loop. */
    g_idle_add_full(G_PRIORITY_HIGH, dismiss_picker, g_object_ref(data), g_object_unref);
}
static void show_picker(void *arg) {
    struct PickerCall *call = arg;
    if (call->cancel && g_cancellable_is_cancelled(call->cancel)) { call->result = 0; return; }
    initialize();
    if (!available) return;
    GtkFileChooserAction action = call->folders ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER :
        (call->save ? GTK_FILE_CHOOSER_ACTION_SAVE : GTK_FILE_CHOOSER_ACTION_OPEN);
    GtkFileChooserNative *dialog = gtk_file_chooser_native_new(
        *call->title ? call->title : NULL, NULL, action, call->picker->confirm_label, NULL);
    GtkFileChooser *chooser = GTK_FILE_CHOOSER(dialog);
    gtk_file_chooser_set_select_multiple(chooser, call->multiple && !call->save && !call->folders);
    if (*call->directory) gtk_file_chooser_set_current_folder(chooser, call->directory);
    if (call->save) {
        gtk_file_chooser_set_do_overwrite_confirmation(chooser, TRUE);
        if (*call->filename) gtk_file_chooser_set_current_name(chooser, call->filename);
    }
    const RuneMimeData *filters = call->picker->filters;
    for (size_t i = 0; !call->folders && i < filters->count; ++i) {
        GtkFileFilter *filter = gtk_file_filter_new();
        gtk_file_filter_set_name(filter, filters->entries[i].type);
        const struct RuneMimeEntry *entry = filters->entries + i;
        if (entry->length && !entry->bytes[entry->length - 1]) {
            // Only rune_picker_filter_items accepts embedded NULs and validates every item.
            for (size_t offset = 0; offset < entry->length;) {
                uint8_t kind = entry->bytes[offset++];
                const char *value = (const char *)entry->bytes + offset;
                if (kind == 2) gtk_file_filter_add_mime_type(filter, value);
                else gtk_file_filter_add_pattern(filter, value);
                offset += strlen(value) + 1;
            }
        } else {
            char **patterns = g_strsplit((const char *)entry->bytes, ";", -1);
            for (char **p = patterns; *p; ++p) gtk_file_filter_add_pattern(filter, *p);
            g_strfreev(patterns);
        }
        g_object_set_data(G_OBJECT(filter), "rune-filter-index", GSIZE_TO_POINTER(i + 1));
        gtk_file_chooser_add_filter(chooser, filter);
    }
    call->result = 0;
    call->picker->selected_filter = 0;
    gulong cancellation = call->cancel
        ? g_cancellable_connect(call->cancel, G_CALLBACK(cancel_picker), dialog, NULL) : 0;
    gboolean accepted = gtk_native_dialog_run(GTK_NATIVE_DIALOG(dialog)) == GTK_RESPONSE_ACCEPT;
    if (cancellation) g_cancellable_disconnect(call->cancel, cancellation);
    if (accepted && (!call->cancel || !g_cancellable_is_cancelled(call->cancel))) {
        GtkFileFilter *chosen = gtk_file_chooser_get_filter(chooser);
        if (call->save && chosen)
            call->picker->selected_filter = GPOINTER_TO_SIZE(g_object_get_data(G_OBJECT(chosen), "rune-filter-index"));
        GSList *files = gtk_file_chooser_get_filenames(chooser);
        call->result = files ? 1 : -1;
        for (GSList *f = files; f; f = f->next) {
            if (!rune_picker_add_path(call->picker, (const char *)f->data)) call->result = -1;
        }
        g_slist_free_full(files, g_free);
    }
    g_object_unref(dialog);
}
int rune_picker_show(RuneDesktopPicker *picker, int save, int folders, int multiple,
                     const char *title, const char *directory, const char *filename) {
    return rune_picker_show_fallback(NULL, picker, save, folders, multiple, title, directory, filename);
}
int rune_picker_show_fallback(RunePortalPicker *job, RuneDesktopPicker *picker, int save, int folders,
                              int multiple, const char *title, const char *directory, const char *filename) {
    struct PickerCall call = {picker, save, folders, multiple, -1, title, directory, filename,
                              job ? job->cancel : NULL};
    if (picker) on_gtk(show_picker, &call, -1);
    return call.result;
}
#endif
