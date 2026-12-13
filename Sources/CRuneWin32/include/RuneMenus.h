#ifndef RUNE_WIN_MENUS_H
#define RUNE_WIN_MENUS_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneWinMenu RuneWinMenu;
typedef struct RuneWinMenuDraft RuneWinMenuDraft;
// Menu items carry Win32 `WM_COMMAND` ids in this range (`native_menu/win32.rs`, 5edfbe9aa): clear
// of standard dialog ids (1..11) and WM_SYSCOMMAND's 0xF000.. range.
#define RUNE_WIN_MENU_COMMAND_BASE 0x1000u
#define RUNE_WIN_MENU_COMMAND_MAX 0xEFFFu
// Nested submenus deeper than this are refused.
#define RUNE_WIN_MENU_DEPTH 16
// `select` receives the `WM_COMMAND` id of a chosen menu item and the installed revision.
typedef void (*RuneWinMenuSelect)(void *owner, uint32_t command, uint64_t revision);
RuneWinMenu *rune_win_menu_open(void *hwnd, void *owner, RuneWinMenuSelect select);
void rune_win_menu_close(RuneWinMenu *menu);
int rune_win_menu_tracking(RuneWinMenu *menu);
// True only while this exact bar is still attached to its live HWND.
int rune_win_menu_attached(const RuneWinMenu *menu);
RuneWinMenuDraft *rune_win_menu_begin(void);
int rune_win_menu_section(RuneWinMenuDraft *draft, const uint16_t *title);
int rune_win_menu_item(RuneWinMenuDraft *draft, uint32_t command, const uint16_t *label, int enabled, int checked);
// Appends a nested submenu (MF_POPUP) to the current popup with Win32 `flags` (MF_GRAYED,
// MF_CHECKED) and makes it current until the matching rune_win_menu_submenu_end.
int rune_win_menu_submenu_begin(RuneWinMenuDraft *draft, const uint16_t *label, uint32_t flags);
int rune_win_menu_submenu_end(RuneWinMenuDraft *draft);
// Passing NULL as draft removes the bar. The caller releases draft on either outcome.
int rune_win_menu_install(RuneWinMenu *menu, RuneWinMenuDraft *draft, uint64_t revision);
void rune_win_menu_dispose(RuneWinMenuDraft *draft);
#ifdef __cplusplus
}
#endif
#endif
