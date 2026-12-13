#ifndef RUNE_WIN_OVERLAY_H
#define RUNE_WIN_OVERLAY_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
struct RuneWinWindow;
typedef struct RuneMouseWatch RuneMouseWatch;
typedef void (*RuneMouseSample)(void *owner, int32_t x, int32_t y);
// The callback runs on the hook thread and must only update its mailbox.
RuneMouseWatch *rune_win_mouse_watch(void *owner, RuneMouseSample callback);
typedef void (*RuneWinDesktopPointerSample)(void *owner, int32_t x, int32_t y, uint32_t message, uint32_t data);
RuneMouseWatch *rune_win_observe_desktop_pointer(void *owner, RuneWinDesktopPointerSample sample);
int rune_win_mouse_watch_active(const RuneMouseWatch *watch);
void rune_win_mouse_unwatch(RuneMouseWatch *watch);
int rune_win_overlay_pointer(int32_t *x, int32_t *y);
void rune_win_overlay_place(struct RuneWinWindow *window, int32_t x, int32_t y, int32_t width, int32_t height);
int rune_win_overlay_setup(struct RuneWinWindow *window, int can_take_keys);
// Omitting WS_EX_LAYERED is a GPU backdrop diagnostic. CPU overlays always
// keep their layered style, even when this flag is set before promotion.
int rune_win_overlay_setup_mode(struct RuneWinWindow *window, int can_take_keys, int omit_layered);
int32_t rune_win_overlay_layered(struct RuneWinWindow *window, const uint8_t *pixels,
                                 int32_t width, int32_t height, int32_t stride_bytes,
                                 int32_t x, int32_t y, uint8_t alpha, const int32_t *dirty);
void rune_win_overlay_discard(struct RuneWinWindow *window);
int rune_win_overlay_promote(struct RuneWinWindow *window);
int rune_win_overlay_set_keys(struct RuneWinWindow *window, int can_take_keys);
int rune_win_overlay_request_keys(struct RuneWinWindow *window);
int rune_win_is_overlay_hwnd(void *hwnd);
int rune_win_overlay_exclude(struct RuneWinWindow *window, int on);
void rune_win_overlay_alpha(struct RuneWinWindow *window, uint8_t alpha);
void rune_win_overlay_raise(struct RuneWinWindow *window);
void rune_win_overlay_due(struct RuneWinWindow *window, uint32_t after_ms);
void rune_win_overlay_observed(struct RuneWinWindow *window);
void rune_win_overlay_release_pointer(struct RuneWinWindow *window);
int rune_win_overlay_work_area(int32_t x, int32_t y, int32_t *top, int32_t *bottom);
typedef struct { void *dc; void *gl; } RuneOverlayGLBinding;
int rune_win_overlay_bind(struct RuneWinWindow *window, RuneOverlayGLBinding *previous);
void rune_win_overlay_restore(RuneOverlayGLBinding previous);

// Retained, non-activating owned popups. Unlike system menus their contents
// use an independent Rune GL context and a live event callback.
typedef struct {
    int32_t left, top, right, bottom;
} RuneWinPopupWorkArea;
int rune_win_panel_origin(struct RuneWinWindow *owner, int32_t *x, int32_t *y, uint32_t *dpi);
int rune_win_panel_work_area(int32_t x, int32_t y, RuneWinPopupWorkArea *area);
int rune_win_panel_setup(struct RuneWinWindow *window, struct RuneWinWindow *owner, int passive);
int rune_win_panel_place(struct RuneWinWindow *window, int32_t x, int32_t y, int32_t width,
                         int32_t height, int reveal);
void rune_win_panel_save_context(RuneOverlayGLBinding *previous);
void rune_win_panel_ime_caret(struct RuneWinWindow *window, struct RuneWinWindow *root,
                             int32_t x, int32_t y);
void rune_win_panel_close(struct RuneWinWindow *window);
#ifdef __cplusplus
}
#endif
#endif
