// SPDX-License-Identifier: MIT
#if defined(__linux__) && !defined(__ANDROID__)
#include "services_internal.h"
#include <gtk/gtk.h>
#include <gdk/gdkwayland.h>

/* GTK owns the destination protocol for its windows. A hover requests only
   URI lists. Text is read once an accepted gesture actually drops. */
struct RuneOverlayDrop {
    GtkWidget *widget;
    void *owner;
    RuneOverlayDropDispatch dispatch;
    GdkDragContext *drag;
    GdkAtom target, alternate;
    GBytes *uris;
    const uint8_t *fallback;
    size_t fallback_size;
    guint time, leave_idle;
    int x, y;
    gboolean text, requested, entered, dropping, awaiting, wayland;
};

static unsigned operations(GdkDragAction actions) {
    return (actions & GDK_ACTION_COPY ? 1u : 0u) |
           (actions & GDK_ACTION_MOVE ? 2u : 0u) |
           (actions & GDK_ACTION_LINK ? 4u : 0u) |
           (actions & GDK_ACTION_ASK ? 16u : 0u);
}

static GdkDragAction deliver(RuneOverlayDrop *d, int phase, const uint8_t *bytes, size_t size) {
    GdkModifierType mods = 0;
    GdkDevice *device = gdk_drag_context_get_device(d->drag);
    GdkWindow *window = gtk_widget_get_window(d->widget);
    if (window && device) gdk_window_get_device_position(window, device, NULL, NULL, &mods);
    unsigned allowed = operations(gdk_drag_context_get_actions(d->drag));
    if (!d->wayland) allowed &= ~16u;
    GdkDragAction selected = gdk_drag_context_get_selected_action(d->drag);
    if (!selected) selected = gdk_drag_context_get_suggested_action(d->drag);
    RuneOverlayDropEvent event = {
        .phase = phase, .x = d->x, .y = d->y, .text = d->text,
        .allowed = allowed, .selected = operations(selected) & allowed,
        .shift = !!(mods & GDK_SHIFT_MASK), .control = !!(mods & GDK_CONTROL_MASK),
        .alt = !!(mods & GDK_MOD1_MASK), .logo = !!(mods & GDK_SUPER_MASK),
        .bytes = bytes, .count = size,
        .has_alternate_text = d->alternate != GDK_NONE,
        .alternate_text = phase == RuneGtkDropCommit ? d->fallback : NULL,
        .alternate_count = phase == RuneGtkDropCommit ? d->fallback_size : 0
    };
    unsigned action = d->dispatch(d->owner, &event) & allowed;
    if (action & 1) return GDK_ACTION_COPY;
    if (action & 2) return GDK_ACTION_MOVE;
    if (action & 4) return GDK_ACTION_LINK;
    if (action & 16) return GDK_ACTION_ASK;
    return 0;
}

static void cancel_leave(RuneOverlayDrop *d) {
    if (d->leave_idle) g_source_remove(d->leave_idle);
    d->leave_idle = 0;
}

static void reset(RuneOverlayDrop *d) {
    cancel_leave(d);
    g_clear_object(&d->drag);
    d->entered = d->requested = d->dropping = d->text = FALSE;
    d->target = d->alternate = GDK_NONE;
    d->awaiting = FALSE;
    g_clear_pointer(&d->uris, g_bytes_unref);
    d->fallback = NULL;
    d->fallback_size = 0;
}

static gboolean flush_leave(gpointer data) {
    RuneOverlayDrop *d = data;
    d->leave_idle = 0;
    if (d->entered) deliver(d, RuneGtkDropLeave, NULL, 0);
    reset(d);
    return G_SOURCE_REMOVE;
}

static void leave(GtkWidget *widget, GdkDragContext *context, guint time, gpointer data) {
    (void)widget; (void)time;
    RuneOverlayDrop *d = data;
    if (context != d->drag || d->dropping || d->leave_idle) return;
    /* GTK also emits drag-leave immediately before drag-drop. Keep that
       same offer, its feedback and its drag ID until dispatch returns. */
    d->leave_idle = g_idle_add_full(G_PRIORITY_HIGH_IDLE, flush_leave, d, NULL);
}

static void finish(RuneOverlayDrop *d, GdkDragAction action) {
    GdkDragContext *context = g_object_ref(d->drag);
    guint when = d->time;
    reset(d);
    gtk_drag_finish(context, action != 0, action == GDK_ACTION_MOVE, when);
    g_object_unref(context);
}

void rune_linux_overlay_drop_finish(RuneOverlayDrop *d, uint32_t operation) {
    if (!d || !d->awaiting || !d->drag) return;
    GdkDragAction action = operation == 1 ? GDK_ACTION_COPY : operation == 2 ? GDK_ACTION_MOVE : 0;
    action &= gdk_drag_context_get_actions(d->drag);
    /* wl_data_offer.finish cannot follow a selected Ask action. Send the
       concrete operation first, or reject if the request was cancelled. */
    gdk_drag_status(d->drag, action, d->time);
    finish(d, action);
}

static void received(GtkWidget *widget, GdkDragContext *context, gint x, gint y,
                     GtkSelectionData *selection, guint info, guint time, gpointer data) {
    (void)widget; (void)x; (void)y; (void)info; (void)time;
    RuneOverlayDrop *d = data;
    if (context != d->drag || !d->requested ||
        gtk_selection_data_get_target(selection) != d->target) return;
    d->requested = FALSE;
    int size = gtk_selection_data_get_length(selection);
    const uint8_t *bytes = gtk_selection_data_get_data(selection);
    uint8_t *text = NULL;
    if (size < 1 || size > (int)RUNE_CLIPBOARD_LIMIT) bytes = NULL;
    if (bytes && (d->text || d->uris)) {
        bytes = text = gtk_selection_data_get_text(selection);
        size = text ? (int)strlen((const char *)text) : 0;
    }
    if (d->uris) {
        /* A file target takes precedence. Keep both representations for
           nested targets and let the runtime resolve the tree once. */
        if (bytes && size > 0 && size <= (int)RUNE_CLIPBOARD_LIMIT) {
            d->fallback = bytes;
            d->fallback_size = (size_t)size;
        }
        gsize n;
        bytes = g_bytes_get_data(d->uris, &n);
        size = (int)n;
    } else if (d->alternate != GDK_NONE && (!bytes || d->dropping)) {
        d->target = d->alternate;
        if (bytes) {
            d->uris = g_bytes_new(bytes, (gsize)size);
        } else {
            d->text = TRUE;
            d->alternate = GDK_NONE;
        }
        if (d->dropping) {
            d->requested = TRUE;
            gtk_drag_get_data(d->widget, context, d->target, d->time);
            return;
        }
        d->entered = TRUE;
        gdk_drag_status(context, deliver(d, RuneGtkDropEnter, NULL, 0), d->time);
        return;
    }
    GdkDragAction action = 0;
    if (bytes && size > 0 && size <= (int)RUNE_CLIPBOARD_LIMIT) {
        if (!d->entered) {
            d->entered = TRUE;
            action = deliver(d, RuneGtkDropEnter, d->text ? NULL : bytes, d->text ? 0 : (size_t)size);
        }
        if (d->dropping) action = deliver(d, RuneGtkDropCommit, bytes, (size_t)size);
    } else if (d->entered) {
        d->entered = FALSE;
        deliver(d, RuneGtkDropLeave, NULL, 0);
    }
    d->fallback = NULL;
    d->fallback_size = 0;
    g_clear_pointer(&d->uris, g_bytes_unref);
    g_free(text);
    if (!d->dropping) gdk_drag_status(context, action, d->time);
    else if (action == GDK_ACTION_ASK) d->awaiting = TRUE;
    else finish(d, action);
}

static gboolean route(RuneOverlayDrop *d, GdkDragContext *drag, gint x, gint y, guint time, gboolean dropping) {
    if (d->awaiting && d->drag != drag) {
        deliver(d, RuneGtkDropCancel, NULL, 0);
        rune_linux_overlay_drop_finish(d, 0);
    }
    if (d->dropping) return FALSE;
    cancel_leave(d);
    if (d->drag != drag) {
        if (d->drag) flush_leave(d);
        d->target = gtk_drag_dest_find_target(d->widget, drag, NULL);
        if (d->target == GDK_NONE) return FALSE;
        d->text = d->target != gdk_atom_intern_static_string("text/uri-list");
        if (!d->text) {
            GdkAtom utf8 = gdk_atom_intern_static_string("text/plain;charset=utf-8");
            GdkAtom unicode = gdk_atom_intern_static_string("UTF8_STRING");
            for (GList *it = gdk_drag_context_list_targets(drag); it; it = it->next) {
                GdkAtom atom = it->data;
                if (atom == utf8) { d->alternate = utf8; break; }
                if (atom == unicode || (d->alternate == GDK_NONE && atom != d->target &&
                                        gtk_targets_include_text(&atom, 1))) d->alternate = atom;
            }
        }
        d->drag = g_object_ref(drag);
    }
    d->time = time;
    d->x = x;
    d->y = y;
    d->dropping = dropping;
    if (dropping || (!d->text && !d->entered)) {
        if (!d->requested) {
            d->requested = TRUE;
            gtk_drag_get_data(d->widget, drag, d->target, time);
        }
    } else {
        GdkDragAction action = deliver(d, d->entered ? RuneGtkDropMove : RuneGtkDropEnter, NULL, 0);
        d->entered = TRUE;
        gdk_drag_status(drag, action, time);
    }
    return TRUE;
}
static gboolean motion(GtkWidget *widget, GdkDragContext *drag, gint x, gint y, guint time, gpointer data) {
    (void)widget;
    return route(data, drag, x, y, time, FALSE);
}
static gboolean drop(GtkWidget *widget, GdkDragContext *drag, gint x, gint y, guint time, gpointer data) {
    (void)widget;
    return route(data, drag, x, y, time, TRUE);
}
RuneOverlayDrop *rune_linux_overlay_drop_open(void *gtk_window, void *owner, RuneOverlayDropDispatch dispatch) {
    if (!gtk_window || !GTK_IS_WINDOW(gtk_window) || !dispatch) return NULL;
    RuneOverlayDrop *d = g_new0(RuneOverlayDrop, 1);
    d->widget = gtk_window;
    d->owner = owner;
    d->dispatch = dispatch;
    d->wayland = GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(d->widget));
    gtk_drag_dest_set(d->widget, 0, NULL, 0, GDK_ACTION_COPY | GDK_ACTION_MOVE | GDK_ACTION_LINK |
                      (d->wayland ? GDK_ACTION_ASK : 0));
    gtk_drag_dest_add_uri_targets(d->widget);
    gtk_drag_dest_add_text_targets(d->widget);
    g_signal_connect(d->widget, "drag-motion", G_CALLBACK(motion), d);
    g_signal_connect(d->widget, "drag-leave", G_CALLBACK(leave), d);
    g_signal_connect(d->widget, "drag-drop", G_CALLBACK(drop), d);
    g_signal_connect(d->widget, "drag-data-received", G_CALLBACK(received), d);
    return d;
}
void rune_linux_overlay_drop_close(RuneOverlayDrop *d) {
    if (!d) return;
    g_signal_handlers_disconnect_by_data(d->widget, d);
    if (d->awaiting) rune_linux_overlay_drop_finish(d, 0);
    else if (d->dropping) finish(d, 0);
    else reset(d);
    gtk_drag_dest_unset(d->widget);
    g_free(d);
}
#endif
