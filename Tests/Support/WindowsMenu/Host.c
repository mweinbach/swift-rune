// Link this standalone HWND probe with User32 and Comctl32.
// Mirrors native_menu/win32_tests.rs including removal by foreign chrome.
#include "../../../Sources/CRuneWin32/Menus.c"
#include <assert.h>
#include <stdio.h>

static unsigned starts, stops, picks;
uintptr_t rune_win_start_menu_turns(void *hwnd) {
    assert(hwnd);
    ++starts;
    return 41;
}
void rune_win_stop_menu_turns(void *hwnd, uintptr_t token) {
    assert(hwnd);
    if (token) {
        assert(token == 41);
        ++stops;
    }
}

static void selected(void *user, uint32_t command, uint64_t revision) {
    assert(user == &picks);
    assert(command == RUNE_WIN_MENU_COMMAND_BASE);
    assert(revision == 7);
    ++picks;
}

static RuneWinMenuDraft *draft(void) {
    RuneWinMenuDraft *d = rune_win_menu_begin();
    assert(d);
    assert(rune_win_menu_section(d, (const uint16_t *)L"&File"));
    assert(rune_win_menu_item(d, RUNE_WIN_MENU_COMMAND_BASE, (const uint16_t *)L"&Open", 1, 1));
    assert(rune_win_menu_item(d, RUNE_WIN_MENU_COMMAND_BASE + 1, (const uint16_t *)L"Disabled", 0, 0));
    return d;
}

int main(void) {
    HWND w = CreateWindowExW(0, L"STATIC", L"private Rune HMENU test", WS_OVERLAPPEDWINDOW,
                             40, 40, 540, 420, NULL, NULL, GetModuleHandleW(NULL), NULL);
    assert(w);
    RECT before, after;
    assert(GetClientRect(w, &before));
    RuneWinMenu *m = rune_win_menu_open(w, &picks, selected);
    assert(m && !rune_win_menu_attached(m));
    RuneWinMenuDraft *d = draft();
    assert(rune_win_menu_install(m, d, 7));
    rune_win_menu_dispose(d);
    assert(rune_win_menu_attached(m));
    assert(GetClientRect(w, &after));
    assert(before.bottom == after.bottom && before.right == after.right);

    const UINT command = RUNE_WIN_MENU_COMMAND_BASE;
    SendMessageW(w, WM_COMMAND, command, 0);
    SendMessageW(w, WM_COMMAND, command + 1, 0);
    SendMessageW(w, WM_COMMAND, MAKEWPARAM(command, 1), 0);
    SendMessageW(w, WM_COMMAND, command, (LPARAM)w);
    assert(picks == 1);
    SendMessageW(w, WM_ENTERMENULOOP, 0, 0);
    SendMessageW(w, WM_ENTERMENULOOP, 1, 0);
    assert(rune_win_menu_tracking(m));
    assert(!rune_win_menu_install(m, NULL, 8));
    SendMessageW(w, WM_EXITMENULOOP, 1, 0);
    assert(rune_win_menu_tracking(m) && starts == 1 && stops == 0);
    SendMessageW(w, WM_EXITMENULOOP, 0, 0);
    assert(!rune_win_menu_tracking(m) && stops == 1);

    HMENU bar = GetMenu(w);
    assert(SetMenu(w, NULL) && !rune_win_menu_attached(m));
    SendMessageW(w, WM_COMMAND, command, 0);
    assert(picks == 1);
    assert(SetMenu(w, bar) && rune_win_menu_attached(m));
    assert(rune_win_menu_install(m, NULL, 8));
    assert(!rune_win_menu_attached(m) && !IsMenu(bar));

    d = draft();
    assert(rune_win_menu_install(m, d, 9));
    rune_win_menu_dispose(d);
    bar = GetMenu(w);
    HMENU other = CreateMenu();
    assert(other && SetMenu(w, other));
    assert(!rune_win_menu_attached(m));
    rune_win_menu_close(m);
    assert(GetMenu(w) == other && IsMenu(other) && !IsMenu(bar));
    assert(SetMenu(w, NULL));
    DestroyMenu(other);

    m = rune_win_menu_open(w, &picks, selected);
    d = draft();
    assert(rune_win_menu_install(m, d, 10));
    rune_win_menu_dispose(d);
    assert(rune_win_menu_attached(m));
    DestroyWindow(w);
    assert(!rune_win_menu_attached(m));
    rune_win_menu_close(m);
    puts("Windows menu ownership, dispatch, nesting and detachment passed");
    return 0;
}
