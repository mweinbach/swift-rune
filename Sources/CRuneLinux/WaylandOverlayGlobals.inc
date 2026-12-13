/* SPDX-License-Identifier: MIT
 *
 * Shared per-display protocol owners for Gtk layer surfaces. A second
 * panel, and a panel recreated after hiding, must not bind another copy
 * of each global or roundtrip the same registry. The first discovery
 * roundtrip uses a private queue. GDK dispatches every later event.
 */
struct OverlayGlobals {
    GdkDisplay *display;
    struct wl_display *wayland;
    struct wl_registry *registry;
    GSList *panels;
    gboolean retired;
    uint32_t idle_name, activation_name, shortcuts_name, viewporter_name, fractional_name;
    uint32_t pixel_name, shm_name, compositor_name, subcompositor_name;
    struct wl_proxy *idle_manager, *shortcuts_manager;
    struct wl_proxy *fractional_manager, *viewporter;
    struct wl_compositor *compositor;
    struct wl_subcompositor *subcompositor;
};

static GSList *overlay_displays;
static void overlay_fractional_lost(RuneLinuxOverlay *s);

static void manager_drop(struct wl_proxy **slot) {
    struct wl_proxy *proxy = *slot;
    if (!proxy) return;
    *slot = NULL;
    wl_proxy_marshal_flags(proxy, 0, NULL, wl_proxy_get_version(proxy), WL_MARSHAL_FLAG_DESTROY);
}

static void overlay_global(void *data, struct wl_registry *registry, uint32_t name,
                           const char *interface, uint32_t version) {
    (void)registry;
    struct OverlayGlobals *g = data;
    if (version < 1) return;
    if (!strcmp(interface, "zwp_idle_inhibit_manager_v1")) g->idle_name = name;
    else if (!strcmp(interface, "xdg_activation_v1")) g->activation_name = name;
    else if (!strcmp(interface, shortcuts_manager_interface.name)) g->shortcuts_name = name;
    else if (!strcmp(interface, "wp_viewporter")) g->viewporter_name = name;
    else if (!strcmp(interface, "wp_fractional_scale_manager_v1")) g->fractional_name = name;
    else if (!strcmp(interface, "wp_single_pixel_buffer_manager_v1")) g->pixel_name = name;
    else if (!strcmp(interface, "wl_shm")) g->shm_name = name;
    else if (!strcmp(interface, "wl_compositor") && version >= 3) g->compositor_name = name;
    else if (!strcmp(interface, "wl_subcompositor")) g->subcompositor_name = name;
    else return;

    /* Surface-local objects cannot outlive their role. Hidden users only
     * observe the replacement name and bind lazily on their next show. */
    for (GSList *link = g->panels; link; link = link->next) {
        RuneLinuxOverlay *s = link->data;
        if (!s->mapped || s->closing) continue;
        if (name == g->idle_name && s->idle_inhibit_requested) rune_overlay_set_inhibit_idle(s, 1);
        if (name == g->shortcuts_name && s->shortcuts_requested) rune_overlay_set_inhibit_shortcuts(s, 1);
        rune_overlay_redraw(s);
    }
}

static void overlay_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    struct OverlayGlobals *g = data;
    if (name == g->activation_name) g->activation_name = 0;
    if (name == g->pixel_name) g->pixel_name = 0;
    if (name == g->shm_name) g->shm_name = 0;
    gboolean scale = name == g->viewporter_name || name == g->fractional_name ||
                     name == g->compositor_name || name == g->subcompositor_name;
    gboolean idle = name == g->idle_name, shortcuts = name == g->shortcuts_name;
    if (!scale && !idle && !shortcuts) return;
    for (GSList *link = g->panels; link; link = link->next) {
        RuneLinuxOverlay *s = link->data;
        if (scale) overlay_fractional_lost(s);
        if (idle) idle_destroy_inhibitor(s);
        if (shortcuts) {
            g_mutex_lock(&s->keyboard_lock);
            shortcuts_drop_locked(s);
            g_mutex_unlock(&s->keyboard_lock);
        }
        rune_overlay_redraw(s);
    }
    if (idle) { g->idle_name = 0; manager_drop(&g->idle_manager); }
    if (shortcuts) { g->shortcuts_name = 0; manager_drop(&g->shortcuts_manager); }
    if (name == g->viewporter_name) { g->viewporter_name = 0; manager_drop(&g->viewporter); }
    if (name == g->fractional_name) { g->fractional_name = 0; manager_drop(&g->fractional_manager); }
    if (name == g->compositor_name) {
        g->compositor_name = 0;
        if (g->compositor) wl_compositor_destroy(g->compositor);
        g->compositor = NULL;
    }
    if (name == g->subcompositor_name) {
        g->subcompositor_name = 0;
        if (g->subcompositor) wl_subcompositor_destroy(g->subcompositor);
        g->subcompositor = NULL;
    }
}

static const struct wl_registry_listener overlay_registry_listener = {
    .global = overlay_global, .global_remove = overlay_global_remove
};

static void overlay_globals_free(struct OverlayGlobals *g) {
    overlay_displays = g_slist_remove(overlay_displays, g);
    /* Disconnect releases all remaining proxies. A dead connection cannot
     * service protocol destructors and no longer owns callable proxy objects. */
    if (!gdk_display_is_closed(g->display)) {
        if (wl_display_get_error(g->wayland)) {
            struct wl_proxy *objects[] = {g->idle_manager, g->shortcuts_manager, g->viewporter,
                g->fractional_manager, (struct wl_proxy *)g->subcompositor, (struct wl_proxy *)g->compositor};
            for (size_t i = 0; i < G_N_ELEMENTS(objects); i++) if (objects[i]) wl_proxy_destroy(objects[i]);
        } else {
            manager_drop(&g->idle_manager);
            manager_drop(&g->shortcuts_manager);
            manager_drop(&g->viewporter);
            manager_drop(&g->fractional_manager);
            if (g->subcompositor) wl_subcompositor_destroy(g->subcompositor);
            if (g->compositor) wl_compositor_destroy(g->compositor);
        }
        if (g->registry) wl_registry_destroy(g->registry);
    }
    g_object_unref(g->display);
    g_free(g);
}

static struct OverlayGlobals *overlay_display(GdkDisplay *display) {
    if (gdk_display_is_closed(display)) return NULL;
    for (GSList *link = overlay_displays; link; link = link->next) {
        struct OverlayGlobals *g = link->data;
        if (g->display == display && !g->retired) return g;
    }
    struct wl_display *wayland = gdk_wayland_display_get_wl_display(display);
    if (!wayland || wl_display_get_error(wayland)) return NULL;
    struct wl_event_queue *queue = wl_display_create_queue(wayland);
    if (!queue) return NULL;
    struct OverlayGlobals *g = g_new0(struct OverlayGlobals, 1);
    g->display = g_object_ref(display);
    g->wayland = wayland;
    g->registry = wl_display_get_registry(wayland);
    if (g->registry) wl_proxy_set_queue((struct wl_proxy *)g->registry, queue);
    gboolean ok = g->registry && wl_registry_add_listener(g->registry, &overlay_registry_listener, g) == 0 &&
                  wl_display_roundtrip_queue(wayland, queue) >= 0;
    if (g->registry) wl_proxy_set_queue((struct wl_proxy *)g->registry, NULL);
    wl_event_queue_destroy(queue);
    if (!ok) { overlay_globals_free(g); return NULL; }
    overlay_displays = g_slist_prepend(overlay_displays, g);
    return g;
}

static void idle_ensure_registry(RuneLinuxOverlay *s) {
    if (s->backend != RuneOverlayLayer || s->globals || !GDK_IS_WAYLAND_DISPLAY(s->display)) return;
    s->globals = overlay_display(s->display);
    if (s->globals) s->globals->panels = g_slist_prepend(s->globals->panels, s);
}

static void idle_teardown(RuneLinuxOverlay *s) {
    forget_keyboard(s);
    idle_destroy_inhibitor(s);
    struct OverlayGlobals *g = s->globals;
    if (!g) return;
    s->globals = NULL;
    g->panels = g_slist_remove(g->panels, s);
    if (!g->panels && g->retired) overlay_globals_free(g);
}

void rune_overlay_globals_end(void) {
    GSList *next;
    for (GSList *link = overlay_displays; link; link = next) {
        next = link->next;
        struct OverlayGlobals *g = link->data;
        g->retired = TRUE;
        if (!g->panels) overlay_globals_free(g);
    }
}
