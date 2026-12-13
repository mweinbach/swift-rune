#if defined(__linux__) && !defined(__ANDROID__)
#include "linux_tray_model.h"

static void free_item(gpointer data) {
    RuneTrayEntry *item = data;
    g_free(item->id);
    g_free(item->label);
    g_free(item->keysym);
    g_clear_pointer(&item->children, g_ptr_array_unref);
    g_free(item);
}

RuneLinuxTraySpec *rune_linux_tray_spec(const char *id, const char *title, const char *tooltip,
                                        const char *icon_name, const uint8_t *rgba, uint32_t width, uint32_t height) {
    if (!id || !title || !tooltip || !icon_name || width > G_MAXINT || height > G_MAXINT ||
        ((width || height) && (!rgba || !width || !height || width > G_MAXSIZE / height / 4))) return NULL;
    RuneLinuxTraySpec *spec = g_new0(RuneLinuxTraySpec, 1);
    spec->id = g_strdup(id);
    spec->title = g_strdup(title);
    spec->tooltip = g_strdup(tooltip);
    spec->icon_name = g_strdup(icon_name);
    spec->items = g_ptr_array_new_with_free_func(free_item);
    spec->roots = g_ptr_array_new();
    spec->by_id = g_hash_table_new(g_direct_hash, g_direct_equal);
    rune_linux_tray_pixmap(spec, rgba, width, height);
    return spec;
}

void rune_linux_tray_options(RuneLinuxTraySpec *spec, int menu_on_primary, RuneLinuxTrayStatus status) {
    spec->menu_on_primary = menu_on_primary != 0;
    spec->status = status;
}

void rune_linux_tray_pixmap(RuneLinuxTraySpec *spec, const uint8_t *rgba, uint32_t width, uint32_t height) {
    GVariantBuilder pixmaps;
    g_variant_builder_init(&pixmaps, G_VARIANT_TYPE("a(iiay)"));
    if (spec->pixmaps) {
        GVariantIter previous;
        g_variant_iter_init(&previous, spec->pixmaps);
        GVariant *strike;
        while ((strike = g_variant_iter_next_value(&previous))) {
            g_variant_builder_add_value(&pixmaps, strike);
            g_variant_unref(strike);
        }
        g_variant_unref(spec->pixmaps);
    }
    if (rgba && width && height && width <= G_MAXINT && height <= G_MAXINT &&
        width <= G_MAXSIZE / height / 4) {
        gsize length = (gsize)width * height * 4;
        guint8 *pixels = g_malloc(length);
        for (gsize k = 0; k < length; k += 4) {
            pixels[k] = rgba[k+3];
            pixels[k+1] = rgba[k];
            pixels[k+2] = rgba[k+1];
            pixels[k+3] = rgba[k+2];
        }
        GVariant *bytes = g_variant_new_from_data(G_VARIANT_TYPE("ay"), pixels, length, TRUE, g_free, pixels);
        g_variant_builder_add(&pixmaps, "(ii@ay)", (gint)width, (gint)height, bytes);
    }
    spec->pixmaps = g_variant_ref_sink(g_variant_builder_end(&pixmaps));
}

void rune_linux_tray_node(RuneLinuxTraySpec *spec, int32_t serial, int32_t parent, const char *id,
                          const char *label, int enabled, int toggle, uint8_t modifiers, const char *keysym) {
    if (serial < 1 || g_hash_table_contains(spec->by_id, GINT_TO_POINTER(serial))) return;
    RuneTrayEntry *heading = g_hash_table_lookup(spec->by_id, GINT_TO_POINTER(parent));
    if (parent && (!heading || !heading->children)) return;
    RuneTrayEntry *item = g_new0(RuneTrayEntry, 1);
    item->serial = serial;
    item->parent = parent;
    item->id = g_strdup(id);
    item->label = g_strdup(label);
    item->enabled = enabled && (!heading || heading->enabled);
    item->toggle_state = toggle;
    item->modifiers = modifiers;
    item->keysym = g_strdup(keysym);
    if (!id && label) item->children = g_ptr_array_new();
    g_ptr_array_add(spec->items, item);
    g_ptr_array_add(heading ? heading->children : spec->roots, item);
    g_hash_table_insert(spec->by_id, GINT_TO_POINTER(serial), item);
}

void rune_linux_tray_item(RuneLinuxTraySpec *spec, const char *id, const char *label, int enabled) {
    rune_linux_tray_node(spec, (gint)spec->items->len + 1, 0, id, label, enabled, -1, 0, NULL);
}

void rune_linux_tray_check_item(RuneLinuxTraySpec *spec, const char *id, const char *label, int enabled, int checked) {
    rune_linux_tray_node(spec, (gint)spec->items->len + 1, 0, id, label, enabled, checked != 0, 0, NULL);
}

void rune_tray_spec_free(RuneLinuxTraySpec *spec) {
    g_free(spec->id);
    g_free(spec->title);
    g_free(spec->tooltip);
    g_free(spec->icon_name);
    g_variant_unref(spec->pixmaps);
    g_hash_table_unref(spec->by_id);
    g_ptr_array_unref(spec->roots);
    g_ptr_array_unref(spec->items);
    g_free(spec);
}

gboolean rune_tray_menu_equal(const RuneLinuxTraySpec *a, const RuneLinuxTraySpec *b) {
    if (a->items->len != b->items->len) return FALSE;
    for (guint i = 0; i < a->items->len; i++) {
        RuneTrayEntry *old = g_ptr_array_index(a->items, i), *next = g_ptr_array_index(b->items, i);
        if (old->serial != next->serial || old->parent != next->parent ||
            old->modifiers != next->modifiers || g_strcmp0(old->keysym, next->keysym) ||
            g_strcmp0(old->id, next->id) || g_strcmp0(old->label, next->label) ||
            old->enabled != next->enabled || old->toggle_state != next->toggle_state) return FALSE;
    }
    return TRUE;
}

GVariant *rune_tray_menu_properties(const RuneLinuxTraySpec *spec, gint id) {
    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    if (id == 0) {
        g_variant_builder_add(&props, "{sv}", "children-display", g_variant_new_string("submenu"));
    } else {
        RuneTrayEntry *item = g_hash_table_lookup(spec->by_id, GINT_TO_POINTER(id));
        if (!item) return g_variant_builder_end(&props);
        if (item->label) {
            g_variant_builder_add(&props, "{sv}", "type", g_variant_new_string("standard"));
            g_variant_builder_add(&props, "{sv}", "label", g_variant_new_string(item->label));
            g_variant_builder_add(&props, "{sv}", "enabled", g_variant_new_boolean(item->enabled ? TRUE : FALSE));
            if (item->children)
                g_variant_builder_add(&props, "{sv}", "children-display", g_variant_new_string("submenu"));
            if (item->keysym) {
                const char *caps[5];
                gint n = 0;
                if (item->modifiers & 1) caps[n++] = "Control";
                if (item->modifiers & 2) caps[n++] = "Alt";
                if (item->modifiers & 4) caps[n++] = "Shift";
                if (item->modifiers & 8) caps[n++] = "Super";
                caps[n++] = item->keysym;
                GVariant *chord = g_variant_new_strv(caps, n);
                g_variant_builder_add(&props, "{sv}", "shortcut", g_variant_new_array(G_VARIANT_TYPE("as"), &chord, 1));
            }
            if (item->toggle_state >= 0) {
                g_variant_builder_add(&props, "{sv}", "toggle-type", g_variant_new_string("checkmark"));
                g_variant_builder_add(&props, "{sv}", "toggle-state", g_variant_new_int32(item->toggle_state ? 1 : 0));
            }
        } else {
            g_variant_builder_add(&props, "{sv}", "type", g_variant_new_string("separator"));
        }
    }
    return g_variant_builder_end(&props);
}

GVariant *rune_tray_menu_layout(const RuneLinuxTraySpec *spec, gint id, gint depth) {
    GVariantBuilder children;
    g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
    RuneTrayEntry *node = g_hash_table_lookup(spec->by_id, GINT_TO_POINTER(id));
    GPtrArray *direct = id == 0 ? spec->roots : node ? node->children : NULL;
    if (depth && direct) {
        gint next = (depth < 0 || depth > 17) ? 16 : depth - 1;
        for (guint i = 0; i < direct->len; i++) {
            RuneTrayEntry *child = g_ptr_array_index(direct, i);
            g_variant_builder_add(&children, "v", rune_tray_menu_layout(spec, child->serial, next));
        }
    }
    return g_variant_new("(i@a{sv}@av)", id, rune_tray_menu_properties(spec, id), g_variant_builder_end(&children));
}
#endif
