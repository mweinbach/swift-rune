#if defined(__linux__) && !defined(__ANDROID__)
#include "linux_drag_internal.h"
#include "services_internal.h"
#include <SDL.h>
#include <SDL_syswm.h>
#include <gdk/gdkx.h>
#include <gtk/gtk.h>
#include "x11_drag_icon.h"
#include <stdlib.h>
#include <string.h>

/* GTK manages the XDND selection, including incremental transfers, protocol
   negotiation, pointer/keyboard grabs, target acknowledgement and timeout.
   SDL windows use invisible sources. GTK overlays use their own window,
   including its Wayland seat, active contact and layer-shell surface. */
typedef struct {
    RuneLinuxDrag base;
    GtkWidget *widget;
    GdkDisplay *previous_default;
    gulong display_watch;
    GdkDragContext *context;
    Window window;
    Display *display;
    uint32_t window_id;
    const RuneMimeData *offered;
    int within_app, result, failed, owns_button, dropped, overlay;
} X11Drag;

/* Window registration, GDK callbacks and polling run on the SDL host thread. */
static GSList *windows;

/* After a GDK grab SDL2 can miss motion on re-entry and stamp its next
   mouse buttons with stale coordinates. SDL reports each core XButtonEvent
   just before translating it. Match the original record to the queued
   button; a later global cursor query could observe a different event. */
static struct {
    X11Drag *owner;
    SDL_threadID thread;
    XButtonEvent button;
    Uint32 window_id;
    Uint8 previous_state;
    int pressed;
} recovery;

static int SDLCALL recover_position(void *unused, SDL_Event *event);

static void stop_recovery(void) {
    if (!recovery.owner) return;
    SDL_DelEventWatch(recover_position, NULL);
    if (recovery.previous_state == SDL_DISABLE) SDL_EventState(SDL_SYSWMEVENT, SDL_DISABLE);
    recovery.owner = NULL;
}

static int SDLCALL recover_position(void *unused, SDL_Event *event) {
    (void)unused;
    if (event->type != SDL_SYSWMEVENT && event->type != SDL_MOUSEBUTTONDOWN &&
        event->type != SDL_MOUSEBUTTONUP && event->type != SDL_MOUSEMOTION) return 1;
    if (SDL_ThreadID() != recovery.thread) return 1;
    if (event->type == SDL_SYSWMEVENT) {
        recovery.button.type = 0;
        if (event->syswm.msg->subsystem != SDL_SYSWM_X11) return 1;
        XEvent *native = &event->syswm.msg->msg.x11.event;
        if (native->type != ButtonPress && native->type != ButtonRelease) return 1;
        for (GSList *p = windows; p; p = p->next) {
            X11Drag *window = p->data;
            if (window->window == native->xbutton.window && window->display == native->xbutton.display) {
                recovery.button = native->xbutton;
                recovery.window_id = window->window_id;
                break;
            }
        }
    } else if (event->type == SDL_MOUSEMOTION) {
        if (recovery.pressed && recovery.window_id == event->motion.windowID) stop_recovery();
    } else if (recovery.button.type == (event->type == SDL_MOUSEBUTTONDOWN ? ButtonPress : ButtonRelease) &&
               recovery.window_id == event->button.windowID) {
        unsigned button = recovery.button.button;
        if (button >= 8) button -= 8 - SDL_BUTTON_X1;
        else if (button >= 4) return 1;  /* X11 wheel events are separate in SDL. */
        if (button != event->button.button) return 1;
        int current = event->button.x == recovery.button.x && event->button.y == recovery.button.y;
        event->button.x = recovery.button.x;
        event->button.y = recovery.button.y;
        recovery.button.type = 0;
        if (event->type == SDL_MOUSEBUTTONDOWN) recovery.pressed = 1;
        else if (recovery.pressed && current) stop_recovery();
    }
    return 1;
}

static void start_recovery(X11Drag *drag) {
    stop_recovery();
    recovery.owner = drag;
    recovery.thread = SDL_ThreadID();
    recovery.button.type = 0;
    recovery.pressed = 0;
    recovery.previous_state = SDL_EventState(SDL_SYSWMEVENT, SDL_ENABLE);
    SDL_AddEventWatch(recover_position, NULL);
}

static int own_destination(X11Drag *drag, GdkDragContext *context) {
    if (drag->within_app) return 0;
    GdkWindow *dest = gdk_drag_context_get_dest_window(context);
    if (!dest) return 0;
    if (!GDK_IS_X11_WINDOW(dest)) {
        gpointer local = NULL;
        gdk_window_get_user_data(dest, &local);
        return local != NULL;
    }
    Window destination = GDK_WINDOW_XID(dest);
    for (GSList *p = windows; p; p = p->next) {
        X11Drag *window = p->data;
        if (window->window == destination && window->display && drag->display &&
            !strcmp(DisplayString(window->display), DisplayString(drag->display))) return 1;
    }
    return 0;
}

/* XDS v0 advertises a leaf name on the actual GDK XDND source window.
   A supporting file manager replaces it with the destination URI and asks
   for the selection. Invalid requests must allow a normal URI-list fallback. */
static GdkAtom direct_save_target(void) { return gdk_atom_intern_static_string("XdndDirectSave0"); }
static GdkAtom text_plain(void) { return gdk_atom_intern_static_string("text/plain"); }
static void advertise_save(X11Drag *drag) {
    if (!drag->offered || !drag->offered->save) return;
    GdkWindow *window = gdk_drag_context_get_source_window(drag->context);
    const gchar *name = drag->offered->save_name;
    if (window) gdk_property_change(window, direct_save_target(), text_plain(), 8,
                                    GDK_PROP_MODE_REPLACE, (const guchar *)name, (gint)strlen(name));
}
static void perform_save(const RuneMimeData *offer, GdkDragContext *context, GtkSelectionData *selection) {
    GdkWindow *window = gdk_drag_context_get_source_window(context);
    guchar status = 'F', *uri = NULL;
    gint format = 0, size = 0;
    GdkAtom type;
    if (window && offer->save && gdk_property_get(window, direct_save_target(), GDK_NONE, 0,
            4097, FALSE, &type, &format, &size, &uri)
            && uri && format == 8 && size > 0 && size <= 4096)
        status = offer->save(offer->context, uri, (size_t)size);
    g_free(uri);
    gtk_selection_data_set(selection, text_plain(), 8, &status, 1);
}

static void send_data(GtkWidget *widget, GdkDragContext *context,
                      GtkSelectionData *selection, guint index, guint time, gpointer user) {
    (void)widget; (void)time;
    X11Drag *drag = user;
    if (!drag->offered || own_destination(drag, context)) return;
    if (gtk_selection_data_get_target(selection) == direct_save_target()) {
        perform_save(drag->offered, context, selection);
        return;
    }
    size_t size = 0;
    const uint8_t *bytes = rune_mime_bytes(drag->offered, index, &size);
    const char *type = rune_mime_type(drag->offered, index);
    if (!bytes || !type || size > G_MAXINT) return;
    if (!strcmp(type, "text/plain;charset=utf-8"))
        gtk_selection_data_set_text(selection, (const gchar *)bytes, (gint)size);
    else
        gtk_selection_data_set(selection, gtk_selection_data_get_target(selection), 8, bytes, (gint)size);
}

static gboolean drag_failed(GtkWidget *widget, GdkDragContext *context, GtkDragResult result, gpointer user) {
    (void)widget; (void)context;
    X11Drag *drag = user;
    drag->failed = 1;
    drag->result = result == GTK_DRAG_RESULT_USER_CANCELLED ? RUNE_DRAG_ESCAPED
        : (result == GTK_DRAG_RESULT_NO_TARGET || drag->dropped) ? RUNE_DRAG_NOT_ACCEPTED : 0;
    return FALSE;
}

static void release_sdl_button(X11Drag *drag) {
    if (!drag->owns_button) return;
    drag->owns_button = 0;
    start_recovery(drag);
    int x, y;
    if (!(SDL_GetMouseState(&x, &y) & SDL_BUTTON_LMASK)) return;
    /* GDK consumes the physical release while its drag grab is active.
       Return it to SDL's local X event queue to clear SDL's pressed state
       and release its normal capture before the next click. */
    XEvent event = {0};
    event.xbutton.type = ButtonRelease;
    event.xbutton.display = drag->display;
    event.xbutton.window = drag->window;
    event.xbutton.root = DefaultRootWindow(drag->display);
    event.xbutton.same_screen = True;
    event.xbutton.button = Button1;
    event.xbutton.state = Button1Mask;
    event.xbutton.x = x;
    event.xbutton.y = y;
    /* GDK may have taken the pointer across a window boundary. SDL ignores
       grab-induced LeaveNotify events and can retain the old window/position;
       restore the missed crossing after releasing SDL's grab. */
    Window root, child;
    int root_x, root_y, client_x, client_y;
    unsigned int mask;
    if (XQueryPointer(drag->display, drag->window, &root, &child,
                      &root_x, &root_y, &client_x, &client_y, &mask)) {
        XWindowAttributes bounds;
        if (XGetWindowAttributes(drag->display, drag->window, &bounds) &&
            (client_x < 0 || client_y < 0 || client_x >= bounds.width || client_y >= bounds.height)) {
            XEvent crossed = {0};
            crossed.xcrossing.type = LeaveNotify;
            crossed.xcrossing.display = drag->display;
            crossed.xcrossing.window = drag->window;
            crossed.xcrossing.root = root;
            crossed.xcrossing.x = client_x;
            crossed.xcrossing.y = client_y;
            crossed.xcrossing.x_root = root_x;
            crossed.xcrossing.y_root = root_y;
            crossed.xcrossing.same_screen = True;
            crossed.xcrossing.mode = NotifyNormal;
            crossed.xcrossing.detail = NotifyNonlinear;
            XPutBackEvent(drag->display, &crossed);
        }
    }
    XPutBackEvent(drag->display, &event);
}

static void drop_performed(GdkDragContext *context, guint time, gpointer user) {
    (void)context; (void)time;
    ((X11Drag *)user)->dropped = 1;
    release_sdl_button(user);
}

/* GTK 3's managed X11 DND looks up drop targets on the process default
   screen. Select the source display for the native drag and put the previous
   display back when the operation finishes. */
static void default_display_changed(GdkDisplayManager *manager, GParamSpec *spec, gpointer user) {
    (void)spec;
    X11Drag *drag = user;
    if (drag->context && gdk_display_manager_get_default_display(manager) != gtk_widget_get_display(drag->widget))
        gtk_drag_cancel(drag->context);
}

static void restore_display(X11Drag *drag) {
    if (!drag->previous_default) return;
    GdkDisplayManager *manager = gdk_display_manager_get();
    if (drag->display_watch) {
        g_signal_handler_disconnect(manager, drag->display_watch);
        drag->display_watch = 0;
    }
    GdkDisplay *previous = drag->previous_default;
    drag->previous_default = NULL;
    if (!gdk_display_is_closed(previous) &&
        gdk_display_manager_get_default_display(manager) == gtk_widget_get_display(drag->widget))
        gdk_display_manager_set_default_display(manager, previous);
    g_object_unref(previous);
}

static void drag_ended(GtkWidget *widget, GdkDragContext *context, gpointer user) {
    (void)widget;
    X11Drag *drag = user;
    release_sdl_button(drag);
    g_signal_handlers_disconnect_by_func(context, G_CALLBACK(drop_performed), drag);
    if (drag->offered && drag->offered->save) {
        GdkWindow *window = gdk_drag_context_get_source_window(context);
        if (window) gdk_property_delete(window, direct_save_target());
    }
    if (!drag->failed) drag->result = RUNE_DRAG_NOT_ACCEPTED;
    /* On GTK3 Wayland, dnd_finished drives drag-end even though the
       X11-style drop_succeeded flag remains false. A native drop must
       still have been performed and not cancelled by the compositor. */
    int wayland_drop = drag->overlay && !drag->display && drag->dropped;
    if (!drag->failed && !own_destination(drag, context) &&
        (wayland_drop || gdk_drag_drop_succeeded(context))) {
        switch (gdk_drag_context_get_selected_action(context)) {
        case GDK_ACTION_COPY: drag->result = 1; break;
        case GDK_ACTION_MOVE: drag->result = 2; break;
        case GDK_ACTION_LINK: drag->result = 4; break;
        default: break;
        }
    }
    drag->offered = NULL;
    drag->context = NULL;
    restore_display(drag);
}

static int ensure_widget(X11Drag *drag) {
    if (drag->widget) return 1;
    /* Register GtkWidget signals before GTK installs its accessibility hooks. */
    gpointer widget_class = g_type_class_ref(GTK_TYPE_WIDGET);
    gboolean ready = gtk_init_check(NULL, NULL);
    g_type_class_unref(widget_class);
    if (!ready) return 0;
    /* An SDL XWayland client can share a process with GTK Wayland windows.
       Bind the drag widget to the X server that owns the source window. */
    const char *name = DisplayString(drag->display);
    GSList *displays = gdk_display_manager_list_displays(gdk_display_manager_get());
    GdkDisplay *display = NULL;
    for (GSList *entry = displays; entry; entry = entry->next) {
        GdkDisplay *candidate = entry->data;
        if (GDK_IS_X11_DISPLAY(candidate) && !strcmp(name, DisplayString(GDK_DISPLAY_XDISPLAY(candidate)))) {
            display = candidate;
            break;
        }
    }
    g_slist_free(displays);
    if (!display) display = gdk_display_open(name);
    if (!display || !GDK_IS_X11_DISPLAY(display)) return 0;
    drag->widget = gtk_invisible_new_for_screen(gdk_display_get_default_screen(display));
    gtk_widget_show(drag->widget);
    g_signal_connect(drag->widget, "drag-data-get", G_CALLBACK(send_data), drag);
    g_signal_connect(drag->widget, "drag-failed", G_CALLBACK(drag_failed), drag);
    g_signal_connect(drag->widget, "drag-end", G_CALLBACK(drag_ended), drag);
    return 1;
}

static int begin(RuneLinuxDrag *backend, const RuneMimeData *items, unsigned ops, int within_app) {
    X11Drag *drag = (X11Drag *)backend;
    if (drag->context || !rune_mime_count(items)) return 0;
    if (!drag->overlay && !(SDL_GetGlobalMouseState(NULL, NULL) & SDL_BUTTON_LMASK)) return 0;
    GdkDragAction actions = 0;
    if (ops & (1u | 8u)) actions |= GDK_ACTION_COPY;
    if (ops & 2u) actions |= GDK_ACTION_MOVE;
    if (ops & 4u) actions |= GDK_ACTION_LINK;
    if (ops & 16u) actions |= GDK_ACTION_ASK;
    if (!actions || !ensure_widget(drag)) return 0;
    GdkEvent *event = NULL;
    if (drag->overlay) {
        event = gtk_get_current_event();
        GdkModifierType state = 0;
        GdkWindow *source = event ? gdk_event_get_window(event) : NULL;
        if (!source || !gtk_widget_get_mapped(drag->widget) ||
            gdk_window_get_toplevel(source) != gtk_widget_get_window(drag->widget) ||
            (event->type != GDK_TOUCH_UPDATE &&
             !(event->type == GDK_MOTION_NOTIFY && gdk_event_get_state(event, &state) && (state & GDK_BUTTON1_MASK)))) {
            if (event) gdk_event_free(event);
            return 0;
        }
    }
    GtkTargetList *targets = gtk_target_list_new(NULL, 0);
    for (guint i = 0; i < rune_mime_count(items); ++i) {
        const char *type = rune_mime_type(items, i);
        gtk_target_list_add(targets, gdk_atom_intern(type, FALSE), 0, i);
    }

    /* Add GTK text aliases after explicit data so a custom text/plain value
       wins over the built-in fallback when both are present. */
    for (guint i = 0; i < rune_mime_count(items); ++i)
        if (!strcmp(rune_mime_type(items, i), RUNE_PLAIN)) gtk_target_list_add_text_targets(targets, i);

    /* A held button implicitly grabs the pointer on SDL's X connection. GDK
       owns a separate connection and must acquire that grab for the drag. */
    if (!drag->overlay) {
        SDL_CaptureMouse(SDL_FALSE);
        XUngrabPointer(drag->display, CurrentTime);
        XSync(drag->display, False);
    }
    drag->offered = items;
    drag->failed = drag->dropped = 0;
    drag->result = -1;
    drag->within_app = within_app;
    GdkDisplay *source_display = gtk_widget_get_display(drag->widget);
    GdkDisplayManager *manager = gdk_display_manager_get();
    GdkDisplay *previous = gdk_display_manager_get_default_display(manager);
    if (previous != source_display) {
        drag->previous_default = g_object_ref(previous);
        gdk_display_manager_set_default_display(manager, source_display);
        drag->display_watch = g_signal_connect(manager, "notify::default-display",
                                                G_CALLBACK(default_display_changed), drag);
    }
    drag->context = gtk_drag_begin_with_coordinates(drag->widget, targets, actions, 1, event, -1, -1);
    if (event) gdk_event_free(event);
    gtk_target_list_unref(targets);
    if (drag->context && backend->preview) rune_x11_drag_icon(drag->context, backend->preview);
    if (!drag->context) {
        restore_display(drag);
        drag->offered = NULL;
    } else {
        if (backend->direct_save) advertise_save(drag);
        drag->owns_button = !drag->overlay;
        g_signal_connect(drag->context, "drop-performed", G_CALLBACK(drop_performed), drag);
    }
    return drag->context != NULL;
}

static int poll(RuneLinuxDrag *backend) {
    X11Drag *drag = (X11Drag *)backend;
    // The overlay pump already owns GTK dispatch. Do not re-enter a Runtime
    // while it holds its state for a gesture callback.
    if (drag->overlay && drag->context) return -1;
    for (int i = 0; i < 32 && drag->context && g_main_context_iteration(NULL, FALSE); ++i) {}
    return drag->result;
}

static void destroy(RuneLinuxDrag *backend) {
    X11Drag *drag = (X11Drag *)backend;
    if (drag->context) {
        g_signal_handlers_disconnect_by_data(drag->context, drag);
        gtk_drag_cancel(drag->context);
    }
    if (recovery.owner == drag) stop_recovery();
    restore_display(drag);
    windows = g_slist_remove(windows, drag);
    if (drag->widget) {
        g_signal_handlers_disconnect_by_data(drag->widget, drag);
        if (!drag->overlay) gtk_widget_destroy(drag->widget);
    }
    free(drag);
}

RuneLinuxDrag *rune_linux_overlay_drag_open(void *gtk_window) {
    if (!gtk_window || !GTK_IS_WINDOW(gtk_window)) return NULL;
    GtkWidget *widget = gtk_window;
    GdkWindow *origin = gtk_widget_get_window(widget);
    if (!origin) return NULL;
    X11Drag *drag = calloc(1, sizeof *drag);
    if (!drag) return NULL;
    drag->base.begin = begin;
    drag->base.poll = poll;
    drag->base.destroy = destroy;
    drag->overlay = 1;
    drag->widget = widget;
    g_signal_connect(widget, "drag-data-get", G_CALLBACK(send_data), drag);
    g_signal_connect(widget, "drag-failed", G_CALLBACK(drag_failed), drag);
    g_signal_connect(widget, "drag-end", G_CALLBACK(drag_ended), drag);
    if (GDK_IS_X11_WINDOW(origin)) {
        drag->base.direct_save = 1;
        drag->display = GDK_WINDOW_XDISPLAY(origin);
        drag->window = GDK_WINDOW_XID(origin);
        windows = g_slist_prepend(windows, drag);
    }
    return &drag->base;
}

RuneLinuxDrag *rune_x11_drag_open(uint32_t window_id) {
    SDL_Window *window = SDL_GetWindowFromID(window_id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_X11) return NULL;
    X11Drag *drag = calloc(1, sizeof *drag);
    if (!drag) return NULL;
    drag->base.direct_save = 1;
    drag->base.begin = begin;
    drag->base.poll = poll;
    drag->base.destroy = destroy;
    drag->display = info.info.x11.display;
    drag->window = info.info.x11.window;
    drag->window_id = window_id;
    windows = g_slist_prepend(windows, drag);
    return &drag->base;
}
#endif
