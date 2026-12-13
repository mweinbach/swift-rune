#if defined(__linux__) && !defined(__ANDROID__)
#include "LinuxMenuInternal.h"
#include <string.h>

#define IN(t) "<arg type='" t "' direction='in'/>"
#define OUT(t) "<arg type='" t "' direction='out'/>"
const char rune_menu_xml[] =
    "<node><interface name='" RUNE_DBUSMENU "'>"
    "<method name='GetLayout'>" IN("i") IN("i") IN("as") OUT("u") OUT("(ia{sv}av)") "</method>"
    "<method name='GetGroupProperties'>" IN("ai") IN("as") OUT("a(ia{sv})") "</method>"
    "<method name='GetProperty'>" IN("i") IN("s") OUT("v") "</method>"
    "<method name='Event'>" IN("i") IN("s") IN("v") IN("u") "</method>"
    "<method name='EventGroup'>" IN("a(isvu)") OUT("ai") "</method>"
    "<method name='AboutToShow'>" IN("i") OUT("b") "</method>"
    "<method name='AboutToShowGroup'>" IN("ai") OUT("ai") OUT("ai") "</method>"
    "<property name='Version' type='u' access='read'/>"
    "<property name='TextDirection' type='s' access='read'/>"
    "<property name='Status' type='s' access='read'/>"
    "<property name='IconThemePath' type='as' access='read'/>"
    "<signal name='LayoutUpdated'><arg type='u'/><arg type='i'/></signal>"
    "<signal name='ItemsPropertiesUpdated'><arg type='a(ia{sv})'/><arg type='a(ias)'/></signal>"
    "</interface></node>";
#undef IN
#undef OUT

typedef struct {
    int32_t id;
    bool actionable;
    GVariant *properties;
    GPtrArray *children;
} MenuNode;

struct RuneLinuxMenuTree {
    uint32_t layout_revision;
    uint64_t action_revision;
    GHashTable *index;
    GPtrArray *order;
};

static void node_free(void *data) {
    MenuNode *node = data;
    g_variant_unref(node->properties);
    if (node->children) g_ptr_array_unref(node->children);
    g_free(node);
}

static MenuNode *lookup(RuneLinuxMenuTree *tree, int32_t id) {
    return g_hash_table_lookup(tree->index, GINT_TO_POINTER(id));
}

RuneLinuxMenuTree *rune_linux_menu_tree(uint32_t layout_revision, uint64_t action_revision) {
    RuneLinuxMenuTree *tree = g_new0(RuneLinuxMenuTree, 1);
    tree->layout_revision = layout_revision;
    tree->action_revision = action_revision;
    tree->index = g_hash_table_new(g_direct_hash, g_direct_equal);
    tree->order = g_ptr_array_new_with_free_func(node_free);
    rune_linux_menu_add(tree, 0, -1, NULL, false, true, -1, NULL);
    return tree;
}

void rune_linux_menu_add(RuneLinuxMenuTree *tree, int32_t id, int32_t parent, const char *label,
                         bool enabled, bool submenu, int32_t checked, const char *shortcut) {
    MenuNode *container = lookup(tree, parent);
    if (id < 0 || lookup(tree, id) || (id && (!container || !container->children))) return;
    MenuNode *node = g_new0(MenuNode, 1);
    node->id = id;
    node->actionable = enabled && label && !submenu;
    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    if (id) {
        g_variant_builder_add(&props, "{sv}", "type", g_variant_new_string(label ? "standard" : "separator"));
        if (label) {
            g_variant_builder_add(&props, "{sv}", "label", g_variant_new_string(label));
            g_variant_builder_add(&props, "{sv}", "enabled", g_variant_new_boolean(enabled));
        }
    }
    if (submenu) {
        g_variant_builder_add(&props, "{sv}", "children-display", g_variant_new_string("submenu"));
        node->children = g_ptr_array_new();
    } else if (label) {
        if (checked >= 0) {
            g_variant_builder_add(&props, "{sv}", "toggle-type", g_variant_new_string("checkmark"));
            g_variant_builder_add(&props, "{sv}", "toggle-state", g_variant_new_int32(checked ? 1 : 0));
        }
        if (shortcut && *shortcut) {
            g_auto(GStrv) tokens = g_strsplit(shortcut, "\t", -1);
            GVariant *sequence = g_variant_new_strv((const char *const *)tokens, -1);
            g_variant_builder_add(&props, "{sv}", "shortcut",
                                  g_variant_new_array(G_VARIANT_TYPE_STRING_ARRAY, &sequence, 1));
        }
    }
    node->properties = g_variant_ref_sink(g_variant_builder_end(&props));
    g_hash_table_insert(tree->index, GINT_TO_POINTER(id), node);
    g_ptr_array_add(tree->order, node);
    if (container) g_ptr_array_add(container->children, node);
}

void rune_menu_tree_free(RuneLinuxMenuTree *tree) {
    if (!tree) return;
    g_ptr_array_unref(tree->order);
    g_hash_table_unref(tree->index);
    g_free(tree);
}

// Empty filter selects all properties. Unknown names are ignored.
static GVariant *properties(MenuNode *node, const char *const *filter) {
    if (node && !filter[0]) return node->properties;
    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    if (node) {
        GVariantIter it;
        const char *key;
        GVariant *value;
        g_variant_iter_init(&it, node->properties);
        while (g_variant_iter_loop(&it, "{&sv}", &key, &value)) {
            if (g_strv_contains(filter, key)) g_variant_builder_add(&props, "{sv}", key, value);
        }
    }
    return g_variant_builder_end(&props);
}

static GVariant *layout(MenuNode *node, int32_t id, unsigned depth, const char *const *filter) {
    GVariantBuilder children;
    g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
    if (node && node->children && depth) {
        for (guint i = 0; i < node->children->len; ++i) {
            MenuNode *child = g_ptr_array_index(node->children, i);
            g_variant_builder_add(&children, "v", layout(child, child->id, depth - 1, filter));
        }
    }
    return g_variant_new("(i@a{sv}av)", id, properties(node, filter), &children);
}

static GVariant *group(RuneLinuxMenuTree *tree, GVariant *ids, const char *const *filter) {
    GVariantBuilder rows;
    g_variant_builder_init(&rows, G_VARIANT_TYPE("a(ia{sv})"));
    gsize count;
    const int32_t *list = g_variant_get_fixed_array(ids, &count, sizeof(int32_t));
    // Empty ID list requests all non-root nodes in pre-order.
    for (gsize i = 0; i < (count ? count : tree->order->len - 1); ++i) {
        MenuNode *node = count ? lookup(tree, list[i]) : g_ptr_array_index(tree->order, i + 1);
        if (node) g_variant_builder_add(&rows, "(i@a{sv})", node->id, properties(node, filter));
    }
    return g_variant_new("(a(ia{sv}))", &rows);
}

static bool event(RuneMenuObject *object, GVariant *args) {
    int32_t id;
    const char *name;
    g_variant_get_child(args, 0, "i", &id);
    g_variant_get_child(args, 1, "&s", &name);
    MenuNode *node = lookup(object->tree, id);
    if (node && node->actionable && g_str_equal(name, "clicked")) {
        rune_menu_clicked(object->menu, (RuneLinuxMenuAction){id, object->tree->action_revision});
    }
    return node != NULL;
}

static GVariant *event_group(RuneMenuObject *object, GVariant *args, bool show) {
    GVariantBuilder errors;
    g_variant_builder_init(&errors, G_VARIANT_TYPE("ai"));
    g_autoptr(GVariant) list = g_variant_get_child_value(args, 0);
    GVariantIter it;
    GVariant *row;
    g_variant_iter_init(&it, list);
    while ((row = g_variant_iter_next_value(&it))) {
        int32_t id;
        if (show) {
            id = g_variant_get_int32(row);
            if (!lookup(object->tree, id)) g_variant_builder_add(&errors, "i", id);
        } else if (!event(object, row)) {
            g_variant_get_child(row, 0, "i", &id);
            g_variant_builder_add(&errors, "i", id);
        }
        g_variant_unref(row);
    }
    return show ? g_variant_new("(aiai)", NULL, &errors) : g_variant_new("(ai)", &errors);
}

static void menu_method(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                        const char *method, GVariant *args, GDBusMethodInvocation *call, void *data) {
    (void)bus; (void)sender; (void)path; (void)interface;
    RuneMenuObject *object = data;
    RuneLinuxMenuTree *tree = object->tree;
    GVariant *reply = NULL;
    if (g_str_equal(method, "GetLayout")) {
        int32_t id, depth;
        g_autofree const char **filter = NULL;
        g_variant_get(args, "(ii^a&s)", &id, &depth, &filter);
        unsigned levels = depth < 0 || depth > 18 ? 18 : (unsigned)depth;
        reply = g_variant_new("(u@(ia{sv}av))", tree->layout_revision,
                              layout(lookup(tree, id), id, levels, filter));
    } else if (g_str_equal(method, "GetGroupProperties")) {
        g_autoptr(GVariant) ids = NULL;
        g_autofree const char **filter = NULL;
        g_variant_get(args, "(@ai^a&s)", &ids, &filter);
        reply = group(tree, ids, filter);
    } else if (g_str_equal(method, "GetProperty")) {
        int32_t id;
        const char *key;
        g_variant_get(args, "(i&s)", &id, &key);
        MenuNode *node = lookup(tree, id);
        g_autoptr(GVariant) value = node ? g_variant_lookup_value(node->properties, key, NULL) : NULL;
        if (!value) {
            g_dbus_method_invocation_return_error_literal(call, G_DBUS_ERROR, G_DBUS_ERROR_INVALID_ARGS,
                                                          "No such menu property");
            return;
        }
        reply = g_variant_new("(v)", value);
    } else if (g_str_equal(method, "Event")) {
        event(object, args);
    } else if (g_str_equal(method, "EventGroup")) {
        reply = event_group(object, args, false);
    } else if (g_str_equal(method, "AboutToShow")) {
        reply = g_variant_new("(b)", FALSE);
    } else if (g_str_equal(method, "AboutToShowGroup")) {
        reply = event_group(object, args, true);
    }
    g_dbus_method_invocation_return_value(call, reply);
}

static GVariant *menu_property(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                               const char *name, GError **error, void *data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)error; (void)data;
    if (g_str_equal(name, "Version")) return g_variant_new_uint32(3);
    if (g_str_equal(name, "TextDirection")) return g_variant_new_string("ltr");
    if (g_str_equal(name, "Status")) return g_variant_new_string("normal");
    return g_variant_new_strv(NULL, 0);
}

const GDBusInterfaceVTable rune_menu_methods = {.method_call = menu_method, .get_property = menu_property};

// Structure changes invalidate the layout. For stable IDs report only changed
// values and removed property names, including a shortcut becoming absent.
void rune_menu_emit_delta(GDBusConnection *bus, const char *path, RuneLinuxMenuTree *old, RuneLinuxMenuTree *next) {
    if (old->layout_revision != next->layout_revision) {
        g_dbus_connection_emit_signal(bus, NULL, path, RUNE_DBUSMENU, "LayoutUpdated",
                                      g_variant_new("(ui)", next->layout_revision, 0), NULL);
        return;
    }

    GVariantBuilder updated, removed;
    g_variant_builder_init(&updated, G_VARIANT_TYPE("a(ia{sv})"));
    g_variant_builder_init(&removed, G_VARIANT_TYPE("a(ias)"));
    bool changed = false;
    for (guint i = 1; i < next->order->len; ++i) {
        MenuNode *node = g_ptr_array_index(next->order, i);
        MenuNode *prior = lookup(old, node->id);
        if (!prior || g_variant_equal(prior->properties, node->properties)) continue;
        GVariantBuilder values, names;
        g_variant_builder_init(&values, G_VARIANT_TYPE_VARDICT);
        g_variant_builder_init(&names, G_VARIANT_TYPE_STRING_ARRAY);
        bool has_values = false, has_names = false;
        GVariantIter it;
        const char *key;
        GVariant *value;
        g_variant_iter_init(&it, node->properties);
        while (g_variant_iter_loop(&it, "{&sv}", &key, &value)) {
            g_autoptr(GVariant) previous = g_variant_lookup_value(prior->properties, key, NULL);
            if (previous && g_variant_equal(previous, value)) continue;
            g_variant_builder_add(&values, "{sv}", key, value);
            has_values = true;
        }
        g_variant_iter_init(&it, prior->properties);
        while (g_variant_iter_loop(&it, "{&sv}", &key, &value)) {
            g_autoptr(GVariant) present = g_variant_lookup_value(node->properties, key, NULL);
            if (present) continue;
            g_variant_builder_add(&names, "s", key);
            has_names = true;
        }
        if (has_values) g_variant_builder_add(&updated, "(ia{sv})", node->id, &values);
        else g_variant_builder_clear(&values);
        if (has_names) g_variant_builder_add(&removed, "(ias)", node->id, &names);
        else g_variant_builder_clear(&names);
        changed |= has_names || has_values;
    }
    if (changed) {
        g_dbus_connection_emit_signal(bus, NULL, path, RUNE_DBUSMENU, "ItemsPropertiesUpdated",
                                      g_variant_new("(a(ia{sv})a(ias))", &updated, &removed), NULL);
    } else {
        g_variant_builder_clear(&updated);
        g_variant_builder_clear(&removed);
    }
}
#endif
