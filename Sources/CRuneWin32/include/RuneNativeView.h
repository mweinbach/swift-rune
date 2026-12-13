#ifndef RUNE_NATIVE_VIEW_H
#define RUNE_NATIVE_VIEW_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneWinViewSlot RuneWinViewSlot;
typedef struct RuneWinViewHost RuneWinViewHost;
typedef struct {
    RuneWinViewSlot *slot;
    int32_t x, y, width, height;
    int32_t show, move;
} RuneWinViewPosition;

enum {
    RUNE_VIEW_CLICKED = 1,
    RUNE_VIEW_ENTERED = 2,
    RUNE_VIEW_REFUSED = 3,
    RUNE_VIEW_TABBED_OUT = 4,
    RUNE_VIEW_CHILDREN_CHANGED = 5
};
typedef void (*RuneWinViewEvent)(void *context, uint64_t id, int32_t kind, uint64_t value);

// All calls and callbacks run on the window thread. A slot owns the
// returned container HWND even when parked outside the window hierarchy.
RuneWinViewSlot *rune_win_view_create(uint64_t id, void *context, RuneWinViewEvent notify);
void rune_win_view_destroy(RuneWinViewSlot *slot);
void *rune_win_view_handle(RuneWinViewSlot *slot);
uintptr_t rune_win_view_clip(RuneWinViewSlot *slot);
int32_t rune_win_view_occupied(RuneWinViewSlot *slot);
int32_t rune_win_view_attached(RuneWinViewSlot *slot, RuneWinViewHost *host);

RuneWinViewHost *rune_win_views_create(void *parent, void *context, RuneWinViewEvent notify);
void rune_win_views_destroy(RuneWinViewHost *host);
int32_t rune_win_view_attach(RuneWinViewSlot *slot, RuneWinViewHost *host);
void rune_win_view_detach(RuneWinViewSlot *slot, RuneWinViewHost *host);
void rune_win_view_set_enabled(RuneWinViewSlot *slot, int32_t enabled);
void rune_win_view_set_inner(RuneWinViewSlot *slot, int32_t x, int32_t y, int32_t w, int32_t h);
int32_t rune_win_view_set_region(RuneWinViewSlot *slot, int32_t right, int32_t bottom, int32_t ellipse);
size_t rune_win_views_order(RuneWinViewHost *host, uintptr_t *values, size_t capacity);
int32_t rune_win_views_place(RuneWinViewHost *host, const RuneWinViewPosition *ops, size_t count, int32_t reorder);
void rune_win_views_enter(RuneWinViewHost *host, uint64_t id, int32_t backward, uint64_t sequence);
void rune_win_views_reclaim(RuneWinViewHost *host, uint64_t id, int32_t if_idle);
int32_t rune_win_views_focused(RuneWinViewHost *host);

#ifdef __cplusplus
}
#endif
#endif
