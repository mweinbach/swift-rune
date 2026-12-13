#ifndef RUNE_LINUX_TRAY_MODEL_H
#define RUNE_LINUX_TRAY_MODEL_H
#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxTray.h"
#include <gio/gio.h>

typedef struct {
    gint serial, parent;
    char *id, *label, *keysym;
    guint8 modifiers;
    GPtrArray *children;
    gboolean enabled;
    int toggle_state;        /* -1 = action, 0 = unchecked, 1 = checked */
} RuneTrayEntry;

struct RuneLinuxTraySpec {
    char *id, *title, *tooltip, *icon_name;
    GVariant *pixmaps;       /* a(iiay), network-order ARGB */
    GPtrArray *items;        /* owned entries in preorder */
    GPtrArray *roots;        /* direct child pointers */
    GHashTable *by_id;
    gboolean menu_on_primary;
    RuneLinuxTrayStatus status;
};
void rune_tray_spec_free(RuneLinuxTraySpec *spec);
gboolean rune_tray_menu_equal(const RuneLinuxTraySpec *a, const RuneLinuxTraySpec *b);
GVariant *rune_tray_menu_properties(const RuneLinuxTraySpec *spec, gint id);
GVariant *rune_tray_menu_layout(const RuneLinuxTraySpec *spec, gint id, gint depth);
#endif
#endif
