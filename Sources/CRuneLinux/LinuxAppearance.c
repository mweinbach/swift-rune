#ifdef __linux__
#include "CRuneLinux.h"
#include <gio/gio.h>
#include <math.h>

#define PORTAL "org.freedesktop.portal.Desktop"
#define PATH "/org/freedesktop/portal/desktop"
#define SETTINGS "org.freedesktop.portal.Settings"
#define APPEARANCE "org.freedesktop.appearance"
#define DESKTOP "org.gnome.desktop.interface"
#define MOUSE "org.gnome.desktop.peripherals.mouse"
#define WM "org.gnome.desktop.wm.preferences"
#define ACCESSIBILITY "org.gnome.desktop.a11y.interface"

enum Preference {
    SCHEME, REDUCED_MOTION, CONTRAST, ACCENT, TRANSPARENCY, PLACEMENT,
    ANIMATIONS, TEXT_SCALE, BLINK, BLINK_TIME, OVERLAY_SCROLLING, DOUBLE_CLICK, LAYOUT, CLOCK_FORMAT, KEY_COUNT
};
static const struct { const char *group, *name; } keys[KEY_COUNT] = {
    [SCHEME] = {APPEARANCE, "color-scheme"},
    [REDUCED_MOTION] = {APPEARANCE, "reduced-motion"},
    [CONTRAST] = {APPEARANCE, "contrast"},
    [ACCENT] = {APPEARANCE, "accent-color"},
    [TRANSPARENCY] = {APPEARANCE, "reduced-transparency"},
    [PLACEMENT] = {APPEARANCE, "button-placement"},
    [ANIMATIONS] = {DESKTOP, "enable-animations"},
    [TEXT_SCALE] = {DESKTOP, "text-scaling-factor"},
    [BLINK] = {DESKTOP, "cursor-blink"},
    [BLINK_TIME] = {DESKTOP, "cursor-blink-time"},
    [OVERLAY_SCROLLING] = {DESKTOP, "overlay-scrolling"},
    [DOUBLE_CLICK] = {MOUSE, "double-click"},
    [LAYOUT] = {WM, "button-layout"},
    [CLOCK_FORMAT] = {DESKTOP, "clock-format"}
};

struct RuneLinuxAppearance {
    // GIO delivers every callback on the creating thread's main context.
    guint refs, watch, signal, ownerGeneration, changedSinceRead;
    gboolean dirty, closed, ready;
    GDBusConnection *bus;
    GSettings *desktop, *accessibility, *mouse, *wm;
    int animations;
    gchar *placement, *layout, *publishedLayout;
    RuneLinuxPreferences portal;
};

static const RuneLinuxPreferences no_preferences = {
    .dark = -1, .reducedMotion = -1, .increasedContrast = -1, .reducedTransparency = -1,
    .cursorBlink = -1, .cursorBlinkTime = -1, .overlayScrolling = -1, .doubleClickTime = -1, .hourCycle = -1
};

static void release(gpointer data) {
    RuneLinuxAppearance *s = data;
    if (--s->refs == 0) {
        g_free(s->placement);
        g_free(s->layout);
        g_free(s->publishedLayout);
        g_free(s);
    }
}

static int64_t milliseconds(GVariant *v) {
    if (g_variant_is_of_type(v, G_VARIANT_TYPE_UINT32)) return g_variant_get_uint32(v);
    if (g_variant_is_of_type(v, G_VARIANT_TYPE_INT32)) return g_variant_get_int32(v);
    return -1;
}

// Retain only the supported buttons. The strings in the portal tuple
// are discrete names, not arbitrary fragments of a GNOME layout string.
static gchar *button_placement(GVariant *value) {
    if (!g_variant_is_of_type(value, G_VARIANT_TYPE("(asas)"))) return NULL;
    GString *layout = g_string_new(NULL);
    unsigned seen = 0;
    for (int side = 0; side < 2; ++side) {
        GVariant *names = g_variant_get_child_value(value, side);
        GVariantIter iter;
        const gchar *button;
        int count = 0;
        if (side) g_string_append_c(layout, ':');
        g_variant_iter_init(&iter, names);
        while (count < 3 && g_variant_iter_next(&iter, "&s", &button)) {
            gchar *name = g_strstrip(g_strdup(button));
            unsigned bit = g_str_equal(name, "minimize") ? 1 : g_str_equal(name, "maximize") ? 2 :
                           g_str_equal(name, "close") ? 4 : 0;
            if (bit && !(seen & bit)) {
                seen |= bit;
                if (count++) g_string_append_c(layout, ',');
                g_string_append(layout, name);
            }
            g_free(name);
        }
        g_variant_unref(names);
    }
    return g_string_free(layout, FALSE);
}

static int clock_format(const char *value) {
    if (!value) return -1;
    gchar *owned = g_strdup(value);
    const char *format = g_strstrip(owned);
    int hours = !g_ascii_strcasecmp(format, "24h") ? 24 : !g_ascii_strcasecmp(format, "12h") ? 12 : -1;
    g_free(owned);
    return hours;
}

static bool apply_value(RuneLinuxAppearance *s, enum Preference index, GVariant *v) {
    RuneLinuxPreferences *p = &s->portal;
    switch (index) {
    case CLOCK_FORMAT: {
        if (!g_variant_is_of_type(v, G_VARIANT_TYPE_STRING)) return false;
        int hours = clock_format(g_variant_get_string(v, NULL));
        if (hours < 0) return false;
        p->hourCycle = hours;
        break;
    }
    case SCHEME:
    case REDUCED_MOTION:
    case CONTRAST:
    case TRANSPARENCY: {
        if (!g_variant_is_of_type(v, G_VARIANT_TYPE_UINT32)) return false;
        guint32 number = g_variant_get_uint32(v);
        if (index == SCHEME) p->dark = number == 1;
        if (index == REDUCED_MOTION) p->reducedMotion = number == 1;
        if (index == CONTRAST) p->increasedContrast = number == 1;
        if (index == TRANSPARENCY) p->reducedTransparency = number == 1;
        break;
    }
    case ACCENT: {
        if (!g_variant_is_of_type(v, G_VARIANT_TYPE("(ddd)"))) return false;
        double r, g, b;
        g_variant_get(v, "(ddd)", &r, &g, &b);
        if (!(r >= 0 && r <= 1 && g >= 0 && g <= 1 && b >= 0 && b <= 1)) return false;
        p->red = r; p->green = g; p->blue = b; p->hasAccent = true;
        break;
    }
    case ANIMATIONS:
    case BLINK:
    case OVERLAY_SCROLLING:
        if (!g_variant_is_of_type(v, G_VARIANT_TYPE_BOOLEAN)) return false;
        if (index == ANIMATIONS) s->animations = g_variant_get_boolean(v);
        if (index == BLINK) p->cursorBlink = g_variant_get_boolean(v);
        if (index == OVERLAY_SCROLLING) p->overlayScrolling = g_variant_get_boolean(v);
        break;
    case TEXT_SCALE: {
        if (!g_variant_is_of_type(v, G_VARIANT_TYPE_DOUBLE)) return false;
        double factor = g_variant_get_double(v);
        if (!isfinite(factor) || factor <= 0) return false;
        p->textScale = factor;
        break;
    }
    case BLINK_TIME:
    case DOUBLE_CLICK: {
        int64_t ms = milliseconds(v);
        if (ms < 0 || (index == DOUBLE_CLICK && ms == 0)) return false;
        if (index == BLINK_TIME) p->cursorBlinkTime = ms;
        else p->doubleClickTime = ms;
        break;
    }
    case PLACEMENT: {
        gchar *next = button_placement(v);
        if (!next) return false;
        g_free(s->placement);
        s->placement = next;
        break;
    }
    case LAYOUT:
        if (!g_variant_is_of_type(v, G_VARIANT_TYPE_STRING)) return false;
        g_free(s->layout);
        s->layout = g_variant_dup_string(v, NULL);
        break;
    default:
        return false;
    }
    s->dirty = TRUE;
    return true;
}

static bool apply(RuneLinuxAppearance *s, enum Preference index, GVariant *v) {
    GVariant *inner = g_variant_ref(v);
    while (g_variant_is_of_type(inner, G_VARIANT_TYPE_VARIANT)) {
        GVariant *next = g_variant_get_variant(inner);
        g_variant_unref(inner);
        inner = next;
    }
    bool used = apply_value(s, index, inner);
    g_variant_unref(inner);
    return used;
}

static void portal_changed(GDBusConnection *bus, const gchar *sender, const gchar *path,
                           const gchar *interface, const gchar *signal, GVariant *args, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)signal;
    RuneLinuxAppearance *s = data;
    if (s->closed || !g_variant_is_of_type(args, G_VARIANT_TYPE("(ssv)"))) return;
    const char *ns, *key;
    GVariant *value;
    g_variant_get(args, "(&s&sv)", &ns, &key, &value);
    for (guint i = 0; i < G_N_ELEMENTS(keys); ++i) {
        if (g_str_equal(keys[i].group, ns) && g_str_equal(keys[i].name, key)) {
            if (apply(s, i, value)) s->changedSinceRead |= 1u << i;
            break;
        }
    }
    g_variant_unref(value);
}

struct InitialRead { RuneLinuxAppearance *state; guint generation; };

static void initial_values(RuneLinuxAppearance *s, GVariant *all) {
    // Signals delivered while ReadAll was in flight take precedence.
    for (guint i = 0; i < G_N_ELEMENTS(keys); ++i) {
        if (s->changedSinceRead & (1u << i)) continue;
        GVariant *group = g_variant_lookup_value(all, keys[i].group, G_VARIANT_TYPE("a{sv}"));
        if (!group) continue;
        GVariant *v = g_variant_lookup_value(group, keys[i].name, NULL);
        if (v) { apply(s, i, v); g_variant_unref(v); }
        g_variant_unref(group);
    }
}

static void stop_settings_signal(RuneLinuxAppearance *s) {
    if (!s->signal) return;
    g_dbus_connection_signal_unsubscribe(s->bus, s->signal);
    s->signal = 0;
}
static void read_finished(GObject *source, GAsyncResult *res, gpointer data) {
    struct InitialRead *read = data;
    RuneLinuxAppearance *s = read->state;
    g_autoptr(GError) failure = NULL;
    GVariant *result = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), res, &failure);
    if (!result && !s->closed && s->ownerGeneration == read->generation &&
        (g_error_matches(failure, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_INTERFACE) ||
         g_error_matches(failure, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_OBJECT) ||
         g_error_matches(failure, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD) ||
         g_error_matches(failure, G_DBUS_ERROR, G_DBUS_ERROR_SERVICE_UNKNOWN) ||
         g_error_matches(failure, G_DBUS_ERROR, G_DBUS_ERROR_NAME_HAS_NO_OWNER)))
        stop_settings_signal(s);
    if (!s->closed && s->ownerGeneration == read->generation && !s->ready) {
        // A failed or empty initial reply releases a previous run's
        // appearance too. The normal GSettings fallback now takes over.
        s->ready = TRUE;
        s->dirty = TRUE;
    }
    if (result && !s->closed && s->ownerGeneration == read->generation) {
        GVariant *all = g_variant_get_child_value(result, 0);
        initial_values(s, all);
        g_variant_unref(all);
    }
    if (result) g_variant_unref(result);
    release(s);
    g_free(read);
}

static void appeared(GDBusConnection *bus, const gchar *name, const gchar *owner, gpointer data) {
    (void)name;
    RuneLinuxAppearance *s = data;
    if (s->closed) return;
    /* Watch the owner before the first read so a live change cannot be
       overwritten by an older snapshot. With no Settings portal we keep
       only the lightweight bus-name watch, never a polling worker. */
    stop_settings_signal(s);
    ++s->refs;
    s->signal = g_dbus_connection_signal_subscribe(bus, owner, SETTINGS, "SettingChanged", PATH, NULL,
                                                   G_DBUS_SIGNAL_FLAGS_NONE, portal_changed, s, release);
    s->changedSinceRead = 0;
    struct InitialRead *read = g_new(struct InitialRead, 1);
    read->state = s; read->generation = ++s->ownerGeneration; ++s->refs;
    const char *names[] = {APPEARANCE, DESKTOP, MOUSE, WM, NULL};
    g_dbus_connection_call(bus, owner, PATH, SETTINGS, "ReadAll", g_variant_new("(^as)", names),
                           G_VARIANT_TYPE("(a{sa{sv}})"), G_DBUS_CALL_FLAGS_NONE, 3000, NULL, read_finished, read);
}

static void vanished(GDBusConnection *bus, const gchar *name, gpointer data) {
    (void)bus; (void)name;
    RuneLinuxAppearance *s = data;
    ++s->ownerGeneration;
    stop_settings_signal(s);
    s->ready = TRUE;
    s->portal = no_preferences;
    s->animations = -1;
    g_clear_pointer(&s->placement, g_free);
    g_clear_pointer(&s->layout, g_free);
    s->dirty = TRUE;
}

static void local_changed(GSettings *settings, const gchar *key, gpointer data) {
    (void)settings;
    if (g_str_equal(key, "high-contrast") || g_str_equal(key, "gtk-theme")) {
        ((RuneLinuxAppearance *)data)->dirty = TRUE;
        return;
    }
    for (guint i = 0; i < G_N_ELEMENTS(keys); ++i) {
        if (g_str_equal(key, keys[i].name)) {
            ((RuneLinuxAppearance *)data)->dirty = TRUE;
            return;
        }
    }
}

static GSettings *local_settings(const char *id, RuneLinuxAppearance *s) {
    GSettingsSchemaSource *source = g_settings_schema_source_get_default();
    GSettingsSchema *schema = source ? g_settings_schema_source_lookup(source, id, TRUE) : NULL;
    if (!schema) return NULL;
    GSettings *settings = g_settings_new_full(schema, NULL, NULL);
    g_settings_schema_unref(schema);
    g_signal_connect(settings, "changed", G_CALLBACK(local_changed), s);
    return settings;
}

static GVariant *local_value(GSettings *settings, const char *key) {
    if (!settings) return NULL;
    GSettingsSchema *schema = NULL;
    g_object_get(settings, "settings-schema", &schema, NULL);
    gboolean found = g_settings_schema_has_key(schema, key);
    g_settings_schema_unref(schema);
    return found ? g_settings_get_value(settings, key) : NULL;
}

static void connected(GObject *source, GAsyncResult *result, gpointer data) {
    (void)source;
    RuneLinuxAppearance *s = data;
    GDBusConnection *bus = g_bus_get_finish(result, NULL);
    if (bus && !s->closed) {
        s->bus = bus;
        ++s->refs;
        s->watch = g_bus_watch_name_on_connection(bus, PORTAL, G_BUS_NAME_WATCHER_FLAGS_AUTO_START,
                                                  appeared, vanished, s, release);
    } else if (bus) {
        g_object_unref(bus);
    } else if (!s->closed) {
        s->ready = TRUE;
        s->dirty = TRUE;
    }
    release(s);
}

RuneLinuxAppearance *rune_linux_appearance_open(void) {
    RuneLinuxAppearance *s = g_new0(RuneLinuxAppearance, 1);
    s->refs = 2; s->dirty = TRUE; s->portal = no_preferences; s->animations = -1;
    s->desktop = local_settings(DESKTOP, s);
    s->accessibility = local_settings(ACCESSIBILITY, s);
    s->mouse = local_settings(MOUSE, s);
    s->wm = local_settings(WM, s);
    g_bus_get(G_BUS_TYPE_SESSION, NULL, connected, s);
    return s;
}

static int local_bool(GSettings *settings, const char *key) {
    GVariant *value = local_value(settings, key);
    if (!value) return -1;
    int result = g_variant_is_of_type(value, G_VARIANT_TYPE_BOOLEAN) ? g_variant_get_boolean(value) : -1;
    g_variant_unref(value);
    return result;
}

static int64_t local_ms(GSettings *settings, const char *key) {
    GVariant *value = local_value(settings, key);
    if (!value) return -1;
    int64_t result = milliseconds(value);
    g_variant_unref(value);
    return result;
}

static gchar *local_string(GSettings *settings, const char *key) {
    GVariant *value = local_value(settings, key);
    if (!value) return NULL;
    gchar *result = g_variant_is_of_type(value, G_VARIANT_TYPE_STRING) ? g_variant_dup_string(value, NULL) : NULL;
    g_variant_unref(value);
    return result;
}

bool rune_linux_appearance_take(RuneLinuxAppearance *s, RuneLinuxPreferences *out) {
    if (!s || !out || !s->dirty) return false;
    s->dirty = FALSE;
    *out = s->portal;
    if (out->hourCycle < 0) {
        gchar *format = local_string(s->desktop, "clock-format");
        out->hourCycle = clock_format(format);
        g_free(format);
    }
    if (out->dark < 0) {
        gchar *scheme = local_string(s->desktop, "color-scheme");
        if (g_strcmp0(scheme, "prefer-dark") == 0) out->dark = 1;
        else if (g_strcmp0(scheme, "prefer-light") == 0) out->dark = 0;
        else {
            gchar *theme = local_string(s->desktop, "gtk-theme");
            gchar *lower = theme ? g_ascii_strdown(theme, -1) : NULL;
            if (lower && (g_str_has_suffix(lower, "-dark") || g_str_has_suffix(lower, ":dark")
                          || g_str_equal(lower, "dark"))) out->dark = 1;
            else if (g_strcmp0(scheme, "default") == 0) out->dark = 0;
            g_free(lower);
            g_free(theme);
        }
        g_free(scheme);
    }
    if (s->animations == 0) out->reducedMotion = 1;
    else if (out->reducedMotion < 0) {
        int animations = s->animations >= 0 ? s->animations : local_bool(s->desktop, "enable-animations");
        if (animations >= 0) out->reducedMotion = !animations;
    }
    if (out->increasedContrast < 0) out->increasedContrast = local_bool(s->accessibility, "high-contrast");
    if (out->reducedTransparency < 0) out->reducedTransparency = local_bool(s->desktop, "reduced-transparency");
    if (out->cursorBlink < 0) out->cursorBlink = local_bool(s->desktop, "cursor-blink");
    if (out->cursorBlinkTime < 0) out->cursorBlinkTime = local_ms(s->desktop, "cursor-blink-time");
    if (out->doubleClickTime < 0) out->doubleClickTime = local_ms(s->mouse, "double-click");
    if (out->overlayScrolling < 0) out->overlayScrolling = local_bool(s->desktop, "overlay-scrolling");
    if (!(out->textScale > 0)) {
        GVariant *factor = local_value(s->desktop, "text-scaling-factor");
        if (factor) {
            if (g_variant_is_of_type(factor, G_VARIANT_TYPE_DOUBLE)) out->textScale = g_variant_get_double(factor);
            g_variant_unref(factor);
        }
    }
    g_free(s->publishedLayout);
    const char *layout = s->placement ? s->placement : s->layout;
    s->publishedLayout = layout ? g_strdup(layout) : local_string(s->wm, "button-layout");
    out->buttonLayout = s->publishedLayout;
    out->layoutSource = s->placement ? 3 : s->layout ? 2 : s->publishedLayout ? 1 : 0;
    return true;
}

bool rune_linux_appearance_ready(const RuneLinuxAppearance *s) {
    return s && s->ready;
}

unsigned rune_linux_appearance_sources(const RuneLinuxAppearance *s) {
    if (!s) return 0;
    const RuneLinuxPreferences *p = &s->portal;
    return (p->dark >= 0 ? RUNE_SETTING_SCHEME : 0)
        | (p->reducedMotion >= 0 || s->animations >= 0 ? RUNE_SETTING_MOTION : 0)
        | (p->reducedTransparency >= 0 ? RUNE_SETTING_TRANSPARENCY : 0)
        | (p->doubleClickTime >= 0 ? RUNE_SETTING_DOUBLE_CLICK : 0)
        | (p->hourCycle >= 0 ? RUNE_SETTING_CLOCK : 0)
        | (p->cursorBlinkTime >= 0 ? RUNE_SETTING_BLINK_TIME : 0);
}

void rune_linux_appearance_refresh(RuneLinuxAppearance *s) {
    if (s) s->dirty = TRUE;
}

void rune_linux_appearance_close(RuneLinuxAppearance *s) {
    if (!s) return;
    s->closed = TRUE;
    ++s->ownerGeneration;
    if (s->watch) g_bus_unwatch_name(s->watch);
    stop_settings_signal(s);
    g_clear_object(&s->bus);
    g_clear_object(&s->desktop);
    g_clear_object(&s->accessibility);
    g_clear_object(&s->mouse);
    g_clear_object(&s->wm);
    release(s);
}
#endif
