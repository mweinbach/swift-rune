/* Cancel a standalone GTK fallback from another thread while its nested
 * loop is active. Never open a real file or contact a running portal. */
#include "RuneDesktopServices.h"
#include <gtk/gtk.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

static gpointer cancel_from_worker(gpointer job) {
    rune_portal_picker_cancel(job);
    return NULL;
}
static gboolean close_when_mapped(gpointer job) {
    GList *windows = gtk_window_list_toplevels();
    gboolean mapped = FALSE;
    for (GList *w = windows; w; w = w->next) {
        if (!GTK_IS_FILE_CHOOSER(w->data) || !gtk_widget_get_mapped(w->data)) continue;
        mapped = TRUE;
        assert(gtk_window_get_transient_for(w->data) == NULL);
        GtkWidget *accept = gtk_dialog_get_widget_for_response(GTK_DIALOG(w->data), GTK_RESPONSE_ACCEPT);
        assert(GTK_IS_BUTTON(accept));
        assert(!g_strcmp0(gtk_button_get_label(GTK_BUTTON(accept)), "Collect"));
        break;
    }
    g_list_free(windows);
    if (!mapped) return G_SOURCE_CONTINUE;
    GThread *thread = g_thread_new("cancel-dialog", cancel_from_worker, job);
    g_thread_join(thread);
    return G_SOURCE_REMOVE;
}
int main(int argc, char **argv) {
    assert(argc == 2 && !strcmp(argv[1], "--private-display"));
    RuneDesktopPicker *picker = rune_picker_create();
    assert(picker);
    assert(rune_picker_labels(picker, "Collect", NULL));
    for (int early = 1; early >= 0; --early) {
        RunePortalPicker *job = rune_portal_picker_create("", NULL);
        assert(job);
        if (early) rune_portal_picker_cancel(job);
        else g_timeout_add(10, close_when_mapped, job);
        assert(rune_picker_show_fallback(job, picker, 0, 0, 0, "Picker probe", "", "") == 0);
        rune_portal_picker_free(job);
    }
    rune_picker_free(picker);
    puts("GTK fallback dismissed before and after mapping");
}
