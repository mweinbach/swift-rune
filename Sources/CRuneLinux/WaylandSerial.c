#if defined(__linux__) && !defined(__ANDROID__)
#include "LinuxPopupWaylandInternal.h"

// Each SDL parent has a private queue for its popup seats. Those seats
// receive input for the whole display, including other SDL parents. Keep
// the live surfaces on this thread so no token retains a borrowed proxy.
static _Thread_local RuneLinuxPopupGroup *sources;

static void observe_surface(RuneLinuxPopupGroup *group, RuneLinuxSerialEvent event,
                            struct wl_surface *surface, uint32_t id) {
    if (!id) return;
    for (RuneLinuxPopupGroup *g = sources; g; g = g->wl->next_source) {
        struct PopupWaylandGroup *wl = g->wl;
        if (wl->display_generation != group->wl->display_generation || !popup_wl_alive(wl)) continue;
        // Apply any queued key/enter before invalidating it. A later
        // activation request must not replay input from a retired surface.
        if (g != group && !wl_display_get_error(wl->display))
            wl_display_dispatch_queue_pending(wl->display, wl->queue);
        if (event == RuneSerialSurfaceDestroyed) {
            popup_wl_forget_surface(g, surface);
            if (wl->grab_surface == id) {
                wl->grab_surface = 0;
                g->latest.generation = 0;
            }
        }
        popup_wl_observe(g, event, 0, id, 0, false);
    }
}

void popup_wl_surface_destroyed(RuneLinuxPopupGroup *group, struct wl_surface *surface, uint32_t id) {
    observe_surface(group, RuneSerialSurfaceDestroyed, surface, id);
}

void rune_linux_popups_serial_observer(RuneLinuxPopupGroup *group, void *context, RuneLinuxSerialObserver observer) {
    if (!group || !group->wl || group->disconnected) return;
    struct PopupWaylandGroup *wl = group->wl;
    if (wl->serial_observer) {
        popup_wl_surface_destroyed(group, wl->owner, wl->owner_id);
        RuneLinuxPopupGroup **link = &sources;
        while (*link && *link != group) link = &(*link)->wl->next_source;
        if (*link) *link = wl->next_source;
        wl->next_source = NULL;
        wl->focused = false;
    }
    wl->serial_observer = observer;
    wl->serial_context = context;
    if (observer && popup_wl_alive(wl)) {
        wl->owner_id = popup_wl_id(wl->owner);
        wl->next_source = sources;
        sources = group;
    }
}

void rune_linux_popups_focus(RuneLinuxPopupGroup *group, bool focused) {
    if (!group || !group->wl || !group->wl->serial_observer) return;
    struct PopupWaylandGroup *wl = group->wl;
    if (focused) {
        for (RuneLinuxPopupGroup *g = sources; g; g = g->wl->next_source)
            if (g->wl->display_generation == wl->display_generation) g->wl->focused = g == group;
    } else {
        wl->focused = false;
        observe_surface(group, RuneSerialFocusLost, wl->owner, wl->owner_id);
    }
}

static struct wl_surface *resolve_source(RuneLinuxPopupGroup *group, uint32_t id) {
    struct wl_surface *fallback = group->wl->owner;
    for (RuneLinuxPopupGroup *g = sources; g; g = g->wl->next_source) {
        struct PopupWaylandGroup *wl = g->wl;
        if (wl->display_generation != group->wl->display_generation || !popup_wl_alive(wl)) continue;
        if (wl->focused) fallback = wl->owner;
        if (!id) continue;
        if (wl->owner_id == id) return wl->owner;
        for (RuneLinuxPopup *p = g->first; p; p = p->next)
            if (p->wl && popup_wl_id(p->wl->surface) == id) return p->wl->surface;
    }
    return fallback;
}

struct wl_seat *popup_wl_activation_input(RuneLinuxPopupGroup *group, RuneLinuxSerialValue *input,
                                         struct wl_surface **source) {
    // A newly mapped window may not have received the initiating event.
    // Use the oldest active listener. Only dispatch already-read messages.
    RuneLinuxPopupGroup *listener = group;
    for (RuneLinuxPopupGroup *g = sources; g; g = g->wl->next_source)
        if (g->wl->display_generation == group->wl->display_generation && popup_wl_alive(g->wl)) listener = g;
    struct PopupWaylandGroup *wl = listener->wl;
    if (!wl->serial_observer || !popup_wl_alive(wl)) return NULL;
    if (listener != group && wl_display_dispatch_queue_pending(wl->display, wl->queue) < 0) return NULL;
    if (!wl->serial_observer(wl->serial_context, RuneSerialActivation, 0, 0, 0, false, input)) return NULL;
    struct wl_seat *seat = popup_wl_live_seat(listener, input->seat);
    if (seat) *source = resolve_source(group, input->surface);
    return seat;
}

// A grab can only consume a press on this window or one of its own
// popups. Keyboard releases and focus changes use different rules from
// activation. A seat loss can expose an earlier press on another seat.
bool popup_wl_latest(RuneLinuxPopupGroup *group, RuneLinuxPopupInput *out) {
    if (!popup_wl_alive(group->wl)) return false;
    struct PopupWaylandGroup *wl = group->wl;
    if (wl->serial_observer) {
        RuneLinuxSerialValue input = {0};
        uint32_t id = wl->grab_surface ? wl->grab_surface : wl->owner_id;
        if (!wl->serial_observer(wl->serial_context, RuneSerialGrab, 0, id, 0, false, &input)) {
            if (id == wl->owner_id ||
                !wl->serial_observer(wl->serial_context, RuneSerialGrab, 0, wl->owner_id, 0, false, &input))
                return false;
        }
        if (!popup_wl_live_seat(group, input.seat)) return false;
        if (!group->latest.generation || group->latest.seat != input.seat ||
            group->latest.serial != input.serial || group->latest.kind != input.kind) {
            if (!++wl->input_generation) ++wl->input_generation;
            wl->grab_surface = input.surface;
            group->latest = (RuneLinuxPopupInput){ .seat = input.seat, .serial = input.serial,
                .kind = input.kind, .generation = wl->input_generation };
        }
    }
    if (!group->latest.generation) return false;
    *out = group->latest;
    return true;
}
#endif
