// Standalone test. Link Sources/CRuneWin32/Popup.c with comctl32 and user32.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <wchar.h>
#include "RuneWinPopup.h"

typedef struct Owner {
    HWND hwnd;
    unsigned replies;
    uint32_t command;
} Owner;

static Owner first, second;
static unsigned ticks, enters, turns, nesting;
static int stage;
static unsigned scopes, restores;
static int active_theme = -1;

static int32_t theme_scope(int32_t enter, int32_t value) {
    int previous = active_theme;
    if (enter) {
        assert(previous == -1);
        assert(value == (scopes == 0));
        ++scopes;
    } else {
        assert(previous >= 0 && value == -1);
        ++restores;
    }
    active_theme = value;
    return previous;
}

static void pump(DWORD ms) {
    DWORD until = GetTickCount() + ms;
    do {
        MSG message;
        if (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        } else Sleep(1);
    } while ((LONG)(until - GetTickCount()) > 0);
}

static HWND window(int x) {
    WNDCLASSW cls = { .lpfnWndProc = DefWindowProcW, .hInstance = GetModuleHandleW(NULL),
                      .lpszClassName = L"RunePopupProbe" };
    assert(RegisterClassW(&cls) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS);
    HWND hwnd = CreateWindowExW(0, cls.lpszClassName, L"Rune popup test", WS_OVERLAPPEDWINDOW,
                                x, 60, 300, 195, NULL, NULL, GetModuleHandleW(NULL), NULL);
    assert(hwnd);
    ShowWindow(hwnd, SW_SHOWNORMAL);
    UpdateWindow(hwnd);
    return hwnd;
}

static void done(void *context, uint32_t command) {
    Owner *owner = context;
    owner->replies++;
    owner->command = command;
}

static const uint16_t *wide(const wchar_t *text) { return (const uint16_t *)text; }

static RuneWinPopupMenu *model(void) {
    RuneWinPopupMenu *menu = rune_win_popup_create();
    assert(menu);
    assert(rune_win_popup_item(menu, 41, wide(L"A&B"), 1, 0));
    assert(rune_win_popup_item(menu, 0, NULL, 0, 0));
    RuneWinPopupMenu *sub = rune_win_popup_submenu_formatted(menu, wide(L"&File"), 1);
    assert(sub);
    assert(rune_win_popup_item_formatted(sub, 42, wide(L"&Open && read\tCtrl+O"), 0, 1));
    wchar_t text[64] = {0};
    GetMenuStringW((HMENU)menu, 0, text, 64, MF_BYPOSITION);
    assert(wcscmp(text, L"A&&B") == 0);
    GetMenuStringW((HMENU)menu, 2, text, 64, MF_BYPOSITION);
    assert(wcscmp(text, L"&File") == 0);
    GetMenuStringW((HMENU)sub, 0, text, 64, MF_BYPOSITION);
    assert(wcscmp(text, L"&Open && read\tCtrl+O") == 0);
    UINT state = GetMenuState((HMENU)sub, 42, MF_BYCOMMAND);
    assert(state != UINT_MAX && (state & MF_CHECKED) && (state & MF_GRAYED));
    return menu;
}

static int show(Owner *owner) {
    RuneWinPopupMenu *menu = model();
    int posted = rune_win_popup_show_scoped(owner->hwnd, menu, 20, 24, 24, 10, 1, -1, 41, owner,
                                            NULL, done, owner == &first, theme_scope);
    if (!posted) rune_win_popup_dispose(menu);
    return posted;
}

static void tick(void *context) {
    assert(context == &ticks);
    assert(!nesting);
    ++nesting;
    ++ticks;
    if (stage == 0 && !enters) {
        ++enters;
        // Force another timer to dispatch on the same stack.
        pump(65);
    } else if (stage == 1) {
        ++turns;
        if (turns == 1) {
            assert(!show(&first));
            assert(show(&second)); // must wait for the first modal loop
        } else if (turns == 3) {
            assert(first.replies == 1 && second.replies == 0);
            rune_win_popup_cancel(first.hwnd);
            assert(first.replies == 2 && !first.command);
        } else if (turns == 4) {
            assert(first.replies == 2 && second.replies == 0);
            rune_win_popup_cancel(second.hwnd);
        }
    } else if (stage == 2) {
        rune_win_popup_cancel(second.hwnd);
    }
    --nesting;
}

static void CALLBACK timeout(HWND hwnd, UINT msg, UINT_PTR id, DWORD time) {
    (void)hwnd; (void)msg; (void)id; (void)time;
    fputs("native menu timeout\n", stderr);
    ExitProcess(3);
}

int main(void) {
    first.hwnd = window(80);
    second.hwnd = window(420);
    pump(40);
    rune_win_set_menu_turn(&ticks, tick);
    uintptr_t outer = rune_win_start_menu_turns(first.hwnd);
    uintptr_t inner = rune_win_start_menu_turns(first.hwnd);
    assert(outer && inner && outer != inner);
    pump(140);
    assert(enters == 1 && ticks >= 2);
    unsigned previous = ticks;
    rune_win_stop_menu_turns(first.hwnd, inner);
    pump(85);
    assert(ticks > previous);
    rune_win_stop_menu_turns(first.hwnd, outer);
    previous = ticks;
    pump(60);
    assert(ticks == previous);

    // Cancelling a posted menu is immediate, idempotent and caller-owned on failure.
    assert(show(&first));
    assert(!show(&first));
    rune_win_popup_cancel(first.hwnd);
    rune_win_popup_cancel(first.hwnd);
    pump(60);
    assert(first.replies == 1 && !first.command && ticks == previous);
    assert(!scopes && !restores);
    SetForegroundWindow(first.hwnd);
    pump(80);
    stage = 1;
    UINT_PTR watchdog = SetTimer(first.hwnd, 17, 5000, timeout);
    assert(watchdog);
    assert(show(&first));
    pump(500);
    assert(first.replies == 2 && second.replies == 1);
    assert(turns == 4 && !second.command);
    assert(scopes == 2 && restores == 2 && active_theme == -1);
    stage = 2;
    SetForegroundWindow(first.hwnd);
    assert(SetPropW(second.hwnd, L"RuneOverlayWindow", (HANDLE)1));
    HWND previousForeground = GetForegroundWindow();
    assert(show(&second));
    pump(250);
    assert(second.replies == 2 && !second.command);
    if (previousForeground == first.hwnd) assert(GetForegroundWindow() == first.hwnd);
    KillTimer(first.hwnd, watchdog);

    uintptr_t last = rune_win_start_menu_turns(second.hwnd);
    assert(last);
    DestroyWindow(second.hwnd);
    assert(!rune_win_start_menu_turns(second.hwnd));
    rune_win_stop_menu_turns(second.hwnd, last);
    assert(!show(&second));
    assert(show(&first));
    DestroyWindow(first.hwnd);
    assert(first.replies == 3 && !first.command);
    assert(scopes == 3 && restores == 3 && active_theme == -1);
    rune_win_set_menu_turn(NULL, NULL);
    printf("Passed %u native timer turns and %u modal requests\n", ticks, first.replies + second.replies);
}
