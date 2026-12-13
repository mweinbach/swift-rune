#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include "LinuxEvdevKeys.h"
#include "LinuxXkbModifiers.h"
#include "WaylandPresentation.h"
#include "../CSDL2/shim.h"
#include <gtk/gtk.h>
#include <gdk/gdkx.h>
#include <gdk/gdkwayland.h>
#include <wayland-client.h>
#include <errno.h>
#include <EGL/egl.h>
#include <RuneLinuxGPUSelection.h>
#include <X11/extensions/XInput2.h>
#include <X11/extensions/shape.h>
#if __has_include(<X11/extensions/Xrandr.h>)
#include <X11/extensions/Xrandr.h>
#endif
#include <glib-unix.h>
#include <dlfcn.h>
#include <math.h>
#include <string.h>

/* gtk-layer-shell manages the custom wl_surface role and configure handshake
 * before GDK attaches a GL buffer. X11 installations do not require the library. */
struct LayerShell {
    void *library;
    gboolean (*supported)(void);
    void (*init)(GtkWindow *);
    void (*set_namespace)(GtkWindow *, const char *);
    void (*set_layer)(GtkWindow *, int);
    void (*set_zone)(GtkWindow *, int);
    void (*set_anchor)(GtkWindow *, int, gboolean);
    void (*set_margin)(GtkWindow *, int, int);
    void (*set_monitor)(GtkWindow *, GdkMonitor *);
    void (*set_keyboard)(GtkWindow *, int);
    guint (*version)(void);
    struct wl_proxy *(*get_surface)(GtkWindow *);
};
static struct LayerShell layer;
static gboolean load_layer(void) {
    if (layer.library) return layer.supported && layer.supported();
    layer.library = dlopen("libgtk-layer-shell.so.0", RTLD_LOCAL | RTLD_NOW);
    if (!layer.library) return FALSE;
#define LOAD(field, symbol) layer.field = dlsym(layer.library, "gtk_layer_" symbol)
    LOAD(init, "init_for_window"); LOAD(set_namespace, "set_namespace"); LOAD(set_layer, "set_layer");
    LOAD(set_zone, "set_exclusive_zone"); LOAD(set_anchor, "set_anchor"); LOAD(set_margin, "set_margin");
    LOAD(set_monitor, "set_monitor"); LOAD(set_keyboard, "set_keyboard_mode");
    LOAD(version, "get_protocol_version");
    LOAD(get_surface, "get_zwlr_layer_surface_v1");
    if (layer.init && layer.set_namespace && layer.set_layer && layer.set_zone && layer.set_anchor &&
        layer.set_margin && layer.set_monitor && layer.set_keyboard)
        LOAD(supported, "is_supported");
#undef LOAD
    return layer.supported && layer.supported();
}

struct RuneLinuxOverlay {
    int checked_display_gpu;
    GtkWidget *window, *area;
    GtkIMContext *ime;
    guint ime_mods;
    gboolean ime_allowed, composing;
    uint8_t keys[256];
    GdkDisplay *display;
    GdkMonitor *monitor;
    gulong geometry_signal, monitors_signal, removed_signal;
    RuneOverlayBackend backend;
    gboolean lock_configured;
    RuneOverlayDispatch dispatch;
    void *context;
    guint timer, gpu_timer, fade, watch;
    Display *motion_display;
    gint64 fade_start;
    double fade_length, opacity_from, opacity_to;
    int follow;
    gboolean mapped, all, closing, observe_regions, pointer_inside, drawing, left_on_release;
    gboolean dragging;
    int drag_x, drag_y, drag_px, drag_py;
    GdkEventSequence *touch;
    uint64_t contact_id;
    int level;
    cairo_region_t *input;
    GArray *x11_rects;
    /* Wayland zwp_idle_inhibit_manager_v1 / zwp_idle_inhibitor_v1 (`1f3a96306`). */
    struct OverlayGlobals *globals;
    struct OverlayScale *scale;
    struct wl_proxy *idle_inhibitor;
    int idle_inhibit_requested;
    /* Only these protocol objects cross the event-loop/watchdog boundary.
     * The watchdog drops the grab without making a GTK/GDK call. */
    GMutex keyboard_lock;
    struct wl_display *keyboard_display;
    struct wl_surface *keyboard_surface;
    struct wl_proxy *keyboard_layer, *shortcuts_inhibitor;
    int shortcuts_requested, keyboard_mode;
    /* Layer-shell layer (`WaylandLayer`, `ae992b12f`) and outside-press catcher (`1c21eea40`). */
    int layer_value;
    GSList *outside;
};

/* Minimal zwp_idle_inhibit_manager_v1 / zwp_idle_inhibitor_v1 protocol metadata
 * matching wayland-protocols unstable/idle-inhibit/idle-inhibit-unstable-v1.xml. */
static const struct wl_interface rune_idle_inhibitor_interface;
static const struct wl_interface *rune_idle_inhibit_types[] = {
    &rune_idle_inhibitor_interface,
    &wl_surface_interface,
};
static const struct wl_message rune_idle_inhibit_manager_requests[] = {
    { "destroy", "", rune_idle_inhibit_types + 0 },
    { "create_inhibitor", "no", rune_idle_inhibit_types + 0 },
};
static const struct wl_interface rune_idle_inhibit_manager_interface = {
    "zwp_idle_inhibit_manager_v1", 1,
    2, rune_idle_inhibit_manager_requests,
    0, NULL,
};
static const struct wl_message rune_idle_inhibitor_requests[] = {
    { "destroy", "", rune_idle_inhibit_types + 0 },
};
static const struct wl_interface rune_idle_inhibitor_interface = {
    "zwp_idle_inhibitor_v1", 1,
    1, rune_idle_inhibitor_requests,
    0, NULL,
};

enum { RUNE_IDLE_MGR_DESTROY = 0, RUNE_IDLE_MGR_CREATE_INHIBITOR = 1 };
enum { RUNE_IDLE_INHIBITOR_DESTROY = 0 };

/* keyboard-shortcuts-inhibit-unstable-v1. The active/inactive events are
 * advisory. Keep the inhibitor alive until the request or surface ends. */
static const struct wl_interface shortcuts_inhibitor_interface;
static const struct wl_interface *shortcuts_types[] = {
    &shortcuts_inhibitor_interface, &wl_surface_interface, &wl_seat_interface
};
static const struct wl_message shortcuts_manager_requests[] = {
    { "destroy", "", NULL }, { "inhibit_shortcuts", "noo", shortcuts_types }
};
static const struct wl_interface shortcuts_manager_interface = {
    "zwp_keyboard_shortcuts_inhibit_manager_v1", 1, 2, shortcuts_manager_requests, 0, NULL
};
static const struct wl_message shortcuts_requests[] = { { "destroy", "", NULL } };
static const struct wl_message shortcuts_events[] = { { "active", "", NULL }, { "inactive", "", NULL } };
static const struct wl_interface shortcuts_inhibitor_interface = {
    "zwp_keyboard_shortcuts_inhibitor_v1", 1, 1, shortcuts_requests, 2, shortcuts_events
};
static void shortcuts_event(void *data, struct wl_proxy *proxy) { (void)data; (void)proxy; }
static void (*shortcuts_listener[])(void) = {
    (void (*)(void))shortcuts_event, (void (*)(void))shortcuts_event
};

static void shortcuts_drop_locked(RuneLinuxOverlay *s) {
    if (!s->shortcuts_inhibitor) return;
    wl_proxy_marshal_flags(s->shortcuts_inhibitor, 0, NULL, 1, WL_MARSHAL_FLAG_DESTROY);
    s->shortcuts_inhibitor = NULL;
}

static void forget_keyboard(RuneLinuxOverlay *s) {
    g_mutex_lock(&s->keyboard_lock);
    s->keyboard_layer = NULL;
    s->keyboard_surface = NULL;
    s->keyboard_display = NULL;
    shortcuts_drop_locked(s);
    g_mutex_unlock(&s->keyboard_lock);
}

static void idle_destroy_inhibitor(RuneLinuxOverlay *s) {
    if (!s->idle_inhibitor) return;
    wl_proxy_marshal_flags(s->idle_inhibitor, RUNE_IDLE_INHIBITOR_DESTROY, NULL,
                           wl_proxy_get_version(s->idle_inhibitor), WL_MARSHAL_FLAG_DESTROY);
    s->idle_inhibitor = NULL;
}

// GDK can keep a connection across many layer lifetimes. Invalidate the
// generation when its owner closes, not when an individual panel hides.
struct OverlayConnection {
    struct wl_display *display;
    uint64_t generation;
};

static void overlay_connection_closed(GdkDisplay *display, gboolean failed, gpointer data) {
    (void)display;
    (void)failed;
    struct OverlayConnection *connection = data;
    if (rune_linux_wayland_display_matches(connection->display, connection->generation))
        rune_linux_wayland_mark_display_dead(connection->display);
}

static struct wl_display *overlay_connection(GdkDisplay *display) {
    if (!display || gdk_display_is_closed(display)) return NULL;
    const char *key = "rune-wayland-display-generation";
    struct OverlayConnection *connection = g_object_get_data(G_OBJECT(display), key);
    if (!connection) {
        struct wl_display *native = gdk_wayland_display_get_wl_display(display);
        uint64_t generation = rune_linux_wayland_bind_display(native);
        if (!generation) return NULL;
        connection = g_new(struct OverlayConnection, 1);
        *connection = (struct OverlayConnection){ native, generation };
        g_object_set_data_full(G_OBJECT(display), key, connection, g_free);
        g_signal_connect(display, "closed", G_CALLBACK(overlay_connection_closed), connection);
    }
    return rune_linux_wayland_display_matches(connection->display, connection->generation)
        ? connection->display : NULL;
}

#include "WaylandOverlayGlobals.inc"
#include "WaylandOverlayScale.inc"

/* GDK and SDL keep independent TLS caches. Clear both before returning from
 * the GTK context to a regular SDL window on the same event-loop thread. */
static void clear_gl_context(void) {
    if (!gdk_gl_context_get_current()) return;
    gdk_gl_context_clear_current();
    SDL_GL_MakeCurrent(NULL, NULL);
}
static guint host_count;
static GList *shown_x11;
/* Preserve recency among peers while keeping higher Rune overlay levels above them. */
static void restack(RuneLinuxOverlay *s) {
    if (!s->mapped || !GDK_IS_X11_DISPLAY(s->display)) return;
    shown_x11 = g_list_remove(shown_x11, s);
    shown_x11 = g_list_append(shown_x11, s);
    for (int level = 25; level <= 27; level++) {
        for (GList *link = shown_x11; link; link = link->next) {
            RuneLinuxOverlay *other = link->data;
            if (other->display == s->display && other->level == level)
                gdk_window_raise(gtk_widget_get_window(other->window));
        }
    }
}
void rune_overlay_level(RuneLinuxOverlay *s, int level) {
    if (s->level == level) return;
    s->level = level;
    restack(s);
}
static char error_message[384];
static const char *fail(const char *message) {
    g_strlcpy(error_message, message, sizeof error_message);
    return error_message;
}
const char *rune_overlay_error(void) { return error_message; }
static int send_event(RuneLinuxOverlay *s, RuneOverlayEvent event) {
    return !s->closing && s->dispatch ? s->dispatch(s->context, &event) : 0;
}
/* One IM context per panel. GTK translates its per-display input method
 * (including text-input-v3 on Wayland) into synchronous UTF-8 events. Reset
 * and focus-out can emit a commit for the previous field. Drop that commit
 * before it reaches a different field, especially a secure one. */
static void ime_commit(GtkIMContext *ime, const char *text, gpointer data) {
    (void)ime;
    RuneLinuxOverlay *s = data;
    if (!s->ime_allowed || !text || !*text) return;
    s->composing = FALSE;
    send_event(s, (RuneOverlayEvent){.kind = RuneOverlayText, .text = text, .modifiers = s->ime_mods});
}
static void ime_preedit(GtkIMContext *ime, gpointer data) {
    RuneLinuxOverlay *s = data;
    if (!s->ime_allowed) return;
    char *text = NULL;
    gint cursor = 0;
    gtk_im_context_get_preedit_string(ime, &text, NULL, &cursor);
    s->composing = text && *text;
    send_event(s, (RuneOverlayEvent){.kind = RuneOverlayPreedit, .text = text ? text : "",
                                     .start = cursor, .modifiers = s->ime_mods});
    g_free(text);
}
static GtkIMContext *ime_context(RuneLinuxOverlay *s) {
    if (!s->ime) {
        s->ime = gtk_im_multicontext_new();
        g_signal_connect(s->ime, "commit", G_CALLBACK(ime_commit), s);
        g_signal_connect(s->ime, "preedit-changed", G_CALLBACK(ime_preedit), s);
    }
    return s->ime;
}
int rune_overlay_ime_composing(const RuneLinuxOverlay *s) { return s && s->composing; }
void rune_overlay_ime_reset(RuneLinuxOverlay *s) {
    if (!s->ime) return;
    gboolean allowed = s->ime_allowed;
    s->ime_allowed = s->composing = FALSE;
    gtk_im_context_reset(s->ime);
    s->ime_allowed = allowed;
}
void rune_overlay_ime_allow(RuneLinuxOverlay *s, int allowed) {
    if (s->ime_allowed == !!allowed) return;
    if (allowed) {
        GtkIMContext *ime = ime_context(s);
        gtk_im_context_set_client_window(ime, gtk_widget_get_window(s->window));
        s->ime_allowed = TRUE;
        gtk_im_context_focus_in(ime);
    } else {
        s->ime_allowed = s->composing = FALSE;
        gtk_im_context_reset(s->ime);
        GdkRectangle empty = {0, 0, 0, 0};
        gtk_im_context_set_cursor_location(s->ime, &empty);
        gtk_im_context_focus_out(s->ime);
        gtk_im_context_set_client_window(s->ime, NULL);
    }
}
void rune_overlay_ime_purpose(RuneLinuxOverlay *s, int purpose) {
    GtkInputPurpose value = GTK_INPUT_PURPOSE_FREE_FORM;
    if (purpose == 1) value = GTK_INPUT_PURPOSE_PASSWORD;
    if (purpose == 2) value = GTK_INPUT_PURPOSE_TERMINAL;
    g_object_set(ime_context(s), "input-purpose", value, "input-hints",
                 purpose ? GTK_INPUT_HINT_NO_SPELLCHECK : GTK_INPUT_HINT_NONE, NULL);
}
void rune_overlay_ime_cursor(RuneLinuxOverlay *s, int x, int y, int width, int height) {
    if (!s->ime_allowed) return;
    GdkRectangle rect = {x, y, MAX(1, width), MAX(1, height)};
    gtk_im_context_set_cursor_location(s->ime, &rect);
}

static gboolean key_event(RuneLinuxOverlay *s, GdkEventKey *key, RuneOverlayEvent ev) {
    guint hardware = key->hardware_keycode;
    SDL_Scancode scan = hardware >= 8 ? rune_evdev_scancode(hardware - 8) : SDL_SCANCODE_UNKNOWN;
    guint base = 0;
    gdk_keymap_translate_keyboard_state(gdk_keymap_get_for_display(s->display), hardware, 0,
                                        key->group, &base, NULL, NULL, NULL);
    guint32 symbol = gdk_keyval_to_unicode(base);
    ev.scan = scan;
    ev.keycode = symbol >= 0x20 && symbol != 0x7f ? (int)symbol : SDL_GetKeyFromScancode(scan);
    /* GDK identifies repeat by consecutive presses without an intervening
     * release. Preserve each key independently for overlapping chords. */
    if (hardware < G_N_ELEMENTS(s->keys)) {
        ev.repeated = ev.active && s->keys[hardware];
        s->keys[hardware] = ev.active;
    }
    s->ime_mods = ev.modifiers;
    gboolean filtered_first = s->ime_allowed && s->composing;
    if (filtered_first && gtk_im_context_filter_keypress(s->ime, key)) return TRUE;
    if (send_event(s, ev)) return TRUE;
    if (!filtered_first && s->ime_allowed && gtk_im_context_filter_keypress(s->ime, key)) return TRUE;
    /* No active IME (for example in a secure field), or an IM module that
     * declined the key. Keep text independent of the physical-key fallback. */
    if (ev.active && g_unichar_isprint(ev.unicode) &&
        ((ev.modifiers & RuneLinuxAltGr) || !(ev.modifiers & (RuneLinuxControl | RuneLinuxSuper)))) {
        char text[8] = {0};
        g_unichar_to_utf8(ev.unicode, text);
        ev.kind = RuneOverlayText;
        ev.text = text;
        return send_event(s, ev);
    }
    return FALSE;
}
static gboolean draw(GtkGLArea *area, GdkGLContext *context, gpointer data) {
    (void)context;
    GtkWidget *widget = GTK_WIDGET(area);
    RuneLinuxOverlay *s = data;
    s->drawing = TRUE;
    overlay_scale_begin(s, gtk_widget_get_allocated_width(widget), gtk_widget_get_allocated_height(widget),
                        gtk_widget_get_scale_factor(widget));
    send_event(s, (RuneOverlayEvent){.kind = RuneOverlayDraw, .width = gtk_widget_get_allocated_width(widget),
               .height = gtk_widget_get_allocated_height(widget), .scale = gtk_widget_get_scale_factor(widget)});
    overlay_scale_end(s);
    s->drawing = FALSE;
    return TRUE;
}
static void unrealize(GtkGLArea *area, gpointer data) {
    ((RuneLinuxOverlay *)data)->checked_display_gpu = 0;
    gtk_gl_area_make_current(area);
    overlay_scale_detach(data);
    send_event(data, (RuneOverlayEvent){.kind = RuneOverlayGLGone, .active = !gtk_gl_area_get_error(area)});
}
static int virtual_mask(GdkKeymap *keymap, GdkModifierType virtualBit) {
    gdk_keymap_map_virtual_modifiers(keymap, &virtualBit);
    return virtualBit & 0xff;
}

static guint mods(guint state) {
    GdkKeymap *keymap = gdk_keymap_get_for_display(gdk_display_get_default());
    // GDK exposes these virtual names on both desktop backends. Resolve
    // overlapping bits before interpreting a Mod5 event as AltGraph.
    RuneXkbMasks masks = rune_xkb_resolve_masks(-1, virtual_mask(keymap, GDK_SUPER_MASK),
        virtual_mask(keymap, GDK_HYPER_MASK), virtual_mask(keymap, GDK_META_MASK),
        -1, -1, GDK_MOD1_MASK, GDK_MOD4_MASK, GDK_MOD5_MASK);
    return rune_xkb_virtual_bits(masks, state) |
           ((state & GDK_SHIFT_MASK) ? RuneLinuxShift : 0) |
           ((state & GDK_CONTROL_MASK) ? RuneLinuxControl : 0) |
           ((state & GDK_LOCK_MASK) ? RuneLinuxCapsLock : 0) |
           (gdk_keymap_get_num_lock_state(keymap) ? RuneLinuxNumLock : 0) |
           (gdk_keymap_get_scroll_lock_state(keymap) ? RuneLinuxScrollLock : 0);
}
static void contact_metrics(RuneLinuxOverlay *s, GdkEvent *event, RuneOverlayEvent *ev) {
    switch (event->type) {
        case GDK_TOUCH_BEGIN: case GDK_TOUCH_UPDATE: case GDK_TOUCH_END: case GDK_TOUCH_CANCEL:
            ev->contact = 1;
            if (event->type == GDK_TOUCH_BEGIN && !s->touch) ++s->contact_id;
            ev->pointer_id = s->contact_id;
            break;
        case GDK_BUTTON_PRESS: case GDK_BUTTON_RELEASE: case GDK_MOTION_NOTIFY: {
            GdkDevice *source = gdk_event_get_source_device(event);
            if (!source) return;
            GdkInputSource device = gdk_device_get_source(source);
            if (device != GDK_SOURCE_PEN && device != GDK_SOURCE_ERASER) return;
            ev->contact = device == GDK_SOURCE_ERASER ? 3 : 2;
            GdkDeviceTool *tool = gdk_event_get_device_tool(event);
            if (tool) ev->pointer_id = gdk_device_tool_get_serial(tool);
            GdkModifierType state = 0;
            gdk_event_get_state(event, &state);
            ev->barrel = !!(state & (GDK_BUTTON2_MASK | GDK_BUTTON3_MASK));
            if (event->type == GDK_BUTTON_PRESS && (event->button.button == 2 || event->button.button == 3))
                ev->barrel = TRUE;
            gdk_event_get_axis(event, GDK_AXIS_XTILT, &ev->tilt_x);
            gdk_event_get_axis(event, GDK_AXIS_YTILT, &ev->tilt_y);
            gdk_event_get_axis(event, GDK_AXIS_ROTATION, &ev->twist);
            ev->has_slider = gdk_event_get_axis(event, GDK_AXIS_SLIDER, &ev->slider);
            break;
        }
        default: return;
    }
    ev->has_pressure = gdk_event_get_axis(event, GDK_AXIS_PRESSURE, &ev->pressure);
}
static gboolean input_event(GtkWidget *widget, GdkEvent *e, gpointer data) {
    RuneLinuxOverlay *s = data;
    RuneOverlayEvent ev = {0};
    GdkModifierType state = 0;
    gdk_event_get_state(e, &state);
    ev.modifiers = mods(state);
    gdk_event_get_coords(e, &ev.x, &ev.y);
    contact_metrics(s, e, &ev);
    switch (e->type) {
        case GDK_ENTER_NOTIFY: s->left_on_release = FALSE; ev.kind = RuneOverlayMotion; break;
        case GDK_MOTION_NOTIFY: ev.kind = RuneOverlayMotion; break;
        case GDK_LEAVE_NOTIFY:
            if (state & (GDK_BUTTON1_MASK | GDK_BUTTON2_MASK | GDK_BUTTON3_MASK)) return TRUE;
            if (e->crossing.mode != GDK_CROSSING_NORMAL && ev.x >= 0 && ev.y >= 0 &&
                ev.x < gtk_widget_get_allocated_width(widget) && ev.y < gtk_widget_get_allocated_height(widget)) return TRUE;
            if (s->left_on_release) { s->left_on_release = FALSE; return TRUE; }
            ev.kind = RuneOverlayLeave;
            break;
        case GDK_BUTTON_PRESS: case GDK_BUTTON_RELEASE: {
            /* GDK has converted native device pixels to surface points, including
             * for a 2x XWayland display. Position must arrive before the click. */
            if (e->button.button >= 4 && e->button.button <= 7) return FALSE;
            ev.kind = RuneOverlayMotion;
            send_event(s, ev);
            ev.kind = RuneOverlayButton; ev.active = e->type == GDK_BUTTON_PRESS; ev.code = e->button.button;
            int handled = send_event(s, ev);
            if (!ev.active && (ev.x < 0 || ev.y < 0 || ev.x >= gtk_widget_get_allocated_width(widget) ||
                              ev.y >= gtk_widget_get_allocated_height(widget))) {
                s->left_on_release = TRUE;
                send_event(s, (RuneOverlayEvent){.kind = RuneOverlayLeave});
            }
            return handled;
        }
        case GDK_TOUCH_BEGIN:
            if (s->touch) return TRUE;
            s->touch = e->touch.sequence;
            ev.kind = RuneOverlayMotion; send_event(s, ev);
            ev.kind = RuneOverlayButton; ev.code = 1; ev.active = 1;
            break;
        case GDK_TOUCH_UPDATE:
            if (s->touch != e->touch.sequence) return TRUE;
            ev.kind = RuneOverlayMotion;
            break;
        case GDK_TOUCH_END: case GDK_TOUCH_CANCEL:
            if (s->touch != e->touch.sequence) return TRUE;
            s->touch = NULL;
            ev.kind = e->type == GDK_TOUCH_END ? RuneOverlayButton : RuneOverlayLost;
            ev.code = 1;
            /* wl_touch.cancel ends the drag cancelled, never as a click (`b67f62711`). */
            ev.active = e->type == GDK_TOUCH_CANCEL;
            send_event(s, ev);
            if (e->type == GDK_TOUCH_END)
                send_event(s, (RuneOverlayEvent){.kind = RuneOverlayLeave});
            return TRUE;
        case GDK_SCROLL:
            ev.kind = RuneOverlayWheel;
            ev.active = gdk_event_get_scroll_deltas(e, &ev.dx, &ev.dy);
            if (!ev.active) {
                switch (e->scroll.direction) {
                    case GDK_SCROLL_UP: ev.dy = -1; break; case GDK_SCROLL_DOWN: ev.dy = 1; break;
                    case GDK_SCROLL_LEFT: ev.dx = -1; break; case GDK_SCROLL_RIGHT: ev.dx = 1; break;
                    default: break;
                }
            }
            break;
        case GDK_KEY_PRESS: case GDK_KEY_RELEASE:
            ev.kind = RuneOverlayKey; ev.active = e->type == GDK_KEY_PRESS;
            ev.code = e->key.keyval; ev.unicode = gdk_keyval_to_unicode(e->key.keyval);
            /* GDK reports the pre-transition state on the modifier's own event. */
            if (e->key.is_modifier) {
                guint bit = 0;
                switch (e->key.keyval) {
                    case GDK_KEY_Shift_L: case GDK_KEY_Shift_R: bit = RuneLinuxShift; break;
                    case GDK_KEY_Control_L: case GDK_KEY_Control_R: bit = RuneLinuxControl; break;
                    case GDK_KEY_Alt_L: case GDK_KEY_Alt_R: bit = RuneLinuxAlt; break;
                    case GDK_KEY_Super_L: case GDK_KEY_Super_R: bit = RuneLinuxSuper; break;
                    case GDK_KEY_Hyper_L: case GDK_KEY_Hyper_R: bit = RuneLinuxHyper; break;
                    case GDK_KEY_Meta_L: case GDK_KEY_Meta_R: bit = RuneLinuxXkbMeta; break;
                    case GDK_KEY_ISO_Level3_Shift: bit = RuneLinuxAltGr; break;
                }
                if (ev.active) ev.modifiers |= bit; else ev.modifiers &= ~bit;
            }
            return key_event(s, &e->key, ev);
        case GDK_TOUCHPAD_PINCH: /* GDK binds zwp_pointer_gestures_v1 on Wayland (`9c5896382`). */
            ev.kind = RuneOverlayPinch; ev.code = e->touchpad_pinch.phase;
            ev.dx = e->touchpad_pinch.scale; ev.dy = e->touchpad_pinch.angle_delta * 180.0 / G_PI;
            break;
        case GDK_CONFIGURE: send_event(s, (RuneOverlayEvent){.kind = RuneOverlayGeometry}); return FALSE;
        case GDK_FOCUS_CHANGE:
            ev.kind = RuneOverlayFocus; ev.active = e->focus_change.in;
            /* An override-redirect panel can hold pointer-root focus when
             * a click requests explicit keyboard focus. GDK reports the end
             * of the former as a blur immediately before the latter's focus.
             * A synthetic blur there cancels the drag armed by this press. */
            if (!ev.active && s->backend == RuneOverlayX11 && s->mapped) {
                GdkWindow *w = gtk_widget_get_window(s->window);
                Window target = None;
                int revert;
                if (w && GDK_IS_X11_WINDOW(w) &&
                    XGetInputFocus(GDK_DISPLAY_XDISPLAY(s->display), &target, &revert) &&
                    target == gdk_x11_window_get_xid(w))
                    return FALSE;
            }
            if (!ev.active) memset(s->keys, 0, sizeof s->keys);
            break;
        case GDK_GRAB_BROKEN: if (e->grab_broken.keyboard) return FALSE; ev.kind = RuneOverlayLost; break;
        case GDK_DELETE: ev.kind = RuneOverlayClosed; break;
        default: return FALSE;
    }
    int handled = send_event(data, ev);
    return e->type == GDK_TOUCH_BEGIN || e->type == GDK_TOUCH_UPDATE || handled;
}
static void monitor_changed(GdkMonitor *monitor, GParamSpec *spec, gpointer data) {
    (void)monitor; (void)spec;
    send_event(data, (RuneOverlayEvent){.kind = RuneOverlayMonitor});
}
static void monitors_changed(GdkDisplay *display, GdkMonitor *monitor, gpointer data) {
    (void)display; (void)monitor;
    send_event(data, (RuneOverlayEvent){.kind = RuneOverlayMonitor});
}
static GdkMonitor *pointer_monitor(RuneLinuxOverlay *s) {
    GdkSeat *seat = gdk_display_get_default_seat(s->display);
    GdkDevice *mouse = seat ? gdk_seat_get_pointer(seat) : NULL;
    if (!mouse) return NULL;
    int x, y;
    gdk_device_get_position(mouse, NULL, &x, &y);
    return gdk_display_get_monitor_at_point(s->display, x, y);
}
const char *rune_overlay_x11_resources(RuneLinuxOverlay *s) {
    if (!s || !GDK_IS_X11_DISPLAY(s->display)) return NULL;
    return XResourceManagerString(GDK_DISPLAY_XDISPLAY(s->display));
}

/* A fallback popup can be prewarmed or hidden for a long time. Consume
 * stale input only for its own XID and leave paint/selection events and
 * other GTK windows on this display undisturbed. */
void rune_overlay_x11_discard_input(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayXWayland || s->mapped) return;
    Window xid = rune_overlay_xid(s);
    if (!xid) return;
    Display *d = GDK_DISPLAY_XDISPLAY(s->display);
    XEvent e;
    long mask = ButtonPressMask | ButtonReleaseMask | EnterWindowMask |
                LeaveWindowMask | PointerMotionMask | ButtonMotionMask;
    while (XCheckWindowEvent(d, xid, mask, &e)) {}
}

int rune_overlay_x11_monitor_geometry(RuneLinuxOverlay *s, int index, RuneOverlayXMonitor *out) {
    if (!s || !out || !GDK_IS_X11_DISPLAY(s->display) || index < 0 ||
        index >= gdk_display_get_n_monitors(s->display)) return 0;
    GdkMonitor *monitor = gdk_display_get_monitor(s->display, index);
    if (!monitor) return 0;
    GdkRectangle rect;
    gdk_monitor_get_geometry(monitor, &rect);
    double k = MAX(1, gdk_monitor_get_scale_factor(monitor));
    *out = (RuneOverlayXMonitor) {
        .x = rect.x * k, .y = rect.y * k, .width = rect.width * k, .height = rect.height * k,
        .output = (uint32_t)gdk_x11_monitor_get_output(monitor),
        .primary = gdk_monitor_is_primary(monitor)
    };
    const char *model = gdk_monitor_get_model(monitor);
    if (model) g_strlcpy(out->name, model, sizeof out->name);
    return 1;
}

int rune_overlay_x11_monitor(RuneLinuxOverlay *s, int index, RuneOverlayXMonitor *out) {
    if (!rune_overlay_x11_monitor_geometry(s, index, out)) return 0;
#if __has_include(<X11/extensions/Xrandr.h>)
    if (!out->output) return 1;
    void *lib = dlopen("libXrandr.so.2", RTLD_NOW | RTLD_LOCAL);
    if (!lib) return 1;
    XRRScreenResources *(*resources)(Display *, Window) = dlsym(lib, "XRRGetScreenResourcesCurrent");
    void (*freeResources)(XRRScreenResources *) = dlsym(lib, "XRRFreeScreenResources");
    XRROutputInfo *(*outputInfo)(Display *, XRRScreenResources *, RROutput) = dlsym(lib, "XRRGetOutputInfo");
    void (*freeOutput)(XRROutputInfo *) = dlsym(lib, "XRRFreeOutputInfo");
    if (resources && freeResources && outputInfo && freeOutput) {
        Display *d = GDK_DISPLAY_XDISPLAY(s->display);
        gdk_x11_display_error_trap_push(s->display);
        XRRScreenResources *screen = resources(d, DefaultRootWindow(d));
        if (screen) {
            XRROutputInfo *info = outputInfo(d, screen, out->output);
            if (info) {
                out->crtc = (uint32_t)info->crtc;
                if (info->name && info->nameLen > 0) {
                    size_t n = MIN((size_t)info->nameLen, sizeof out->name - 1);
                    memcpy(out->name, info->name, n);
                    out->name[n] = 0;
                }
                freeOutput(info);
            }
            freeResources(screen);
        }
        gdk_x11_display_error_trap_pop_ignored(s->display);
    }
    dlclose(lib);
#endif
    return 1;
}

int rune_overlay_monitor_for_output(RuneLinuxOverlay *s, uint32_t output) {
    if (!s || !output || !GDK_IS_X11_DISPLAY(s->display)) return -1;
    int count = gdk_display_get_n_monitors(s->display);
    for (int i = 0; i < count; ++i) {
        GdkMonitor *monitor = gdk_display_get_monitor(s->display, i);
        if (monitor && gdk_x11_monitor_get_output(monitor) == output) return i;
    }
    return -1;
}

void rune_overlay_monitor(RuneLinuxOverlay *s, int index, int under_pointer, const char *name, RuneOverlayRect *out) {
    GdkMonitor *m = NULL;
    int count = gdk_display_get_n_monitors(s->display);
    if (index >= 0 && index < count) m = gdk_display_get_monitor(s->display, index);
    if (name && *name) for (int i = 0; i < count; i++) {
        GdkMonitor *test = gdk_display_get_monitor(s->display, i);
        const char *sdl_name = i < SDL_GetNumVideoDisplays() ? SDL_GetDisplayName(i) : NULL;
        if (g_strcmp0(name, gdk_monitor_get_model(test)) == 0 || g_strcmp0(name, sdl_name) == 0) { m = test; break; }
    }
    if (under_pointer && (s->backend == RuneOverlayX11 || s->backend == RuneOverlayXWayland)) m = pointer_monitor(s);
    if (!m && s->backend == RuneOverlayLock && (index >= 0 || (name && *name))) {
        /* An explicit lock target disappearing must not select another output. */
        *out = (RuneOverlayRect){0};
        return;
    }
    if (!m) m = gdk_display_get_primary_monitor(s->display);
    if (!m && count) m = gdk_display_get_monitor(s->display, 0);
    if (m != s->monitor) {
        if (s->monitor) { g_signal_handler_disconnect(s->monitor, s->geometry_signal); g_object_unref(s->monitor); }
        s->monitor = m ? g_object_ref(m) : NULL;
        if (m) s->geometry_signal = g_signal_connect(m, "notify::geometry", G_CALLBACK(monitor_changed), s);
        if (s->backend == RuneOverlayLayer) layer.set_monitor(GTK_WINDOW(s->window), m);
    }
    GdkRectangle r = {0, 0, 1, 1};
    if (m) gdk_monitor_get_geometry(m, &r);
    *out = (RuneOverlayRect){r.x, r.y, r.width, r.height};
}
/* Drain bursts on a private connection, then use a single up-to-date sample.
 * Only a monitor change can require content to be fitted at a new scale. */
static gboolean pointer_changed(gint fd, GIOCondition condition, gpointer data) {
    (void)fd;
    RuneLinuxOverlay *s = data;
    if (condition & (G_IO_ERR | G_IO_HUP)) { s->watch = 0; return G_SOURCE_REMOVE; }
    while (XPending(s->motion_display)) {
        XEvent e;
        XNextEvent(s->motion_display, &e);
        if (e.type == GenericEvent && XGetEventData(s->motion_display, &e.xcookie))
            XFreeEventData(s->motion_display, &e.xcookie);
    }
    if ((s->follow & RuneOverlayFollowDisplay) && pointer_monitor(s) != s->monitor)
        send_event(s, (RuneOverlayEvent){.kind = RuneOverlayMonitor});
    else if (s->follow & RuneOverlayFollowMotion)
        send_event(s, (RuneOverlayEvent){.kind = RuneOverlayFollow});
    if (s->observe_regions) {
        GdkWindow *window = gtk_widget_get_window(s->window);
        GdkSeat *seat = gdk_display_get_default_seat(s->display);
        GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
        if (window && pointer) {
            int x, y, ox, oy;
            GdkModifierType state = 0;
            gdk_device_get_position(pointer, NULL, &x, &y);
            gdk_window_get_origin(window, &ox, &oy);
            x -= ox; y -= oy;
            gboolean inside = x >= 0 && x < gdk_window_get_width(window) && y >= 0 && y < gdk_window_get_height(window);
            if (inside || s->pointer_inside) {
                gdk_device_get_state(pointer, window, NULL, &state);
                send_event(s, (RuneOverlayEvent){.kind = RuneOverlayMotion, .x = x, .y = y, .modifiers = mods(state)});
            }
            s->pointer_inside = inside;
        }
    }
    return G_SOURCE_CONTINUE;
}
static void watch_pointer(RuneLinuxOverlay *s) {
    gboolean needed = s->mapped && s->backend == RuneOverlayX11 &&
                      (s->observe_regions || (s->follow & RuneOverlayFollowMotion) ||
                       ((s->follow & RuneOverlayFollowDisplay) && gdk_display_get_n_monitors(s->display) > 1));
    if (!needed) {
        if (s->watch) { g_source_remove(s->watch); s->watch = 0; }
        if (s->motion_display) { XCloseDisplay(s->motion_display); s->motion_display = NULL; }
        return;
    }
    if (s->motion_display) return;
    Display *d = XOpenDisplay(gdk_display_get_name(s->display));
    if (!d) return;
    int opcode, first, error, major = 2, minor = 1;
    unsigned char mask[XIMaskLen(XI_RawMotion)] = {0};
    XISetMask(mask, XI_RawMotion);
    XIEventMask request = { XIAllMasterDevices, sizeof mask, mask };
    if (!XQueryExtension(d, "XInputExtension", &opcode, &first, &error) || XIQueryVersion(d, &major, &minor) != Success ||
        XISelectEvents(d, DefaultRootWindow(d), &request, 1) != Success) { XCloseDisplay(d); return; }
    XFlush(d);
    s->motion_display = d;
    s->watch = g_unix_fd_add(ConnectionNumber(d), G_IO_IN | G_IO_ERR | G_IO_HUP, pointer_changed, s);
}
void rune_overlay_observe_regions(RuneLinuxOverlay *s, int enabled) {
    s->observe_regions = enabled;
    watch_pointer(s);
}
static GdkDisplay *owned_xdisplay;
static guint fallback_users;
static GdkDisplay *fallback_xdisplay(void) {
    const char *name = g_getenv("DISPLAY");
    if (!name || !*name) return NULL;
    GSList *displays = gdk_display_manager_list_displays(gdk_display_manager_get());
    GdkDisplay *result = NULL;
    for (GSList *p = displays; p; p = p->next) {
        if (GDK_IS_X11_DISPLAY(p->data) && g_strcmp0(gdk_display_get_name(p->data), name) == 0) { result = p->data; break; }
    }
    g_slist_free(displays);
    if (result) return result;
    owned_xdisplay = gdk_display_open(name);
    return owned_xdisplay;
}
static void close_unused_fallback(void) {
    if (owned_xdisplay && !fallback_users) {
        /* GTK owns a hidden tooltip window per display. Its close callback
         * destroys it after removing that screen's GtkSettings. Detach it
         * from the retiring screen while those settings still exist. */
        GList *toplevels = gtk_window_list_toplevels();
        for (GList *link = toplevels; link; link = link->next) {
            GtkWidget *widget = link->data;
            if (gtk_widget_get_display(widget) == owned_xdisplay &&
                gtk_window_get_type_hint(GTK_WINDOW(widget)) == GDK_WINDOW_TYPE_HINT_TOOLTIP)
                gtk_window_set_screen(GTK_WINDOW(widget), gdk_screen_get_default());
        }
        g_list_free(toplevels);
        gdk_display_close(owned_xdisplay);
        owned_xdisplay = NULL;
    }
}

static gboolean supports_x11_input(GdkDisplay *display) {
    if (!display || !GDK_IS_X11_DISPLAY(display)) return FALSE;
    int event, error, major, minor;
    Display *x = GDK_DISPLAY_XDISPLAY(display);
    return XShapeQueryExtension(x, &event, &error) && XShapeQueryVersion(x, &major, &minor)
        && (major > 1 || (major == 1 && minor >= 1));
}

void *rune_overlay_lock_display(void) {
    if (!rune_overlay_wayland_session()) return NULL;
    if (!gdk_display_get_default()) gdk_set_allowed_backends("wayland,x11");
    if (!gtk_init_check(NULL, NULL)) return NULL;
    GdkDisplay *display = gdk_display_get_default();
    return GDK_IS_WAYLAND_DISPLAY(display) ? overlay_connection(display) : NULL;
}
static RuneLinuxOverlay *new_overlay(const char *name, int allow_xwayland, int lock,
                                     void *context, RuneOverlayDispatch dispatch) {
    const char *driver = SDL_GetCurrentVideoDriver();
    gboolean wayland = driver && strcmp(driver, "wayland") == 0;
    if (!gdk_display_get_default()) gdk_set_allowed_backends(wayland ? "wayland,x11" : "x11,wayland");
    if (!gtk_init_check(NULL, NULL)) { fail("GTK could not connect to the Linux desktop"); return NULL; }
    GdkDisplay *display = gdk_display_get_default();
    RuneOverlayBackend backend = RuneOverlayX11;
    if (lock) {
        if (!wayland || !GDK_IS_WAYLAND_DISPLAY(display)) {
            fail("Session lock overlays require Wayland");
            return NULL;
        }
        backend = RuneOverlayLock;
    } else if (wayland && GDK_IS_WAYLAND_DISPLAY(display) && load_layer()) backend = RuneOverlayLayer;
    else if (wayland) {
        /* Only an explicitly eligible overlay can cross the XWayland boundary.
         * Without a usable X display, a regular xdg_toplevel remains available.
         * A session-lock surface never enters this branch. */
        GdkDisplay *xdisplay = allow_xwayland ? fallback_xdisplay() : NULL;
        if (supports_x11_input(xdisplay) &&
            gdk_screen_get_rgba_visual(gdk_display_get_default_screen(xdisplay))) {
            display = xdisplay;
            backend = RuneOverlayXWayland;
        } else {
            close_unused_fallback();
            if (!GDK_IS_WAYLAND_DISPLAY(display)) {
                fail("GTK could not open a Wayland overlay display");
                return NULL;
            }
            backend = RuneOverlayToplevel;
        }
    } else if (!GDK_IS_X11_DISPLAY(display)) { fail("GTK and SDL must connect to the same X11 desktop"); return NULL; }
    else if (!supports_x11_input(display)) { fail("X11 overlay input requires X Shape 1.1"); return NULL; }
    GdkScreen *screen = gdk_display_get_default_screen(display);
    GdkVisual *rgba = gdk_screen_get_rgba_visual(screen);
    if (!rgba) { fail("The Linux overlay display has no alpha-capable visual"); return NULL; }
    RuneLinuxOverlay *s = g_new0(RuneLinuxOverlay, 1);
    g_mutex_init(&s->keyboard_lock);
    s->context = context; s->dispatch = dispatch; s->display = display; s->backend = backend;
    s->level = 25;
    s->layer_value = 3;
    if (backend == RuneOverlayXWayland && s->display == owned_xdisplay) ++fallback_users;
    s->window = gtk_window_new(GDK_IS_WAYLAND_DISPLAY(display) ? GTK_WINDOW_TOPLEVEL : GTK_WINDOW_POPUP);
    GtkWindow *window = GTK_WINDOW(s->window);
    gtk_window_set_screen(window, screen);
    gtk_widget_set_visual(s->window, rgba);
    gtk_window_set_title(window, name);
    gtk_window_set_decorated(window, FALSE);
    gtk_window_set_resizable(window, lock);
    gtk_window_set_accept_focus(window, FALSE);
    gtk_window_set_focus_on_map(window, FALSE);
    gtk_window_set_skip_taskbar_hint(window, TRUE);
    gtk_window_set_skip_pager_hint(window, TRUE);
    gtk_widget_set_app_paintable(s->window, TRUE);
    if (backend == RuneOverlayLayer) {
        layer.init(window); layer.set_namespace(window, name); layer.set_layer(window, 3);
        layer.set_zone(window, 0); layer.set_keyboard(window, 0);
    } else if (GDK_IS_X11_DISPLAY(display)) { gtk_window_set_keep_above(window, TRUE); gtk_window_set_type_hint(window, GDK_WINDOW_TYPE_HINT_NOTIFICATION); }
    s->area = gtk_gl_area_new();
    gtk_gl_area_set_required_version(GTK_GL_AREA(s->area), 3, 3);
    gtk_gl_area_set_has_alpha(GTK_GL_AREA(s->area), !lock);
    gtk_gl_area_set_auto_render(GTK_GL_AREA(s->area), FALSE);
    gtk_container_add(GTK_CONTAINER(window), s->area);
    gtk_widget_set_can_focus(s->area, TRUE);
    GtkCssProvider *css = gtk_css_provider_new();
    gtk_css_provider_load_from_data(css, "* { background-color: transparent; background-image: none; box-shadow: none; border: none; }", -1, NULL);
    gtk_style_context_add_provider(gtk_widget_get_style_context(s->window), GTK_STYLE_PROVIDER(css), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    gtk_style_context_add_provider(gtk_widget_get_style_context(s->area), GTK_STYLE_PROVIDER(css), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(css);
    gtk_widget_add_events(s->window, GDK_POINTER_MOTION_MASK | GDK_ENTER_NOTIFY_MASK | GDK_LEAVE_NOTIFY_MASK |
        GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK | GDK_SCROLL_MASK | GDK_SMOOTH_SCROLL_MASK |
        GDK_KEY_PRESS_MASK | GDK_KEY_RELEASE_MASK | GDK_FOCUS_CHANGE_MASK | GDK_TOUCH_MASK |
        GDK_TOUCHPAD_GESTURE_MASK);
    g_signal_connect(s->window, "event", G_CALLBACK(input_event), s);
    g_signal_connect(s->area, "render", G_CALLBACK(draw), s);
    g_signal_connect(s->area, "unrealize", G_CALLBACK(unrealize), s);
    s->monitors_signal = g_signal_connect(display, "monitor-added", G_CALLBACK(monitors_changed), s);
    s->removed_signal = g_signal_connect(display, "monitor-removed", G_CALLBACK(monitors_changed), s);
    gtk_widget_show(s->area);
    gtk_widget_realize(s->window);
    idle_ensure_registry(s);
    if (lock) gdk_wayland_window_set_use_custom_surface(gtk_widget_get_window(s->window));
    if (host_count++ == 0) rune_linux_register_gl_reset(clear_gl_context);
    rune_overlay_input(s, FALSE, NULL, 0);
    return s;
}
RuneLinuxOverlay *rune_overlay_new(const char *name, int allow_xwayland, void *context, RuneOverlayDispatch dispatch) {
    return new_overlay(name, allow_xwayland, 0, context, dispatch);
}
RuneLinuxOverlay *rune_overlay_new_lock(const char *name, void *context, RuneOverlayDispatch dispatch) {
    return new_overlay(name, 0, 1, context, dispatch);
}
void *rune_overlay_lock_surface(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayLock || s->mapped) return NULL;
    GdkWindow *window = gtk_widget_get_window(s->window);
    return window ? gdk_wayland_window_get_wl_surface(window) : NULL;
}
void *rune_overlay_lock_output(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayLock || rune_overlay_monitor_index(s) < 0) return NULL;
    return gdk_wayland_monitor_get_wl_output(s->monitor);
}
int rune_overlay_lock_size(RuneLinuxOverlay *s, uint32_t width, uint32_t height) {
    if (!s || s->backend != RuneOverlayLock || !width || !height ||
        width > G_MAXINT || height > G_MAXINT) return 0;
    gtk_widget_set_size_request(s->area, (int)width, (int)height);
    gtk_window_resize(GTK_WINDOW(s->window), (int)width, (int)height);
    if (s->mapped) {
        /* A custom role has no xdg_toplevel to resize the window for us. */
        gdk_window_resize(gtk_widget_get_window(s->window), (int)width, (int)height);
        gtk_gl_area_queue_render(GTK_GL_AREA(s->area));
    }
    s->lock_configured = TRUE;
    return 1;
}
RuneOverlayBackend rune_overlay_backend(RuneLinuxOverlay *s) { return s->backend; }
void *rune_overlay_wayland_display(RuneLinuxOverlay *s) {
    return s && GDK_IS_WAYLAND_DISPLAY(s->display)
        ? overlay_connection(s->display) : NULL;
}

/* afterHidden belongs to the display, even if hiding immediately released
 * the overlay. Hold GDK's display through completion and keep the callback
 * on a separate queue so polling it cannot re-enter a GTK event handler. */
struct RuneOverlayHideSync {
    GdkDisplay *owner;
    struct wl_display *display;
    struct wl_event_queue *queue;
    struct wl_callback *pending;
};

static void hide_answered(void *data, struct wl_callback *cb, uint32_t serial) {
    (void)serial;
    RuneOverlayHideSync *ticket = data;
    wl_callback_destroy(cb);
    ticket->pending = NULL;
}

static const struct wl_callback_listener hide_listener = { .done = hide_answered };

void rune_overlay_hide_sync_cancel(RuneOverlayHideSync *ticket) {
    if (!ticket) return;
    if (!gdk_display_is_closed(ticket->owner)) {
        if (ticket->pending) wl_callback_destroy(ticket->pending);
        if (ticket->queue) wl_event_queue_destroy(ticket->queue);
    }
    g_object_unref(ticket->owner);
    g_free(ticket);
}

static gboolean hide_flush(struct wl_display *display) {
    int result;
    do { result = wl_display_flush(display); } while (result < 0 && errno == EINTR);
    return result >= 0 || errno == EAGAIN;
}

static GdkDisplay *overlay_display_owner(void *wayland_display) {
    if (!wayland_display) return NULL;
    /* A previously retained handle can outlive its desktop session. Verify
     * the identity against the toolkit's live displays before using it. */
    GSList *displays = gdk_display_manager_list_displays(gdk_display_manager_get());
    GdkDisplay *owner = NULL;
    for (GSList *it = displays; it; it = it->next) {
        GdkDisplay *display = it->data;
        if (GDK_IS_WAYLAND_DISPLAY(display) && !gdk_display_is_closed(display) &&
            gdk_wayland_display_get_wl_display(display) == wayland_display) {
            owner = display;
            break;
        }
    }
    g_slist_free(displays);
    return owner;
}

int rune_overlay_wayland_display_open(void *display) {
    return overlay_display_owner(display) != NULL;
}

RuneOverlayHideSync *rune_overlay_hide_sync_begin(void *wayland_display) {
    GdkDisplay *owner = overlay_display_owner(wayland_display);
    if (!owner || wl_display_get_error(wayland_display)) return NULL;
    RuneOverlayHideSync *ticket = g_new0(RuneOverlayHideSync, 1);
    ticket->owner = g_object_ref(owner);
    ticket->display = wayland_display;
    ticket->queue = wl_display_create_queue(ticket->display);
    if (!ticket->queue) goto failed;
    struct wl_display *wrapper = wl_proxy_create_wrapper(ticket->display);
    if (!wrapper) goto failed;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, ticket->queue);
    ticket->pending = wl_display_sync(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!ticket->pending || wl_callback_add_listener(ticket->pending, &hide_listener, ticket) < 0 ||
        !hide_flush(ticket->display)) goto failed;
    return ticket;
failed:
    rune_overlay_hide_sync_cancel(ticket);
    return NULL;
}

int rune_overlay_hide_sync_poll(RuneOverlayHideSync *ticket) {
    if (!ticket || gdk_display_is_closed(ticket->owner)) return -1;
    if (!ticket->pending) return 1;
    if (wl_display_dispatch_queue_pending(ticket->display, ticket->queue) < 0) return -1;
    if (!ticket->pending) return 1;
    return !wl_display_get_error(ticket->display) && hide_flush(ticket->display) ? 0 : -1;
}

void *rune_overlay_wayland_surface(RuneLinuxOverlay *s) {
    if (!s || !s->mapped || !rune_overlay_wayland_display(s) || !s->window) return NULL;
    GdkWindow *window = gtk_widget_get_window(s->window);
    return window ? gdk_wayland_window_get_wl_surface(window) : NULL;
}
void *rune_overlay_activation_registry(RuneLinuxOverlay *s, uint32_t *name) {
    if (!s || !s->globals || !s->globals->activation_name || !name || !s->mapped) return NULL;
    *name = s->globals->activation_name;
    return s->globals->registry;
}
uint32_t rune_overlay_xid(RuneLinuxOverlay *s) {
    GdkWindow *w = gtk_widget_get_window(s->window);
    return GDK_IS_X11_WINDOW(w) ? (uint32_t)gdk_x11_window_get_xid(w) : 0;
}
void rune_overlay_set_app_id(RuneLinuxOverlay *s, const char *app_id) {
    if (!s || !app_id || !*app_id) return;
    GdkWindow *w = gtk_widget_get_window(s->window);
    if (s->backend == RuneOverlayToplevel && GDK_IS_WAYLAND_WINDOW(w)) {
        gdk_wayland_window_set_application_id(w, app_id);
        return;
    }
    if (!GDK_IS_X11_WINDOW(w)) return;
    XClassHint hint = {(char *)app_id, (char *)app_id};
    XSetClassHint(GDK_DISPLAY_XDISPLAY(s->display), gdk_x11_window_get_xid(w), &hint);
}
static struct wl_seat *overlay_seat(RuneLinuxOverlay *s) {
    if (!s || (s->backend != RuneOverlayLayer && s->backend != RuneOverlayLock)) return NULL;
    GdkSeat *seat = gdk_display_get_default_seat(s->display);
    return seat ? gdk_wayland_seat_get_wl_seat(seat) : NULL;
}
uint32_t rune_overlay_layer_version(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayLayer) return 0;
    return layer.version ? layer.version() : 1;
}
int rune_overlay_has_keys(RuneLinuxOverlay *s) {
    if (!s) return 0;
    if (s->backend == RuneOverlayX11) return 1;
    return overlay_seat(s) != NULL;
}
int rune_overlay_supports_shortcuts_inhibit(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayLayer) return 0;
    idle_ensure_registry(s);
    return s->globals && s->globals->shortcuts_name && overlay_seat(s);
}
int rune_overlay_set_inhibit_shortcuts(RuneLinuxOverlay *s, int inhibit) {
    if (!s || s->backend != RuneOverlayLayer) return 0;
    s->shortcuts_requested = inhibit != 0;
    int supported = rune_overlay_supports_shortcuts_inhibit(s);
    GdkWindow *w = gtk_widget_get_window(s->window);
    struct wl_surface *surface = w ? gdk_wayland_window_get_wl_surface(w) : NULL;
    struct wl_seat *seat = overlay_seat(s);
    g_mutex_lock(&s->keyboard_lock);
    if (!inhibit || s->closing || !s->mapped || !supported || !surface || !seat) {
        shortcuts_drop_locked(s);
    } else if (!s->shortcuts_inhibitor) {
        if (!s->globals->shortcuts_manager)
            s->globals->shortcuts_manager = wl_registry_bind(s->globals->registry, s->globals->shortcuts_name,
                                                    &shortcuts_manager_interface, 1);
        if (s->globals->shortcuts_manager) {
            s->shortcuts_inhibitor = wl_proxy_marshal_flags(s->globals->shortcuts_manager, 1,
                &shortcuts_inhibitor_interface, 1, 0, NULL, surface, seat);
            if (s->shortcuts_inhibitor)
                wl_proxy_add_listener(s->shortcuts_inhibitor, shortcuts_listener, NULL);
        }
    }
    g_mutex_unlock(&s->keyboard_lock);
    gdk_display_flush(s->display);
    return supported;
}
void rune_overlay_set_keyboard(RuneLinuxOverlay *s, int mode) {
    if (!s || s->backend != RuneOverlayLayer) return;
    if (mode == 2 && rune_overlay_layer_version(s) < 4) mode = 0;
    s->keyboard_mode = mode;
    gtk_window_set_accept_focus(GTK_WINDOW(s->window), mode != 0);
    layer.set_keyboard(GTK_WINDOW(s->window), mode);
    GdkWindow *w = gtk_widget_get_window(s->window);
    struct wl_proxy *role = mode == 1 && s->mapped && layer.get_surface ?
        layer.get_surface(GTK_WINDOW(s->window)) : NULL;
    struct wl_surface *surface = role && w ? gdk_wayland_window_get_wl_surface(w) : NULL;
    struct wl_display *display = gdk_wayland_display_get_wl_display(s->display);
    g_mutex_lock(&s->keyboard_lock);
    s->keyboard_layer = role;
    s->keyboard_surface = surface;
    s->keyboard_display = display;
    g_mutex_unlock(&s->keyboard_lock);
    gdk_display_flush(s->display);
}
int rune_overlay_watchdog_fd(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayLayer || !layer.get_surface) return -1;
    struct wl_display *display = gdk_wayland_display_get_wl_display(s->display);
    return display ? wl_display_get_fd(display) : -1;
}
int rune_overlay_watchdog_release(RuneLinuxOverlay *s) {
    if (!s) return 0;
    int released = 0;
    g_mutex_lock(&s->keyboard_lock);
    if (s->keyboard_layer && s->keyboard_surface && s->keyboard_display) {
        shortcuts_drop_locked(s);
        /* zwlr_layer_surface_v1.set_keyboard_interactivity(None). */
        wl_proxy_marshal_flags(s->keyboard_layer, 4, NULL, wl_proxy_get_version(s->keyboard_layer), 0, 0u);
        wl_surface_commit(s->keyboard_surface);
        wl_display_flush(s->keyboard_display);
        released = 1;
    }
    g_mutex_unlock(&s->keyboard_lock);
    return released;
}
int rune_overlay_supports_idle_inhibit(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayLayer) return 0;
    idle_ensure_registry(s);
    return s->globals && s->globals->idle_name != 0 ? 1 : 0;
}
int rune_overlay_set_inhibit_idle(RuneLinuxOverlay *s, int inhibit) {
    if (!s || s->backend != RuneOverlayLayer) return 0;
    s->idle_inhibit_requested = inhibit ? 1 : 0;
    idle_ensure_registry(s);
    int supported = s->globals && s->globals->idle_name != 0 ? 1 : 0;
    if (s->closing || !inhibit) {
        if (s->idle_inhibitor) {
            idle_destroy_inhibitor(s);
            gdk_display_flush(s->display);
        }
        return supported;
    }
    if (s->idle_inhibitor) return supported;
    if (!s->mapped || !supported) return supported;
    if (!s->globals->idle_manager && s->globals->registry && s->globals->idle_name) {
        s->globals->idle_manager = wl_registry_bind(s->globals->registry, s->globals->idle_name,
                                           &rune_idle_inhibit_manager_interface, 1);
    }
    if (!s->globals->idle_manager) return supported;
    GdkWindow *w = gtk_widget_get_window(s->window);
    struct wl_surface *surface = w ? gdk_wayland_window_get_wl_surface(w) : NULL;
    if (!surface) return supported;
    s->idle_inhibitor = wl_proxy_marshal_flags(s->globals->idle_manager, RUNE_IDLE_MGR_CREATE_INHIBITOR,
                                               &rune_idle_inhibitor_interface,
                                               wl_proxy_get_version(s->globals->idle_manager), 0, NULL, surface);
    if (s->idle_inhibitor) gdk_display_flush(s->display);
    return supported;
}
RuneLinuxPresentation *rune_overlay_presentation_open(RuneLinuxOverlay *s) {
    if (!s || !s->window || !s->display || !GDK_IS_WAYLAND_DISPLAY(s->display)) return NULL;
    GdkWindow *window = gtk_widget_get_window(s->window);
    if (!window || !GDK_IS_WAYLAND_WINDOW(window)) return NULL;
    return rune_presentation_for_surface(gdk_wayland_display_get_wl_display(s->display),
                                         s->scale && s->scale->bound ? s->scale->child
                                         : gdk_wayland_window_get_wl_surface(window));
}

void rune_overlay_park(RuneLinuxOverlay *s) {
    if (gtk_widget_get_realized(s->area)) gtk_widget_unrealize(s->area);
    clear_gl_context();
}
int rune_overlay_origin(RuneLinuxOverlay *s, int32_t *x, int32_t *y, int32_t *primary_x, int32_t *primary_y) {
    if (s->backend != RuneOverlayX11) return 0;
    GdkWindow *w = gtk_widget_get_window(s->window);
    if (!w) return 0;
    Display *display = GDK_DISPLAY_XDISPLAY(s->display);
    Window child;
    int dx, dy;
    Window root = gdk_x11_window_get_xid(gdk_screen_get_root_window(gdk_window_get_screen(w)));
    if (!XTranslateCoordinates(display, gdk_x11_window_get_xid(w), root, 0, 0, &dx, &dy, &child)) return 0;
    SDL_Rect primary = {0};
    SDL_GetDisplayBounds(0, &primary);
    *x = dx; *y = dy; *primary_x = primary.x; *primary_y = primary.y;
    return 1;
}
int rune_overlay_scale(RuneLinuxOverlay *s) {
    return s->monitor ? gdk_monitor_get_scale_factor(s->monitor) : gtk_widget_get_scale_factor(s->area);
}
int rune_overlay_wayland_session(void) {
    const char *driver = SDL_GetCurrentVideoDriver();
    return driver && strcmp(driver, "wayland") == 0;
}
int rune_overlay_make_current(RuneLinuxOverlay *s) {
    if (!gtk_widget_get_realized(s->area)) gtk_widget_realize(s->area);
    gtk_gl_area_make_current(GTK_GL_AREA(s->area));
    GError *error = gtk_gl_area_get_error(GTK_GL_AREA(s->area));
    if (error) { fail(error->message); return 0; }
    if (!gdk_gl_context_get_current()) return 0;
    if (!s->checked_display_gpu && GDK_IS_WAYLAND_DISPLAY(s->display)) {
        if (!rune_gpu_wayland_can_show(eglGetCurrentDisplay())) {
            fail("The current EGL device cannot present this overlay on the Wayland compositor's GPU");
            return 0;
        }
        s->checked_display_gpu = 1;
    }
    return 1;
}
int rune_overlay_uses_gles(RuneLinuxOverlay *s) {
    GdkGLContext *context = gtk_gl_area_get_context(GTK_GL_AREA(s->area));
    return context && gdk_gl_context_get_use_es(context);
}
void *rune_overlay_drag_widget(RuneLinuxOverlay *s) { return s ? s->window : NULL; }
int rune_overlay_drag_preview(RuneLinuxOverlay *s, int *width, int *height) {
    if (!s || !s->mapped || !s->area || !width || !height || !rune_overlay_make_current(s)) return 0;
    if (s->scale && s->scale->published) {
        struct OverlayScale *p = s->scale;
        p->BindFramebuffer(GL_FRAMEBUFFER, p->framebuffer);
        *width = p->pixel_w; *height = p->pixel_h;
        return 1;
    }
    int scale = gtk_widget_get_scale_factor(s->area);
    int w = gtk_widget_get_allocated_width(s->area), h = gtk_widget_get_allocated_height(s->area);
    if (scale < 1 || w < 1 || h < 1 || w > G_MAXINT / scale || h > G_MAXINT / scale) return 0;
    gtk_gl_area_attach_buffers(GTK_GL_AREA(s->area));
    *width = scale * w;
    *height = scale * h;
    return 1;
}
void *rune_overlay_gl_proc(const char *name) { return (void *)eglGetProcAddress(name); }
void rune_overlay_follow_move(RuneLinuxOverlay *s, int x, int y) {
    if (!s || !GDK_IS_X11_DISPLAY(s->display)) return;
    GdkRectangle monitor = {0};
    if (s->monitor) gdk_monitor_get_geometry(s->monitor, &monitor);
    int left = (int)CLAMP((gint64)monitor.x + x, G_MININT, G_MAXINT);
    int top = (int)CLAMP((gint64)monitor.y + y, G_MININT, G_MAXINT);
    gtk_window_move(GTK_WINDOW(s->window), left, top);
}
void rune_overlay_place(RuneLinuxOverlay *s, RuneOverlayRect r, int full, int follow) {
    s->follow = follow;
    watch_pointer(s);
    if (s->backend == RuneOverlayLayer) {
        GtkWindow *w = GTK_WINDOW(s->window);
        /* GTK_LAYER_SHELL_EDGE_{LEFT,RIGHT,TOP,BOTTOM} are 0,1,2,3. */
        for (int i = 0; i < 4; ++i) {
            layer.set_anchor(w, i, full || i == 0 || i == 2);
            layer.set_margin(w, i, !full && i == 0 ? r.x : !full && i == 2 ? r.y : 0);
        }
    } else rune_overlay_follow_move(s, r.x, r.y);
    gtk_widget_set_size_request(s->area, s->backend == RuneOverlayLayer && full ? 1 : r.width,
       s->backend == RuneOverlayLayer && full ? 1 : r.height);
    gtk_window_resize(GTK_WINDOW(s->window), r.width, r.height);
}
/* Applies resolved zwlr_layer_surface_v1 geometry: layer (v2+ updates in place through
 * gtk-layer-shell), exclusive zone, anchors, margins, and size with 0 on compositor-stretched
 * axes (`compute_with`, `68ec9b5e6`, `ae992b12f`). */
void rune_overlay_place_layer(RuneLinuxOverlay *s, const RuneOverlayLayerGeometry *g) {
    if (!g || s->backend != RuneOverlayLayer) return;
    GtkWindow *w = GTK_WINDOW(s->window);
    if (g->layer != s->layer_value) {
        s->layer_value = g->layer;
        layer.set_layer(w, g->layer);
    }
    layer.set_zone(w, g->zone);
    /* GTK_LAYER_SHELL_EDGE_{LEFT,RIGHT,TOP,BOTTOM} are 0,1,2,3. */
    const int margins[4] = { g->left, g->right, g->top, g->bottom };
    for (int i = 0; i < 4; ++i) {
        layer.set_anchor(w, i, (g->anchor >> i) & 1);
        layer.set_margin(w, i, margins[i]);
    }
    int width = g->width > 0 ? g->width : 1, height = g->height > 0 ? g->height : 1;
    gtk_widget_set_size_request(s->area, width, height);
    gtk_window_resize(w, width, height);
}
int rune_overlay_monitor_count(RuneLinuxOverlay *s) { return gdk_display_get_n_monitors(s->display); }
int rune_overlay_wayland_monitor_count(void) {
    GdkDisplay *display = gdk_display_get_default();
    return display && GDK_IS_WAYLAND_DISPLAY(display) ? gdk_display_get_n_monitors(display) : 0;
}
int rune_overlay_wayland_monitor(int index, RuneOverlayRect *logical, int *scale) {
    if (index < 0 || !logical || !scale || index >= rune_overlay_wayland_monitor_count()) return 0;
    GdkMonitor *monitor = gdk_display_get_monitor(gdk_display_get_default(), index);
    if (!monitor) return 0;
    GdkRectangle geometry;
    gdk_monitor_get_geometry(monitor, &geometry);
    if (geometry.width <= 0 || geometry.height <= 0) return 0;
    *logical = (RuneOverlayRect){geometry.x, geometry.y, geometry.width, geometry.height};
    *scale = MAX(1, gdk_monitor_get_scale_factor(monitor));
    return 1;
}
/* The GTK layer-shell surfaces and SDL toplevels have independent Wayland
   connections. Match monitor geometry rather than comparing proxy IDs. */
int rune_overlay_sdl_output(uint32_t window_id) {
    SDL_Window *window = SDL_GetWindowFromID(window_id);
    if (!window) return -1;
    int index = SDL_GetWindowDisplayIndex(window);
    if (index < 0) return -1;
    GdkDisplay *display = gdk_display_get_default();
    SDL_Rect bounds;
    if (!display || !GDK_IS_WAYLAND_DISPLAY(display) || SDL_GetDisplayBounds(index, &bounds)) return index;
    int count = gdk_display_get_n_monitors(display);
    for (int i = 0; i < count; ++i) {
        GdkRectangle geometry;
        gdk_monitor_get_geometry(gdk_display_get_monitor(display, i), &geometry);
        if (geometry.x == bounds.x && geometry.y == bounds.y &&
            geometry.width == bounds.w && geometry.height == bounds.h) return i;
    }
    return index < count ? index : -1;
}
int rune_overlay_monitor_index(RuneLinuxOverlay *s) {
    int count = gdk_display_get_n_monitors(s->display);
    for (int i = 0; s->monitor && i < count; i++)
        if (gdk_display_get_monitor(s->display, i) == s->monitor) return i;
    return -1;
}
int rune_overlay_pointer_monitor(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayX11) return -1;
    GdkMonitor *target = pointer_monitor(s);
    int count = gdk_display_get_n_monitors(s->display);
    for (int i = 0; target && i < count; ++i) {
        if (gdk_display_get_monitor(s->display, i) == target) return i;
    }
    return -1;
}
uint32_t rune_overlay_refresh_millihz(RuneLinuxOverlay *s) {
    int hz = s && s->monitor ? gdk_monitor_get_refresh_rate(s->monitor) : 0;
    return hz > 0 ? (uint32_t)hz : 0;
}

static GdkDevice *overlay_mouse(RuneLinuxOverlay *s) {
    GdkSeat *seat = gdk_display_get_default_seat(s->display);
    return seat ? gdk_seat_get_pointer(seat) : NULL;
}
int rune_overlay_drag_begin(RuneLinuxOverlay *s) {
    if (!s || !s->mapped || s->backend != RuneOverlayX11) return 0;
    GdkDevice *mouse = overlay_mouse(s);
    GdkWindow *window = gtk_widget_get_window(s->window);
    GdkModifierType modifiers = 0;
    if (!window || !mouse) return 0;
    gdk_window_get_device_position(window, mouse, NULL, NULL, &modifiers);
    if (!(modifiers & GDK_BUTTON1_MASK)) return 0;
    gdk_device_get_position(mouse, NULL, &s->drag_px, &s->drag_py);
    gtk_window_get_position(GTK_WINDOW(s->window), &s->drag_x, &s->drag_y);
    s->dragging = TRUE;
    return 1;
}
int rune_overlay_drag_update(RuneLinuxOverlay *s) {
    if (!s || !s->dragging) return 0;
    GdkDevice *mouse = overlay_mouse(s);
    if (!mouse) { s->dragging = FALSE; return 0; }
    int px, py, x, y;
    gdk_device_get_position(mouse, NULL, &px, &py);
    int next_x = (int)CLAMP((gint64)s->drag_x + px - s->drag_px, G_MININT, G_MAXINT);
    int next_y = (int)CLAMP((gint64)s->drag_y + py - s->drag_py, G_MININT, G_MAXINT);
    gtk_window_get_position(GTK_WINDOW(s->window), &x, &y);
    if (next_x == x && next_y == y) return 0;
    gtk_window_move(GTK_WINDOW(s->window), next_x, next_y);
    s->follow = FALSE;
    watch_pointer(s);
    return 1;
}
void rune_overlay_drag_end(RuneLinuxOverlay *s) {
    if (s) s->dragging = FALSE;
}
void rune_overlay_resize_in_place(RuneLinuxOverlay *s, int width, int height) {
    if (!s || s->backend != RuneOverlayX11 || width <= 0 || height <= 0) return;
    gtk_widget_set_size_request(s->area, width, height);
    gtk_window_resize(GTK_WINDOW(s->window), width, height);
}
static int overlay_pointer_relative(RuneLinuxOverlay *s, double *x, double *y, int project) {
    if (!GDK_IS_X11_DISPLAY(s->display) || !s->monitor) return 0;
    GdkSeat *seat = gdk_display_get_default_seat(s->display);
    GdkDevice *mouse = seat ? gdk_seat_get_pointer(seat) : NULL;
    if (!mouse) return 0;
    int px, py;
    gdk_device_get_position(mouse, NULL, &px, &py);
    GdkRectangle m = {0};
    gdk_monitor_get_geometry(s->monitor, &m);
    if (!project && (px < m.x || py < m.y || px >= (gint64)m.x + m.width || py >= (gint64)m.y + m.height)) return 0;
    *x = (double)px - m.x; *y = (double)py - m.y;
    return 1;
}
int rune_overlay_pointer_local(RuneLinuxOverlay *s, double *x, double *y) {
    return overlay_pointer_relative(s, x, y, FALSE);
}
int rune_overlay_pointer_projected(RuneLinuxOverlay *s, double *x, double *y) {
    return overlay_pointer_relative(s, x, y, TRUE);
}
/* Each target monitor gets its own transparent layer role, input region,
 * configure stream and contact ownership. The main overlay may use a
 * different layer or reserve space that is outside the catcher's bounds. */
struct OutsideSurface {
    RuneLinuxOverlay *owner;
    GtkWidget *widget;
    GdkMonitor *monitor;
    int monitor_index, level, zone;
};

static struct OutsideSurface *outside_for_output(RuneLinuxOverlay *s, int index) {
    for (GSList *link = s ? s->outside : NULL; link; link = link->next) {
        struct OutsideSurface *outside = link->data;
        if (outside->monitor_index == index) return outside;
    }
    return NULL;
}
int rune_overlay_supports_outside(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayLayer) return 0;
    idle_ensure_registry(s);
    return s->globals && s->globals->viewporter_name && (s->globals->pixel_name || s->globals->shm_name);
}
static gboolean outside_draw(GtkWidget *widget, cairo_t *cr, gpointer data) {
    (void)widget; (void)data;
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source_rgba(cr, 0, 0, 0, 0);
    cairo_paint(cr);
    return TRUE;
}
static gboolean outside_event(GtkWidget *widget, GdkEvent *e, gpointer data) {
    (void)widget;
    struct OutsideSurface *outside = data;
    RuneLinuxOverlay *s = outside->owner;
    RuneOverlayEvent ev = {.monitor_index = outside->monitor_index};
    gdk_event_get_coords(e, &ev.x, &ev.y);
    switch (e->type) {
        case GDK_ENTER_NOTIFY: ev.kind = RuneOverlayOutsideMotion; ev.active = 1; break;
        case GDK_MOTION_NOTIFY: ev.kind = RuneOverlayOutsideMotion; break;
        case GDK_LEAVE_NOTIFY: ev.kind = RuneOverlayOutsideLeave; break;
        case GDK_BUTTON_PRESS: case GDK_BUTTON_RELEASE:
            if (e->button.button >= 4 && e->button.button <= 7) return FALSE;
            ev.kind = RuneOverlayOutsideButton; ev.code = e->button.button;
            ev.active = e->type == GDK_BUTTON_PRESS;
            break;
        case GDK_TOUCH_BEGIN: case GDK_TOUCH_UPDATE: case GDK_TOUCH_END: case GDK_TOUCH_CANCEL:
            ev.kind = RuneOverlayOutsideTouch;
            ev.code = (int)(gintptr)e->touch.sequence;
            ev.active = e->type == GDK_TOUCH_BEGIN ? 1 : e->type == GDK_TOUCH_UPDATE ? 2 :
                        e->type == GDK_TOUCH_END ? 0 : -1;
            break;
        case GDK_CONFIGURE:
            ev.kind = RuneOverlayOutsideConfigure;
            ev.width = e->configure.width; ev.height = e->configure.height;
            break;
        case GDK_DELETE: ev.kind = RuneOverlayOutsideClosed; break;
        default: return FALSE;
    }
    send_event(s, ev);
    return e->type != GDK_CONFIGURE;
}
int rune_overlay_outside_create(RuneLinuxOverlay *s, const char *name_space, int monitor_index) {
    return s ? rune_overlay_outside_create_output(s, name_space, monitor_index, s->layer_value, -1) : 0;
}
int rune_overlay_outside_create_output(RuneLinuxOverlay *s, const char *name_space, int monitor_index, int level, int zone) {
    if (!rune_overlay_supports_outside(s) || s->closing) return 0;
    if (outside_for_output(s, monitor_index)) return 1;
    GtkWidget *widget = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    GtkWindow *w = GTK_WINDOW(widget);
    GdkScreen *screen = gdk_display_get_default_screen(s->display);
    gtk_window_set_screen(w, screen);
    GdkVisual *rgba = gdk_screen_get_rgba_visual(screen);
    if (rgba) gtk_widget_set_visual(widget, rgba);
    gtk_window_set_decorated(w, FALSE);
    gtk_window_set_accept_focus(w, FALSE);
    gtk_window_set_focus_on_map(w, FALSE);
    gtk_widget_set_app_paintable(widget, TRUE);
    layer.init(w);
    layer.set_namespace(w, name_space ? name_space : "rune-outside");
    layer.set_layer(w, level);
    for (int i = 0; i < 4; ++i) { layer.set_anchor(w, i, TRUE); layer.set_margin(w, i, 0); }
    layer.set_zone(w, zone);
    layer.set_keyboard(w, 0);
    GdkMonitor *m = monitor_index >= 0 && monitor_index < gdk_display_get_n_monitors(s->display)
        ? gdk_display_get_monitor(s->display, monitor_index) : s->monitor;
    if (m) layer.set_monitor(w, m);
    gtk_widget_add_events(widget, GDK_POINTER_MOTION_MASK | GDK_ENTER_NOTIFY_MASK | GDK_LEAVE_NOTIFY_MASK |
        GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK | GDK_TOUCH_MASK | GDK_STRUCTURE_MASK);
    struct OutsideSurface *outside = g_new0(struct OutsideSurface, 1);
    *outside = (struct OutsideSurface) {
        .owner = s, .widget = widget, .monitor = m ? g_object_ref(m) : NULL,
        .monitor_index = monitor_index, .level = level, .zone = zone
    };
    s->outside = g_slist_prepend(s->outside, outside);
    g_signal_connect(widget, "draw", G_CALLBACK(outside_draw), outside);
    g_signal_connect(widget, "event", G_CALLBACK(outside_event), outside);
    gtk_widget_realize(widget);
    /* Empty input region until the first configure maps the catcher. */
    cairo_region_t *empty = cairo_region_create();
    gtk_widget_input_shape_combine_region(widget, empty);
    cairo_region_destroy(empty);
    gtk_widget_show(widget);
    return 1;
}
void rune_overlay_outside_place_output(RuneLinuxOverlay *s, int index, int level, int zone) {
    struct OutsideSurface *outside = outside_for_output(s, index);
    if (!outside) return;
    GtkWindow *w = GTK_WINDOW(outside->widget);
    if (outside->level != level) {
        outside->level = level;
        layer.set_layer(w, level);
    }
    if (outside->zone != zone) {
        outside->zone = zone;
        layer.set_zone(w, zone);
    }
    if (index >= 0 && index < gdk_display_get_n_monitors(s->display)) {
        GdkMonitor *m = gdk_display_get_monitor(s->display, index);
        if (m && outside->monitor != m) {
            g_set_object(&outside->monitor, m);
            layer.set_monitor(w, m);
        }
    }
}

int rune_overlay_outside_map(RuneLinuxOverlay *s, const RuneOverlayRect *rects, int count) {
    if (!s || !s->outside) return 0;
    const struct OutsideSurface *first = s->outside->data;
    return rune_overlay_outside_map_output(s, first->monitor_index, rects, count);
}

int rune_overlay_outside_map_output(RuneLinuxOverlay *s, int index, const RuneOverlayRect *rects, int count) {
    struct OutsideSurface *outside = outside_for_output(s, index);
    if (!outside) return 0;
    GtkWidget *widget = outside->widget;
    cairo_region_t *region = cairo_region_create();
    for (int i = 0; i < count; i++) {
        cairo_rectangle_int_t r = {rects[i].x, rects[i].y, rects[i].width, rects[i].height};
        cairo_region_union_rectangle(region, &r);
    }
    gtk_widget_input_shape_combine_region(widget, region);
    cairo_region_destroy(region);
    /* Commit the catcher's input region alone without waiting for a repaint. */
    GdkWindow *w = gtk_widget_get_window(widget);
    struct wl_surface *surface = w ? gdk_wayland_window_get_wl_surface(w) : NULL;
    if (surface) {
        struct wl_compositor *compositor = gdk_wayland_display_get_wl_compositor(s->display);
        struct wl_region *input = compositor ? wl_compositor_create_region(compositor) : NULL;
        if (input) {
            for (int i = 0; i < count; ++i) wl_region_add(input, rects[i].x, rects[i].y, rects[i].width, rects[i].height);
            wl_surface_set_input_region(surface, input);
            wl_region_destroy(input);
            wl_surface_commit(surface);
        }
    }
    gtk_widget_queue_draw(widget);
    gdk_display_flush(s->display);
    return 1;
}
void rune_overlay_outside_destroy_output(RuneLinuxOverlay *s, int index) {
    struct OutsideSurface *outside = outside_for_output(s, index);
    if (!outside) return;
    s->outside = g_slist_remove(s->outside, outside);
    g_signal_handlers_disconnect_by_data(outside->widget, outside);
    gtk_widget_destroy(outside->widget);
    g_clear_object(&outside->monitor);
    g_free(outside);
    gdk_display_flush(s->display);
}
void rune_overlay_outside_destroy(RuneLinuxOverlay *s) {
    while (s && s->outside) {
        const struct OutsideSurface *first = s->outside->data;
        rune_overlay_outside_destroy_output(s, first->monitor_index);
    }
}
int rune_overlay_x11_input(RuneLinuxOverlay *s, int all, const RuneOverlayRect *rects, int count) {
    if (!s || s->backend == RuneOverlayLayer || count < 0 || (count && !rects)) return 0;
    GdkWindow *window = gtk_widget_get_window(s->window);
    if (!window || !GDK_IS_X11_WINDOW(window)) return 0;
    Display *display = GDK_DISPLAY_XDISPLAY(s->display);
    Window xid = gdk_x11_window_get_xid(window);
    if (!all) {
        if (!s->x11_rects) s->x11_rects = g_array_new(FALSE, FALSE, sizeof(XRectangle));
        g_array_set_size(s->x11_rects, count);
        for (int i = 0; i < count; ++i) {
            RuneOverlayRect r = rects[i];
            if (r.x < 0 || r.y < 0 || r.x > INT16_MAX || r.y > INT16_MAX ||
                r.width <= 0 || r.height <= 0 || r.width > UINT16_MAX || r.height > UINT16_MAX) return 0;
            g_array_index(s->x11_rects, XRectangle, i) = (XRectangle){r.x, r.y, r.width, r.height};
        }
    }
    gdk_x11_display_error_trap_push(s->display);
    if (all) XShapeCombineMask(display, xid, ShapeInput, 0, 0, None, ShapeSet);
    else XShapeCombineRectangles(display, xid, ShapeInput, 0, 0, (XRectangle *)s->x11_rects->data,
                                 count, ShapeSet, Unsorted);
    /* The render context can use another X connection. Wait for shape
       application so it cannot lag behind the pixels it belongs to. */
    return gdk_x11_display_error_trap_pop(s->display) == 0;
}
void rune_overlay_input(RuneLinuxOverlay *s, int all, const RuneOverlayRect *rects, int count) {
    if (GDK_IS_X11_DISPLAY(s->display) && (all || count == 0)) {
        rune_overlay_x11_input(s, all, rects, count);
        return;
    }
    cairo_region_t *region = all ? NULL : cairo_region_create();
    for (int i = 0; region && i < count; i++) {
        cairo_rectangle_int_t r = {rects[i].x, rects[i].y, rects[i].width, rects[i].height};
        cairo_region_union_rectangle(region, &r);
    }
    if ((all && s->all) || (region && s->input && cairo_region_equal(region, s->input))) {
        if (region) cairo_region_destroy(region);
        return;
    }
    if (s->input) cairo_region_destroy(s->input);
    s->input = region; s->all = all;
    gtk_widget_input_shape_combine_region(s->window, region);
    if (s->backend == RuneOverlayLayer && s->mapped && !s->drawing) {
        /* GDK defers its cached input shape until the next paint. Commit an
         * input-only change promptly on an idle surface. A frame in progress
         * carries its matching hit regions with its own buffer commit. */
        GdkWindow *w = gtk_widget_get_window(s->window);
        struct wl_surface *surface = gdk_wayland_window_get_wl_surface(w);
        if (surface) {
            struct wl_region *input = NULL;
            if (!all) {
                struct wl_compositor *compositor = gdk_wayland_display_get_wl_compositor(s->display);
                input = wl_compositor_create_region(compositor);
                if (!input) return;
                for (int i = 0; i < count; ++i) wl_region_add(input, rects[i].x, rects[i].y, rects[i].width, rects[i].height);
            }
            wl_surface_set_input_region(surface, input);
            if (input) wl_region_destroy(input);
            wl_surface_commit(surface);
        }
    }
    if (s->mapped && !s->drawing) gdk_display_flush(s->display);
}
void rune_overlay_focus(RuneLinuxOverlay *s) {
    if (!s->mapped || !rune_overlay_has_keys(s)) return;
    if (s->backend == RuneOverlayLayer && !s->keyboard_mode) return;
    gtk_window_set_accept_focus(GTK_WINDOW(s->window), TRUE);
    if (s->backend != RuneOverlayLayer) {
        GdkWindow *w = gtk_widget_get_window(s->window);
        if (w && GDK_IS_X11_WINDOW(w)) {
            Display *dpy = GDK_DISPLAY_XDISPLAY(s->display);
            XSetInputFocus(dpy, gdk_x11_window_get_xid(w), RevertToParent, CurrentTime);
            XFlush(dpy);
        }
    }
    gtk_widget_grab_focus(s->area);
}
void rune_overlay_redraw(RuneLinuxOverlay *s) { if (s->mapped) gtk_gl_area_queue_render(GTK_GL_AREA(s->area)); }
static gboolean due(gpointer data) {
    RuneLinuxOverlay *s = data; s->timer = 0;
    send_event(s, (RuneOverlayEvent){.kind = RuneOverlayDue});
    return G_SOURCE_REMOVE;
}
static gboolean gpu_due(gpointer data) {
    RuneLinuxOverlay *s = data;
    s->gpu_timer = 0;
    send_event(s, (RuneOverlayEvent){.kind = RuneOverlayPollGPU});
    return G_SOURCE_REMOVE;
}
void rune_overlay_schedule_gpu_poll(RuneLinuxOverlay *s) {
    if (!s->gpu_timer) s->gpu_timer = g_timeout_add(4, gpu_due, s);
}
void rune_overlay_schedule(RuneLinuxOverlay *s, double delay) {
    if (s->timer) { g_source_remove(s->timer); s->timer = 0; }
    if (isfinite(delay) && delay >= 0) s->timer = g_timeout_add((guint)CLAMP(ceil(delay * 1000), 1, G_MAXUINT), due, s);
}
static void unmap(RuneLinuxOverlay *s) {
    if (s->mapped && GDK_IS_WAYLAND_DISPLAY(s->display))
        send_event(s, (RuneOverlayEvent){.kind = RuneOverlayUnmapping});
    memset(s->keys, 0, sizeof s->keys);
    rune_overlay_ime_allow(s, 0);
    s->mapped = FALSE;
    s->dragging = FALSE;
    s->touch = NULL;
    shown_x11 = g_list_remove(shown_x11, s);
    watch_pointer(s);
    if (s->idle_inhibitor) idle_destroy_inhibitor(s);
    forget_keyboard(s);
    overlay_scale_detach(s);
    gtk_widget_hide(s->window);
    gtk_window_set_accept_focus(GTK_WINDOW(s->window), FALSE);
    if (s->backend == RuneOverlayLayer) layer.set_keyboard(GTK_WINDOW(s->window), 0);
}
static gboolean fade_tick(GtkWidget *widget, GdkFrameClock *clock, gpointer data) {
    (void)clock;
    RuneLinuxOverlay *s = data;
    double t = CLAMP((g_get_monotonic_time() - s->fade_start) / (s->fade_length * 1e6), 0.0, 1.0);
    gtk_widget_set_opacity(widget, s->opacity_from + (s->opacity_to - s->opacity_from) * t);
    if (t < 1) return G_SOURCE_CONTINUE;
    s->fade = 0;
    if (s->opacity_to == 0) { unmap(s); send_event(s, (RuneOverlayEvent){.kind = RuneOverlayDue}); }
    else if (s->scale) rune_overlay_redraw(s);
    return G_SOURCE_REMOVE;
}
void rune_overlay_show(RuneLinuxOverlay *s, int show, double seconds) {
    if (show && s->backend == RuneOverlayLock && !s->lock_configured) return;
    if (s->fade) { gtk_widget_remove_tick_callback(s->window, s->fade); s->fade = 0; }
    s->opacity_from = s->mapped ? gtk_widget_get_opacity(s->window) : 0;
    s->opacity_to = show ? 1 : 0;
    if (show) {
        if (seconds > 0) gtk_widget_set_opacity(s->window, s->opacity_from);
        s->mapped = TRUE;
        gtk_widget_show(s->window);
        overlay_scale_attach(s);
        restack(s);
        watch_pointer(s);
        if (s->idle_inhibit_requested) rune_overlay_set_inhibit_idle(s, 1);
        if (s->shortcuts_requested) rune_overlay_set_inhibit_shortcuts(s, 1);
        rune_overlay_redraw(s);
    }
    if (seconds > 0 && s->mapped && s->opacity_from != s->opacity_to) {
        s->fade_start = g_get_monotonic_time(); s->fade_length = seconds;
        s->fade = gtk_widget_add_tick_callback(s->window, fade_tick, s, NULL);
        if (s->scale && s->scale->active) rune_overlay_redraw(s);
    } else {
        gtk_widget_set_opacity(s->window, s->opacity_to);
        if (!show) unmap(s);
    }
}
void rune_overlay_cursor(RuneLinuxOverlay *s, const char *name) {
    GdkCursor *cursor = name ? gdk_cursor_new_from_name(s->display, name) : NULL;
    gdk_window_set_cursor(gtk_widget_get_window(s->window), cursor);
    if (cursor) g_object_unref(cursor);
}
void rune_overlay_image_cursor(RuneLinuxOverlay *s, const uint8_t *rgba, int w, int h, int width, int height, int x, int y) {
    if (!rgba || w <= 0 || h <= 0 || width <= 0 || height <= 0 || w > G_MAXINT / 4) return;
    GdkPixbuf *pixels = gdk_pixbuf_new_from_data(rgba, GDK_COLORSPACE_RGB, TRUE, 8, w, h, w * 4, NULL, NULL);
    GdkPixbuf *scaled = gdk_pixbuf_scale_simple(pixels, width, height, GDK_INTERP_BILINEAR);
    if (scaled) {
        GdkCursor *cursor = gdk_cursor_new_from_pixbuf(s->display, scaled, x, y);
        if (cursor) { gdk_window_set_cursor(gtk_widget_get_window(s->window), cursor); g_object_unref(cursor); }
        g_object_unref(scaled);
    }
    g_object_unref(pixels);
}
void rune_overlay_lock_pump(void) {
    /* The compositor can acknowledge a lock before any panel exists. */
    for (int i = 0; i < 32 && g_main_context_iteration(NULL, FALSE); ++i) {}
}
void rune_overlay_pump(void) { if (host_count) rune_overlay_lock_pump(); }
void rune_overlay_free(RuneLinuxOverlay *s) {
    if (!s) return;
    s->closing = TRUE;
    rune_overlay_ime_allow(s, 0);
    g_clear_object(&s->ime);
    shown_x11 = g_list_remove(shown_x11, s);
    if (s->timer) g_source_remove(s->timer);
    if (s->gpu_timer) g_source_remove(s->gpu_timer);
    if (s->fade) gtk_widget_remove_tick_callback(s->window, s->fade);
    s->mapped = FALSE; watch_pointer(s);
    if (s->input) cairo_region_destroy(s->input);
    if (s->x11_rects) g_array_unref(s->x11_rects);
    if (s->monitor) { g_signal_handler_disconnect(s->monitor, s->geometry_signal); g_object_unref(s->monitor); }
    g_signal_handler_disconnect(s->display, s->monitors_signal);
    g_signal_handler_disconnect(s->display, s->removed_signal);
    overlay_scale_detach(s);
    idle_teardown(s);
    rune_overlay_outside_destroy(s);
    gtk_widget_destroy(s->window);
    gdk_display_flush(s->display);
    if (s->backend == RuneOverlayXWayland && s->display == owned_xdisplay) {
        --fallback_users;
        close_unused_fallback();
    }
    g_mutex_clear(&s->keyboard_lock);
    g_free(s);
    if (--host_count == 0) {
        // GtkGLArea destruction can unbind EGL and clear GDK's thread state.
        // Invalidate SDL's independent cache even in that case, so its next
        // MakeCurrent restores the ordinary window's draw surface.
        gdk_gl_context_clear_current();
        SDL_GL_MakeCurrent(NULL, NULL);
        rune_linux_register_gl_reset(NULL);
    }
}
#endif
