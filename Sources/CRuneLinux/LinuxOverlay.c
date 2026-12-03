#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include "../CSDL2/shim.h"
#include <gtk/gtk.h>
#include <gdk/gdkx.h>
#include <gdk/gdkwayland.h>
#include <wayland-client.h>
#include <EGL/egl.h>
#include <RuneLinuxGPUSelection.h>
#include <X11/extensions/XInput2.h>
#include <X11/extensions/shape.h>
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
    if (layer.init && layer.set_namespace && layer.set_layer && layer.set_zone && layer.set_anchor &&
        layer.set_margin && layer.set_monitor && layer.set_keyboard)
        LOAD(supported, "is_supported");
#undef LOAD
    return layer.supported && layer.supported();
}

struct RuneLinuxOverlay {
    int checked_display_gpu;
    GtkWidget *window, *area;
    GdkDisplay *display;
    GdkMonitor *monitor;
    gulong geometry_signal, monitors_signal, removed_signal;
    RuneOverlayBackend backend;
    RuneOverlayDispatch dispatch;
    void *context;
    guint timer, gpu_timer, fade, watch;
    Display *motion_display;
    gint64 fade_start;
    double fade_length, opacity_from, opacity_to;
    gboolean follow, mapped, all, closing, observe_regions, pointer_inside, drawing, left_on_release;
    GdkEventSequence *touch;
    int level;
    cairo_region_t *input;
    /* Wayland zwp_idle_inhibit_manager_v1 / zwp_idle_inhibitor_v1 (`1f3a96306`). */
    struct wl_registry *idle_registry;
    struct wl_proxy *idle_manager;
    struct wl_proxy *idle_inhibitor;
    uint32_t idle_manager_name;
    int idle_inhibit_requested;
    /* Layer-shell layer (`WaylandLayer`, `ae992b12f`) and outside-press catcher (`1c21eea40`). */
    int layer_value;
    GtkWidget *outside;
};

/* Minimal zwp_idle_inhibit_manager_v1 / zwp_idle_inhibitor_v1 protocol metadata
 * matching wayland-protocols unstable/idle-inhibit/idle-inhibit-unstable-v1.xml. */
static const struct wl_interface rune_idle_inhibitor_interface;
static const struct wl_interface *const rune_idle_inhibit_types[] = {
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

static void idle_destroy_inhibitor(RuneLinuxOverlay *s) {
    if (!s->idle_inhibitor) return;
    wl_proxy_marshal_flags(s->idle_inhibitor, RUNE_IDLE_INHIBITOR_DESTROY, NULL,
                           wl_proxy_get_version(s->idle_inhibitor), WL_MARSHAL_FLAG_DESTROY);
    s->idle_inhibitor = NULL;
}

static void idle_destroy_manager(RuneLinuxOverlay *s) {
    if (!s->idle_manager) return;
    wl_proxy_marshal_flags(s->idle_manager, RUNE_IDLE_MGR_DESTROY, NULL,
                           wl_proxy_get_version(s->idle_manager), WL_MARSHAL_FLAG_DESTROY);
    s->idle_manager = NULL;
}

static void idle_registry_global(void *data, struct wl_registry *registry, uint32_t name,
                                 const char *interface, uint32_t version) {
    (void)registry;
    RuneLinuxOverlay *s = data;
    if (version >= 1 && strcmp(interface, "zwp_idle_inhibit_manager_v1") == 0) {
        s->idle_manager_name = name;
    }
}

static void idle_registry_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    RuneLinuxOverlay *s = data;
    if (s->idle_manager_name == name) {
        s->idle_manager_name = 0;
        idle_destroy_manager(s);
    }
}

static const struct wl_registry_listener idle_registry_listener = {
    .global = idle_registry_global,
    .global_remove = idle_registry_global_remove,
};

static void idle_ensure_registry(RuneLinuxOverlay *s) {
    if (s->backend != RuneOverlayLayer || s->idle_registry || !GDK_IS_WAYLAND_DISPLAY(s->display)) return;
    struct wl_display *wl_dpy = gdk_wayland_display_get_wl_display(s->display);
    if (!wl_dpy) return;
    s->idle_registry = wl_display_get_registry(wl_dpy);
    if (!s->idle_registry) return;
    wl_registry_add_listener(s->idle_registry, &idle_registry_listener, s);
    wl_display_roundtrip(wl_dpy);
}

static void idle_teardown(RuneLinuxOverlay *s) {
    idle_destroy_inhibitor(s);
    idle_destroy_manager(s);
    if (s->idle_registry) {
        wl_registry_destroy(s->idle_registry);
        s->idle_registry = NULL;
    }
    s->idle_manager_name = 0;
}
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
    if (s->backend == RuneOverlayLayer || !s->mapped) return;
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
static gboolean draw(GtkGLArea *area, GdkGLContext *context, gpointer data) {
    (void)context;
    GtkWidget *widget = GTK_WIDGET(area);
    RuneLinuxOverlay *s = data;
    s->drawing = TRUE;
    send_event(s, (RuneOverlayEvent){.kind = RuneOverlayDraw, .width = gtk_widget_get_allocated_width(widget),
               .height = gtk_widget_get_allocated_height(widget), .scale = gtk_widget_get_scale_factor(widget)});
    s->drawing = FALSE;
    return TRUE;
}
static void unrealize(GtkGLArea *area, gpointer data) {
    ((RuneLinuxOverlay *)data)->checked_display_gpu = 0;
    gtk_gl_area_make_current(area);
    send_event(data, (RuneOverlayEvent){.kind = RuneOverlayGLGone, .active = !gtk_gl_area_get_error(area)});
}
static guint mods(guint state) {
    return ((state & GDK_SHIFT_MASK) ? RuneLinuxShift : 0) | ((state & GDK_CONTROL_MASK) ? RuneLinuxControl : 0) |
           ((state & GDK_MOD1_MASK) ? RuneLinuxAlt : 0) | ((state & GDK_SUPER_MASK) ? RuneLinuxSuper : 0) |
           ((state & GDK_LOCK_MASK) ? RuneLinuxCapsLock : 0) |
           (gdk_keymap_get_num_lock_state(gdk_keymap_get_for_display(gdk_display_get_default())) ? RuneLinuxNumLock : 0);
}
static gboolean input_event(GtkWidget *widget, GdkEvent *e, gpointer data) {
    RuneLinuxOverlay *s = data;
    RuneOverlayEvent ev = {0};
    GdkModifierType state = 0;
    gdk_event_get_state(e, &state);
    ev.modifiers = mods(state);
    gdk_event_get_coords(e, &ev.x, &ev.y);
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
                }
                if (ev.active) ev.modifiers |= bit; else ev.modifiers &= ~bit;
            }
            break;
        case GDK_TOUCHPAD_PINCH: /* GDK binds zwp_pointer_gestures_v1 on Wayland (`9c5896382`). */
            ev.kind = RuneOverlayPinch; ev.code = e->touchpad_pinch.phase;
            ev.dx = e->touchpad_pinch.scale; ev.dy = e->touchpad_pinch.angle_delta * 180.0 / G_PI;
            break;
        case GDK_CONFIGURE: send_event(s, (RuneOverlayEvent){.kind = RuneOverlayGeometry}); return FALSE;
        case GDK_FOCUS_CHANGE: ev.kind = RuneOverlayFocus; ev.active = e->focus_change.in; break;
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
void rune_overlay_monitor(RuneLinuxOverlay *s, int index, int under_pointer, const char *name, RuneOverlayRect *out) {
    GdkMonitor *m = NULL;
    int count = gdk_display_get_n_monitors(s->display);
    if (index >= 0 && index < count) m = gdk_display_get_monitor(s->display, index);
    if (name && *name) for (int i = 0; i < count; i++) {
        GdkMonitor *test = gdk_display_get_monitor(s->display, i);
        const char *sdl_name = i < SDL_GetNumVideoDisplays() ? SDL_GetDisplayName(i) : NULL;
        if (g_strcmp0(name, gdk_monitor_get_model(test)) == 0 || g_strcmp0(name, sdl_name) == 0) { m = test; break; }
    }
    if (under_pointer && s->backend == RuneOverlayX11) m = pointer_monitor(s);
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
/* A private X connection avoids consuming GTK/SDL events. Raw motion only
 * wakes following multi-output overlays. No rendering is scheduled within an output. */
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
    if (s->follow && pointer_monitor(s) != s->monitor)
        send_event(s, (RuneOverlayEvent){.kind = RuneOverlayMonitor});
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
                      (s->observe_regions || (s->follow && gdk_display_get_n_monitors(s->display) > 1));
    if (!needed) {
        if (s->watch) { g_source_remove(s->watch); s->watch = 0; }
        if (s->motion_display) { XCloseDisplay(s->motion_display); s->motion_display = NULL; }
        return;
    }
    if (s->motion_display) return;
    Display *d = XOpenDisplay(gdk_display_get_name(s->display));
    if (!d) return;
    int opcode, first, error, major = 2, minor = 0;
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
RuneLinuxOverlay *rune_overlay_new(const char *name, int allow_xwayland, void *context, RuneOverlayDispatch dispatch) {
    const char *driver = SDL_GetCurrentVideoDriver();
    gboolean wayland = driver && strcmp(driver, "wayland") == 0;
    if (!gdk_display_get_default()) gdk_set_allowed_backends(wayland ? "wayland,x11" : "x11,wayland");
    if (!gtk_init_check(NULL, NULL)) { fail("GTK could not connect to the Linux desktop"); return NULL; }
    GdkDisplay *display = gdk_display_get_default();
    RuneOverlayBackend backend = RuneOverlayX11;
    if (wayland && GDK_IS_WAYLAND_DISPLAY(display) && load_layer()) backend = RuneOverlayLayer;
    else if (wayland) {
        if (!allow_xwayland || !(display = fallback_xdisplay()) || !GDK_IS_X11_DISPLAY(display)) {
            fail("Wayland overlay requires zwlr_layer_shell_v1 and gtk-layer-shell or an eligible XWayland fallback"); return NULL;
        }
        backend = RuneOverlayXWayland;
    } else if (!GDK_IS_X11_DISPLAY(display)) { fail("GTK and SDL must connect to the same X11 desktop"); return NULL; }
    GdkScreen *screen = gdk_display_get_default_screen(display);
    GdkVisual *rgba = gdk_screen_get_rgba_visual(screen);
    if (!rgba) { fail("The Linux overlay display has no alpha-capable visual"); return NULL; }
    if (backend != RuneOverlayLayer) {
        int event, error, major, minor;
        Display *x = GDK_DISPLAY_XDISPLAY(display);
        if (!XShapeQueryExtension(x, &event, &error) || !XShapeQueryVersion(x, &major, &minor) ||
            (major == 1 && minor < 1)) { fail("X11 overlay input requires X Shape 1.1"); return NULL; }
    }
    RuneLinuxOverlay *s = g_new0(RuneLinuxOverlay, 1);
    s->context = context; s->dispatch = dispatch; s->display = display; s->backend = backend;
    s->level = 25;
    s->layer_value = 3;
    if (backend == RuneOverlayXWayland && s->display == owned_xdisplay) ++fallback_users;
    s->window = gtk_window_new(backend == RuneOverlayLayer ? GTK_WINDOW_TOPLEVEL : GTK_WINDOW_POPUP);
    GtkWindow *window = GTK_WINDOW(s->window);
    gtk_window_set_screen(window, screen);
    gtk_widget_set_visual(s->window, rgba);
    gtk_window_set_title(window, name);
    gtk_window_set_decorated(window, FALSE);
    gtk_window_set_resizable(window, FALSE);
    gtk_window_set_accept_focus(window, FALSE);
    gtk_window_set_focus_on_map(window, FALSE);
    gtk_window_set_skip_taskbar_hint(window, TRUE);
    gtk_window_set_skip_pager_hint(window, TRUE);
    gtk_widget_set_app_paintable(s->window, TRUE);
    if (backend == RuneOverlayLayer) {
        layer.init(window); layer.set_namespace(window, name); layer.set_layer(window, 3);
        layer.set_zone(window, 0); layer.set_keyboard(window, 0);
    } else { gtk_window_set_keep_above(window, TRUE); gtk_window_set_type_hint(window, GDK_WINDOW_TYPE_HINT_NOTIFICATION); }
    s->area = gtk_gl_area_new();
    gtk_gl_area_set_required_version(GTK_GL_AREA(s->area), 3, 3);
    gtk_gl_area_set_has_alpha(GTK_GL_AREA(s->area), TRUE);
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
    if (host_count++ == 0) rune_linux_register_gl_reset(clear_gl_context);
    rune_overlay_input(s, FALSE, NULL, 0);
    return s;
}
RuneOverlayBackend rune_overlay_backend(RuneLinuxOverlay *s) { return s->backend; }
uint32_t rune_overlay_xid(RuneLinuxOverlay *s) {
    GdkWindow *w = gtk_widget_get_window(s->window);
    return GDK_IS_X11_WINDOW(w) ? (uint32_t)gdk_x11_window_get_xid(w) : 0;
}
int rune_overlay_has_keys(RuneLinuxOverlay *s) { return s->backend == RuneOverlayX11 ||
    (s->backend == RuneOverlayLayer && layer.version && layer.version() >= 4); }
int rune_overlay_supports_idle_inhibit(RuneLinuxOverlay *s) {
    if (!s || s->backend != RuneOverlayLayer) return 0;
    idle_ensure_registry(s);
    return s->idle_manager_name != 0 ? 1 : 0;
}
int rune_overlay_set_inhibit_idle(RuneLinuxOverlay *s, int inhibit) {
    if (!s || s->backend != RuneOverlayLayer) return 0;
    s->idle_inhibit_requested = inhibit ? 1 : 0;
    idle_ensure_registry(s);
    int supported = s->idle_manager_name != 0 ? 1 : 0;
    if (s->closing || !inhibit) {
        if (s->idle_inhibitor) {
            idle_destroy_inhibitor(s);
            gdk_display_flush(s->display);
        }
        return supported;
    }
    if (s->idle_inhibitor) return supported;
    if (!s->mapped || !supported) return supported;
    if (!s->idle_manager && s->idle_registry && s->idle_manager_name) {
        s->idle_manager = wl_registry_bind(s->idle_registry, s->idle_manager_name,
                                           &rune_idle_inhibit_manager_interface, 1);
    }
    if (!s->idle_manager) return supported;
    GdkWindow *w = gtk_widget_get_window(s->window);
    struct wl_surface *surface = w ? gdk_wayland_window_get_wl_surface(w) : NULL;
    if (!surface) return supported;
    s->idle_inhibitor = wl_proxy_marshal_flags(s->idle_manager, RUNE_IDLE_MGR_CREATE_INHIBITOR,
                                               &rune_idle_inhibitor_interface,
                                               wl_proxy_get_version(s->idle_manager), 0, NULL, surface);
    if (s->idle_inhibitor) gdk_display_flush(s->display);
    return supported;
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
void *rune_overlay_gl_proc(const char *name) { return (void *)eglGetProcAddress(name); }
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
    } else {
        GdkRectangle m = {0};
        if (s->monitor) gdk_monitor_get_geometry(s->monitor, &m);
        gtk_window_move(GTK_WINDOW(s->window), (int)CLAMP((gint64)m.x + r.x, G_MININT, G_MAXINT),
                        (int)CLAMP((gint64)m.y + r.y, G_MININT, G_MAXINT));
    }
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
        if (s->outside) layer.set_layer(GTK_WINDOW(s->outside), g->layer);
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
int rune_overlay_monitor_index(RuneLinuxOverlay *s) {
    int count = gdk_display_get_n_monitors(s->display);
    for (int i = 0; s->monitor && i < count; i++)
        if (gdk_display_get_monitor(s->display, i) == s->monitor) return i;
    return -1;
}
int rune_overlay_pointer_local(RuneLinuxOverlay *s, double *x, double *y) {
    if (s->backend == RuneOverlayLayer || !s->monitor) return 0;
    GdkSeat *seat = gdk_display_get_default_seat(s->display);
    GdkDevice *mouse = seat ? gdk_seat_get_pointer(seat) : NULL;
    if (!mouse) return 0;
    int px, py;
    gdk_device_get_position(mouse, NULL, &px, &py);
    GdkRectangle m = {0};
    gdk_monitor_get_geometry(s->monitor, &m);
    if (px < m.x || py < m.y || px >= m.x + m.width || py >= m.y + m.height) return 0;
    *x = px - m.x; *y = py - m.y;
    return 1;
}
/* Outside-press catcher: a transparent, bufferless-content gtk-layer-shell window on the
 * overlay's layer anchored to all edges with exclusive zone -1 and no keyboard, whose input
 * region is the output minus the caller's holes (`platform/layer_shell/outside.rs`). */
int rune_overlay_supports_outside(RuneLinuxOverlay *s) { return s && s->backend == RuneOverlayLayer; }
static gboolean outside_draw(GtkWidget *widget, cairo_t *cr, gpointer data) {
    (void)widget; (void)data;
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source_rgba(cr, 0, 0, 0, 0);
    cairo_paint(cr);
    return TRUE;
}
static gboolean outside_event(GtkWidget *widget, GdkEvent *e, gpointer data) {
    (void)widget;
    RuneLinuxOverlay *s = data;
    RuneOverlayEvent ev = {0};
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
    if (!rune_overlay_supports_outside(s) || s->closing) return 0;
    if (s->outside) return 1;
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
    layer.set_layer(w, s->layer_value);
    for (int i = 0; i < 4; ++i) { layer.set_anchor(w, i, TRUE); layer.set_margin(w, i, 0); }
    layer.set_zone(w, -1);
    layer.set_keyboard(w, 0);
    GdkMonitor *m = monitor_index >= 0 && monitor_index < gdk_display_get_n_monitors(s->display)
        ? gdk_display_get_monitor(s->display, monitor_index) : s->monitor;
    if (m) layer.set_monitor(w, m);
    gtk_widget_add_events(widget, GDK_POINTER_MOTION_MASK | GDK_ENTER_NOTIFY_MASK | GDK_LEAVE_NOTIFY_MASK |
        GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK | GDK_TOUCH_MASK | GDK_STRUCTURE_MASK);
    g_signal_connect(widget, "draw", G_CALLBACK(outside_draw), s);
    g_signal_connect(widget, "event", G_CALLBACK(outside_event), s);
    gtk_widget_realize(widget);
    /* Empty input region until the first configure maps the catcher. */
    cairo_region_t *empty = cairo_region_create();
    gtk_widget_input_shape_combine_region(widget, empty);
    cairo_region_destroy(empty);
    s->outside = widget;
    gtk_widget_show(widget);
    return 1;
}
int rune_overlay_outside_map(RuneLinuxOverlay *s, const RuneOverlayRect *rects, int count) {
    if (!s->outside) return 0;
    cairo_region_t *region = cairo_region_create();
    for (int i = 0; i < count; i++) {
        cairo_rectangle_int_t r = {rects[i].x, rects[i].y, rects[i].width, rects[i].height};
        cairo_region_union_rectangle(region, &r);
    }
    gtk_widget_input_shape_combine_region(s->outside, region);
    cairo_region_destroy(region);
    /* Commit the catcher's input region alone without waiting for a repaint. */
    GdkWindow *w = gtk_widget_get_window(s->outside);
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
    gtk_widget_queue_draw(s->outside);
    gdk_display_flush(s->display);
    return 1;
}
void rune_overlay_outside_destroy(RuneLinuxOverlay *s) {
    if (!s || !s->outside) return;
    GtkWidget *widget = s->outside;
    s->outside = NULL;
    g_signal_handlers_disconnect_by_data(widget, s);
    gtk_widget_destroy(widget);
    gdk_display_flush(s->display);
}
void rune_overlay_input(RuneLinuxOverlay *s, int all, const RuneOverlayRect *rects, int count) {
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
    gtk_window_set_accept_focus(GTK_WINDOW(s->window), TRUE);
    if (s->backend == RuneOverlayLayer) {
        layer.set_keyboard(GTK_WINDOW(s->window), 2); /* OnDemand */
    } else {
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
    s->mapped = FALSE;
    s->touch = NULL;
    shown_x11 = g_list_remove(shown_x11, s);
    watch_pointer(s);
    if (s->idle_inhibitor) idle_destroy_inhibitor(s);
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
    return G_SOURCE_REMOVE;
}
void rune_overlay_show(RuneLinuxOverlay *s, int show, double seconds) {
    if (s->fade) { gtk_widget_remove_tick_callback(s->window, s->fade); s->fade = 0; }
    s->opacity_from = s->mapped ? gtk_widget_get_opacity(s->window) : 0;
    s->opacity_to = show ? 1 : 0;
    if (show) {
        if (seconds > 0) gtk_widget_set_opacity(s->window, s->opacity_from);
        s->mapped = TRUE;
        gtk_widget_show(s->window);
        restack(s);
        watch_pointer(s);
        if (s->idle_inhibit_requested) rune_overlay_set_inhibit_idle(s, 1);
        rune_overlay_redraw(s);
    }
    if (seconds > 0 && s->mapped && s->opacity_from != s->opacity_to) {
        s->fade_start = g_get_monotonic_time(); s->fade_length = seconds;
        s->fade = gtk_widget_add_tick_callback(s->window, fade_tick, s, NULL);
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
void rune_overlay_pump(void) { if (host_count) for (int i = 0; i < 32 && g_main_context_iteration(NULL, FALSE); ++i) {} }
void rune_overlay_free(RuneLinuxOverlay *s) {
    if (!s) return;
    s->closing = TRUE;
    shown_x11 = g_list_remove(shown_x11, s);
    if (s->timer) g_source_remove(s->timer);
    if (s->gpu_timer) g_source_remove(s->gpu_timer);
    if (s->fade) gtk_widget_remove_tick_callback(s->window, s->fade);
    s->mapped = FALSE; watch_pointer(s);
    if (s->input) cairo_region_destroy(s->input);
    if (s->monitor) { g_signal_handler_disconnect(s->monitor, s->geometry_signal); g_object_unref(s->monitor); }
    g_signal_handler_disconnect(s->display, s->monitors_signal);
    g_signal_handler_disconnect(s->display, s->removed_signal);
    idle_teardown(s);
    rune_overlay_outside_destroy(s);
    gtk_widget_destroy(s->window);
    gdk_display_flush(s->display);
    if (s->backend == RuneOverlayXWayland && s->display == owned_xdisplay && --fallback_users == 0) {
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
