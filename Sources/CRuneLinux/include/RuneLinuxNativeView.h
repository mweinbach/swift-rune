#pragma once
// NativeView slots are confined to the UI thread. Public handles returned
// by rune_linux_view_handles are borrowed, just like their parent handles.
typedef struct RuneLinuxView RuneLinuxView;
typedef struct { int32_t x, y, width, height; } RuneLinuxViewRect;
typedef struct { int16_t x, y; uint16_t width, height; } RuneLinuxViewBand;
enum {
    RuneViewInvalid = 1, RuneViewChildrenChanged = 2, RuneViewFocusChanged = 4,
    RuneViewChangeClip = 1, RuneViewChangeInner = 2, RuneViewChangeClipShape = 4,
    RuneViewChangeInnerShape = 8, RuneViewChangeInput = 16, RuneViewAllChanges = 31,
};
RuneLinuxView *rune_linux_view_create(const RuneLinuxNativeHandles *parent, uint32_t wake_type);
bool rune_linux_view_reparent(RuneLinuxView *view, const RuneLinuxNativeHandles *parent);
bool rune_linux_view_handles(RuneLinuxView *view, RuneLinuxNativeHandles *out);
uint8_t rune_linux_view_shape(RuneLinuxView *view);
bool rune_linux_view_apply(RuneLinuxView *view, RuneLinuxViewRect clip, RuneLinuxViewRect inner,
                           const RuneLinuxViewBand *clip_mask, int clip_count,
                           const RuneLinuxViewBand *inner_mask, int inner_count, bool hit, int changes);
void rune_linux_view_stack(RuneLinuxView *const *bottom_to_top, int count);
void rune_linux_view_commit(const RuneLinuxNativeHandles *parent);
bool rune_linux_view_has_children(RuneLinuxView *view);
void rune_linux_views_pump(void);
int rune_linux_view_take_events(RuneLinuxView *view);
bool rune_linux_view_enter(RuneLinuxView *view, bool backwards, bool occupied);
bool rune_linux_view_focused(RuneLinuxView *view);
void rune_linux_view_reclaim(RuneLinuxView *view);
void rune_linux_view_hide(RuneLinuxView *view);
void rune_linux_view_destroy(RuneLinuxView *view);
void rune_linux_views_display_closing(void);
