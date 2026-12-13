// SPDX-License-Identifier: MIT
/* Native GtkWindow source and destination on a private X server. */
#include "RuneDesktopServices.h"
#include <X11/extensions/XTest.h>
#include <gtk/gtk.h>
#include <gdk/gdkx.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

static RuneLinuxDrag *driver;
static gboolean began, received, files, hovered, mixed;
static const char message[] = "overlay drag: π";
static const char uris[] = "file:///tmp/Overlay%20file\r\n";

static RuneMimeData *payload(void) {
    RuneMimeData *offer = rune_mime_create();
    assert(offer);
    if (files) assert(rune_mime_add(offer, "text/uri-list", (const uint8_t *)uris, sizeof uris - 1));
    if (!files || mixed) assert(rune_mime_add(offer, "text/plain;charset=utf-8", (const uint8_t *)message, sizeof message - 1));
    return offer;
}

static uint32_t on_drop(void *owner, const RuneOverlayDropEvent *event) {
    assert(owner == &driver);
    if (event->phase == RuneGtkDropLeave) return 0;
    assert(event->allowed == 1 && !!event->text == !files);
    if (event->phase == RuneGtkDropEnter) {
        hovered = TRUE;
        assert(!event->alternate_text && !event->alternate_count);
        assert(!!event->has_alternate_text == mixed);
        if (!files) assert(!event->bytes && !event->count);
        else assert(event->count == sizeof uris - 1 && !memcmp(event->bytes, uris, event->count));
    } else if (event->phase == RuneGtkDropCommit) {
        const char *expected = files ? uris : message;
        if (mixed) {
            assert(event->alternate_count == sizeof message - 1);
            assert(!memcmp(event->alternate_text, message, event->alternate_count));
        }
        assert(hovered && event->count == strlen(expected) && !memcmp(event->bytes, expected, event->count));
        received = TRUE;
    }
    return 1;
}

static gboolean motion(GtkWidget *widget, GdkEventMotion *event, gpointer data) {
    if (!(event->state & GDK_BUTTON1_MASK) || began) return FALSE;
    static const uint8_t pixels[] = {255, 0, 0, 255, 0, 255, 0, 128};
    RuneLinuxDragPreview preview = {pixels, sizeof pixels, 2, 1, 16, 8, 1, 1};
    began = rune_linux_drag_begin_with_preview(driver, payload(), 1, 1, &preview);
    return began;
}
static void receive(GtkWidget *widget, GdkDragContext *context, gint x, gint y,
                    GtkSelectionData *selection, guint info, guint time, gpointer user) {
    gchar *text = (gchar *)gtk_selection_data_get_text(selection);
    assert(text && !strcmp(text, message));
    g_free(text);
    received = TRUE;
}

static void pump(void) {
    gint64 end = g_get_monotonic_time() + 45000;
    while (g_get_monotonic_time() < end) {
        while (g_main_context_iteration(NULL, FALSE)) {}
        g_usleep(1000);
    }
}
static GtkWidget *panel(int x) {
    GtkWidget *window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_decorated(GTK_WINDOW(window), FALSE);
    gtk_window_move(GTK_WINDOW(window), x, 40);
    gtk_window_set_default_size(GTK_WINDOW(window), 180, 120);
    gtk_widget_add_events(window, GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK | GDK_POINTER_MOTION_MASK);
    gtk_widget_show_all(window);
    return window;
}
static void gesture(Display *display) {
    began = received = hovered = FALSE;
    XTestFakeMotionEvent(display, -1, 40, 70, 0);
    XTestFakeButtonEvent(display, 1, True, 0);
    XSync(display, False);
    pump();
    for (int x = 80; x <= 400; x += 40) {
        XTestFakeMotionEvent(display, -1, x, 80, 0);
        XSync(display, False);
        pump();
    }
    assert(began && rune_linux_drag_poll(driver) == -1);
    XTestFakeButtonEvent(display, 1, False, 0);
    XSync(display, False);
    int outcome = -1;
    for (int i = 0; i < 30 && outcome < 0; ++i) {
        pump();
        outcome = rune_linux_drag_poll(driver);
    }
    assert(received && outcome == 1);
}
int main(int argc, char **argv) {
    assert(argc == 2 && !strcmp(argv[1], "--private-display"));
    gtk_init(NULL, NULL);
    GtkWidget *source = panel(20);
    GtkWidget *target = panel(300);
    Display *display = GDK_DISPLAY_XDISPLAY(gtk_widget_get_display(source));
    GtkTargetEntry formats[] = {{"text/plain;charset=utf-8", 0, 1}};
    gtk_drag_dest_set(target, GTK_DEST_DEFAULT_ALL, formats, 1, GDK_ACTION_COPY);
    gulong handler = g_signal_connect(target, "drag-data-received", G_CALLBACK(receive), NULL);
    g_signal_connect(source, "motion-notify-event", G_CALLBACK(motion), NULL);
    pump();
    driver = rune_linux_overlay_drag_open(source);
    assert(driver && rune_linux_drag_supports_direct_save(driver));
    // A delayed application action outside a native press cannot steal a drag.
    assert(!rune_linux_drag_begin(driver, payload(), 1, 1));
    gesture(display);
    g_signal_handler_disconnect(target, handler);
    gtk_drag_dest_unset(target);
    RuneOverlayDrop *drop = rune_linux_overlay_drop_open(target, &driver, on_drop);
    assert(drop);
    gesture(display);
    files = TRUE;
    gesture(display);
    mixed = TRUE;
    gesture(display);
    rune_linux_overlay_drop_close(drop);
    rune_linux_drag_close(driver);
    assert(gtk_widget_get_mapped(source));
    gtk_widget_destroy(target);
    gtk_widget_destroy(source);
    puts("GTK overlay drag preview, text, URI-list and mixed transfers, hover privacy and teardown passed");
    return 0;
}
