#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <stdlib.h>
#include "RuneMenus.h"
#include "RuneWinPopup.h"
#include "WindowRedraw.h"

struct RuneWinMenu {
    HWND hwnd;
    HMENU bar;
    void *owner;
    RuneWinMenuSelect select;
    uint64_t revision;
    int tracking;
    uintptr_t turns;
};
struct RuneWinMenuDraft {
    HMENU bar, section;
    // Popups enclosing the current one while nested submenus are being filled.
    HMENU stack[RUNE_WIN_MENU_DEPTH];
    int depth;
};

static LRESULT CALLBACK menu_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, UINT_PTR id, DWORD_PTR userdata) {
    RuneWinMenu *m = (RuneWinMenu *)userdata;
    switch (msg) {
    case WM_ENTERMENULOOP:
        if (!m->tracking && !wp) m->turns = rune_win_start_menu_turns(hwnd);
        ++m->tracking;
        break;
    case WM_EXITMENULOOP:
        if (m->tracking && !--m->tracking) {
            rune_win_stop_menu_turns(hwnd, m->turns);
            m->turns = 0;
        }
        // A menu revision received while the native menu was open may now be installed.
        rune_request_window_paint(hwnd, FALSE);
        break;
    case WM_COMMAND: {
        // Menu selections arrive as WM_COMMAND with lparam == 0 and HIWORD(wparam) == 0; ids
        // outside our range belong to child controls or the system (`menu_command_id`, 5edfbe9aa).
        UINT command = LOWORD(wp);
        if (lp == 0 && HIWORD(wp) == 0 && command >= RUNE_WIN_MENU_COMMAND_BASE &&
            command <= RUNE_WIN_MENU_COMMAND_MAX && rune_win_menu_attached(m)) {
            UINT state = GetMenuState(m->bar, command, MF_BYCOMMAND);
            if (state != (UINT)-1 && !(state & (MF_DISABLED | MF_GRAYED))) {
                m->select(m->owner, command, m->revision);
            }
            return 0;
        }
        break;
    }
    case WM_NCDESTROY:
        rune_win_stop_menu_turns(hwnd, m->turns);
        RemoveWindowSubclass(hwnd, menu_proc, id);
        if (m->bar && GetMenu(hwnd) != m->bar && IsMenu(m->bar)) DestroyMenu(m->bar);
        m->hwnd = NULL;
        m->bar = NULL; // DestroyWindow releases its attached menu.
        break;
    }
    return DefSubclassProc(hwnd, msg, wp, lp);
}

RuneWinMenu *rune_win_menu_open(void *hwnd, void *owner, RuneWinMenuSelect select) {
    if (!hwnd || !select) return NULL;
    RuneWinMenu *m = calloc(1, sizeof(*m));
    if (!m) return NULL;
    m->hwnd = (HWND)hwnd;
    m->owner = owner;
    m->select = select;
    if (!SetWindowSubclass(m->hwnd, menu_proc, (UINT_PTR)m, (DWORD_PTR)m)) {
        free(m);
        return NULL;
    }
    return m;
}

int rune_win_menu_tracking(RuneWinMenu *m) { return m && m->tracking; }

int rune_win_menu_attached(const RuneWinMenu *m) {
    return m && m->hwnd && m->bar && IsWindow(m->hwnd) && GetMenu(m->hwnd) == m->bar;
}

RuneWinMenuDraft *rune_win_menu_begin(void) {
    RuneWinMenuDraft *draft = calloc(1, sizeof(*draft));
    if (draft && !(draft->bar = CreateMenu())) { free(draft); return NULL; }
    return draft;
}

int rune_win_menu_section(RuneWinMenuDraft *draft, const uint16_t *title) {
    HMENU section = CreatePopupMenu();
    if (!section) return 0;
    if (!AppendMenuW(draft->bar, MF_STRING | MF_POPUP, (UINT_PTR)section, (const wchar_t *)title)) {
        DestroyMenu(section);
        return 0;
    }
    draft->section = section;
    draft->depth = 0;
    return 1;
}

int rune_win_menu_submenu_begin(RuneWinMenuDraft *draft, const uint16_t *label, uint32_t flags) {
    if (!draft || !draft->section || draft->depth >= RUNE_WIN_MENU_DEPTH) return 0;
    HMENU child = CreatePopupMenu();
    if (!child) return 0;
    // The parent owns `child` once AppendMenuW succeeds and destroys it with itself.
    if (!AppendMenuW(draft->section, MF_STRING | MF_POPUP | (flags & (MF_GRAYED | MF_CHECKED)),
                     (UINT_PTR)child, (const wchar_t *)label)) {
        DestroyMenu(child);
        return 0;
    }
    draft->stack[draft->depth++] = draft->section;
    draft->section = child;
    return 1;
}

int rune_win_menu_submenu_end(RuneWinMenuDraft *draft) {
    if (!draft || draft->depth <= 0) return 0;
    draft->section = draft->stack[--draft->depth];
    return 1;
}

int rune_win_menu_item(RuneWinMenuDraft *draft, uint32_t command, const uint16_t *label, int enabled, int checked) {
    if (!draft || !draft->section) return 0;
    if (!command) return AppendMenuW(draft->section, MF_SEPARATOR, 0, NULL);
    if (command < RUNE_WIN_MENU_COMMAND_BASE || command > RUNE_WIN_MENU_COMMAND_MAX) return 0;
    UINT flags = MF_STRING | (enabled ? MF_ENABLED : MF_GRAYED) | (checked ? MF_CHECKED : MF_UNCHECKED);
    return AppendMenuW(draft->section, flags, command, (const wchar_t *)label);
}

int rune_win_menu_install(RuneWinMenu *m, RuneWinMenuDraft *draft, uint64_t revision) {
    if (!m || !m->hwnd || m->tracking) return 0;
    RECT before, after, outer;
    BOOL sized = GetClientRect(m->hwnd, &before) && GetWindowRect(m->hwnd, &outer) &&
                 !IsZoomed(m->hwnd) && !IsIconic(m->hwnd);
    HMENU previous = m->bar;
    HMENU next = draft ? draft->bar : NULL;
    if (!SetMenu(m->hwnd, next)) return 0;
    m->bar = next;
    m->revision = revision;
    if (draft) draft->bar = NULL;
    if (previous) DestroyMenu(previous);
    DrawMenuBar(m->hwnd);
    // Keep the requested client area when adding/removing rows of menu chrome.
    if (sized && GetClientRect(m->hwnd, &after) && before.bottom != after.bottom) {
        SetWindowPos(m->hwnd, NULL, 0, 0, outer.right - outer.left,
                     outer.bottom - outer.top + before.bottom - after.bottom,
                     SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    }
    return 1;
}

void rune_win_menu_dispose(RuneWinMenuDraft *draft) {
    if (draft) {
        if (draft->bar) DestroyMenu(draft->bar);
        free(draft);
    }
}

void rune_win_menu_close(RuneWinMenu *m) {
    if (!m) return;
    if (m->hwnd) {
        rune_win_stop_menu_turns(m->hwnd, m->turns);
        RemoveWindowSubclass(m->hwnd, menu_proc, (UINT_PTR)m);
        // A custom frame can have replaced our HMENU behind the host's back.
        // Never detach the replacement or destroy an attached HMENU on failure.
        if (m->bar && rune_win_menu_attached(m)) {
            m->tracking = 0;
            (void)rune_win_menu_install(m, NULL, 0);
        } else if (m->bar && IsMenu(m->bar)) {
            DestroyMenu(m->bar);
        }
    }
    free(m);
}
#endif
