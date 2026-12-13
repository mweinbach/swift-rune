#ifndef RUNE_WIN_POPUP_H
#define RUNE_WIN_POPUP_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneWinPopupMenu RuneWinPopupMenu;
typedef enum { RuneWinMenuFollowSystem = 1, RuneWinMenuDark = 2, RuneWinMenuLight = 3 } RuneWinMenuScheme;
void rune_win_menu_scheme(RuneWinMenuScheme scheme);
void rune_win_menu_effects(int32_t mode, int32_t refresh, int32_t flush);
typedef int32_t (*RuneWinMenuThemeScope)(int32_t enter, int32_t dark);
typedef int32_t (*RuneWinMenuQueryScope)(int32_t enter, const uint16_t *area, uint32_t length);
typedef uint32_t (*RuneWinPopupKey)(void *context, uint32_t vk, uint32_t mods, uint32_t shortcut_scalar);
typedef void (*RuneWinPopupDone)(void *context, uint32_t command);

// Thread-bound idle turns while the native menu loop owns the GUI thread.
// The context stays with the caller and must be uninstalled before it expires.
typedef void (*RuneWinMenuTurn)(void *context);
void rune_win_set_menu_turn(void *context, RuneWinMenuTurn callback);
uintptr_t rune_win_start_menu_turns(void *hwnd);
void rune_win_stop_menu_turns(void *hwnd, uintptr_t token);

RuneWinPopupMenu *rune_win_popup_create(void);
// A submenu is owned by its parent. Labels are UTF-16 and ampersands are literal.
RuneWinPopupMenu *rune_win_popup_submenu(RuneWinPopupMenu *parent, const uint16_t *title, int enabled);
// Command zero creates a separator.
int rune_win_popup_item(RuneWinPopupMenu *parent, uint32_t command, const uint16_t *label, int enabled, int checked);
// Formatted labels already include Win32 access keys, escaped ampersands and a shortcut column.
RuneWinPopupMenu *rune_win_popup_submenu_formatted(RuneWinPopupMenu *parent, const uint16_t *title, int enabled);
int rune_win_popup_item_formatted(RuneWinPopupMenu *parent, uint32_t command, const uint16_t *label, int enabled, int checked);
void rune_win_popup_dispose(RuneWinPopupMenu *root);

// Call on the owning window thread. Successful posting transfers ownership of root
// and resolves done exactly once (zero on dismissal). On failure the caller owns root.
// Position and size are client DIPs. rtl < 0 follows the native window layout.
int rune_win_popup_show(void *hwnd, RuneWinPopupMenu *root, double x, double y, double width, double height,
                        int rect_anchor, int rtl, uint32_t positioned, void *context,
                        RuneWinPopupKey key, RuneWinPopupDone done);
int rune_win_popup_show_scoped(void *hwnd, RuneWinPopupMenu *root, double x, double y, double width, double height,
                               int rect_anchor, int rtl, uint32_t positioned, void *context,
                               RuneWinPopupKey key, RuneWinPopupDone done, int dark, RuneWinMenuThemeScope scope);
// Cancels pending or open tracking and delivers its dismissal before returning.
void rune_win_popup_cancel(void *hwnd);
// A stationary pointer receives no new mouse move when a popup closes.
int rune_win_popup_pointer(void *hwnd, float *x, float *y);

#ifdef __cplusplus
}
#endif
#endif
