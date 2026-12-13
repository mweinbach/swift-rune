#pragma once
#include <stdbool.h>
#include <stdint.h>

struct RuneLinuxWindow;
typedef struct RuneLinuxMenu RuneLinuxMenu;
typedef struct RuneLinuxMenuTree RuneLinuxMenuTree;

typedef struct {
    bool bus_served, window_announced, registrar_owned, disconnected;
} RuneLinuxMenuStatus;

typedef struct {
    int32_t id;
    uint64_t revision;
} RuneLinuxMenuAction;

// Build in pre-order. NULL label = separator, checked = -1 for non-checkable
// items, shortcut = tab-separated X keysyms or NULL for no shortcut.
RuneLinuxMenuTree *rune_linux_menu_tree(uint32_t layout_revision, uint64_t action_revision);
void rune_linux_menu_add(RuneLinuxMenuTree *tree, int32_t id, int32_t parent, const char *label,
                         bool enabled, bool submenu, int32_t checked, const char *shortcut);

// UI thread only. Both open and update consume the tree, even on failure.
// Detach before releasing or hiding the SDL window.
RuneLinuxMenu *rune_linux_menu_open(struct RuneLinuxWindow *host, RuneLinuxMenuTree *tree);
void rune_linux_menu_update(RuneLinuxMenu *menu, RuneLinuxMenuTree *tree);
RuneLinuxMenuStatus rune_linux_menu_poll(RuneLinuxMenu *menu);
bool rune_linux_menu_next(RuneLinuxMenu *menu, RuneLinuxMenuAction *action);
void rune_linux_menu_close(RuneLinuxMenu *menu);
void rune_linux_menu_shutdown(void);
