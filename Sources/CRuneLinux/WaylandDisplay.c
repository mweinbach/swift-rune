#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxWayland.h"
#include <pthread.h>
#include <stdlib.h>

// SDL may recycle a wl_display address on the next run. A pointer-only map
// would silently revive all the previous connection's proxies in that case.
struct DisplayGeneration {
    struct wl_display *display;
    uint64_t generation;
    struct DisplayGeneration *next;
};
static pthread_mutex_t display_lock = PTHREAD_MUTEX_INITIALIZER;
static struct DisplayGeneration *displays;
static uint64_t last_generation;

static struct DisplayGeneration **lookup(struct wl_display *display) {
    struct DisplayGeneration **link = &displays;
    while (*link && (*link)->display != display) link = &(*link)->next;
    return link;
}

static uint64_t register_display(struct wl_display *display, bool fresh) {
    if (!display) return 0;
    pthread_mutex_lock(&display_lock);
    struct DisplayGeneration **link = lookup(display);
    if (!*link) {
        *link = calloc(1, sizeof **link);
        if (*link) (*link)->display = display;
        fresh = true;
    }
    if (*link && fresh) {
        if (++last_generation == 0) ++last_generation;
        (*link)->generation = last_generation;
    }
    uint64_t result = *link ? (*link)->generation : 0;
    pthread_mutex_unlock(&display_lock);
    return result;
}

uint64_t rune_linux_wayland_mark_display_live(struct wl_display *display) {
    return register_display(display, true);
}

uint64_t rune_linux_wayland_bind_display(struct wl_display *display) {
    // Overlay and embedded surfaces can arrive from a foreign display owner.
    return register_display(display, false);
}

void rune_linux_wayland_mark_display_dead(struct wl_display *display) {
    if (!display) return;
    pthread_mutex_lock(&display_lock);
    struct DisplayGeneration **link = lookup(display);
    struct DisplayGeneration *entry = *link;
    if (entry) *link = entry->next;
    pthread_mutex_unlock(&display_lock);
    free(entry);
}

static uint64_t current_generation(struct wl_display *display) {
    if (!display) return 0;
    pthread_mutex_lock(&display_lock);
    const struct DisplayGeneration *entry = *lookup(display);
    uint64_t result = entry ? entry->generation : 0;
    pthread_mutex_unlock(&display_lock);
    return result;
}

bool rune_linux_wayland_display_matches(struct wl_display *display, uint64_t generation) {
    return generation && current_generation(display) == generation;
}

bool rune_linux_wayland_display_alive(struct wl_display *display) {
    return current_generation(display) != 0;
}
#endif
