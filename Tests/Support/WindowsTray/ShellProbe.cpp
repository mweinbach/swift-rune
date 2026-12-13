// Standalone integration probe. Compile with Sources/CRuneWin32/Tray.cpp and
// link user32, gdi32, shell32 and comctl32. Only touches its own tray HWND.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <atomic>
#include <cassert>
#include <cstdio>
#include <cwchar>
#include "RuneWinShellItems.h"

constexpr UINT callback = WM_APP + 1;

struct Probe {
    HWND hwnd = nullptr;
    RuneWinTray *tray = nullptr;
    std::atomic<int> opened{0}, activations{0}, picked{0}, timerTurns{0};
    HANDLE finished = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HANDLE released = CreateEventW(nullptr, TRUE, FALSE, nullptr);
};

static const uint16_t *utf16(const wchar_t *s) {
    return reinterpret_cast<const uint16_t *>(s);
}

static BOOL CALLBACK findWindow(HWND hwnd, LPARAM data) {
    DWORD pid;
    GetWindowThreadProcessId(hwnd, &pid);
    if (pid != GetCurrentProcessId()) return TRUE;
    wchar_t name[128] = {};
    GetClassNameW(hwnd, name, 128);
    if (wcscmp(name, L"RuneSwift.Tray")) return TRUE;
    reinterpret_cast<Probe *>(data)->hwnd = hwnd;
    return FALSE;
}

static void event(void *ctx, const uint16_t *key) {
    Probe &p = *static_cast<Probe *>(ctx);
    if (!key) ++p.activations;
    else ++p.picked;
}

static void release(void *ctx) {
    SetEvent(static_cast<Probe *>(ctx)->released);
}

static void status(void *ctx, int32_t state);
static RuneWinTraySpec *makeSpec(bool initial) {
    const uint8_t rgba[] = { 10, 120, 230, 125, 255, 0, 0, 0 };
    const uint16_t *tip = utf16(L"Native tray probe");
    auto *spec = initial ? rune_win_tray_spec(tip, rgba, 2, 1) : rune_win_tray_spec_keeping_icon(tip);
    assert(spec);
    rune_win_tray_options(spec, !initial, status);
    rune_win_tray_node(spec, 0, nullptr, utf16(L"Nested && shortcut"), 1, 0);
    rune_win_tray_node(spec, 1, utf16(L"hidden"), utf16(L"Disabled"), 0, MF_GRAYED);
    rune_win_tray_node(spec, 1, utf16(L"check"), utf16(L"Tick\tCtrl+Q"), 1, MF_CHECKED);
    rune_win_tray_node(spec, 0, nullptr, nullptr, 0, 0);
    rune_win_tray_node(spec, 0, utf16(L"quit"), utf16(L"Quit"), 1, 0);
    return spec;
}

static void CALLBACK modalTimer(HWND hwnd, UINT, UINT_PTR timer, DWORD) {
    auto &p = *reinterpret_cast<Probe *>(timer);
    KillTimer(hwnd, timer);
    int turn = ++p.timerTurns;
    if (turn == 1) {
        // Both requests revisit the callback within the first modal loop.
        // They must cancel it and schedule a single deferred reopen.
        SendMessageW(hwnd, callback, 1, WM_RBUTTONUP);
        SendMessageW(hwnd, callback, 1, WM_CONTEXTMENU);
    } else {
        EndMenu();
        SetEvent(p.finished);
    }
}

static void status(void *ctx, int32_t state) {
    if (state != 2) return;
    auto &p = *static_cast<Probe *>(ctx);
    int count = ++p.opened;
    if (count == 1) {
        // Open callback may swap the model and reenter before tracking.
        rune_win_tray_update(p.tray, makeSpec(false));
        SendMessageW(p.hwnd, callback, 1, WM_CONTEXTMENU);
        assert(p.opened == 1);
    }
    assert(SetTimer(p.hwnd, reinterpret_cast<UINT_PTR>(&p), 70, modalTimer));
}

int main() {
    Probe p;
    uint32_t w = 0, h = 0, error = 0;
    rune_win_tray_target_size(&w, &h);
    assert(w > 0 && h > 0);
    p.tray = rune_win_tray_open(makeSpec(true), &p, event, release, &error);
    assert(p.tray && !error);
    EnumWindows(findWindow, reinterpret_cast<LPARAM>(&p));
    assert(p.hwnd);
    int32_t rect[4];
    if (rune_win_tray_rect(p.tray, rect)) assert(rect[2] > 0 && rect[3] > 0);
    SendMessageW(p.hwnd, callback, 2, WM_LBUTTONUP); // unrelated identifier
    SendMessageW(p.hwnd, callback, 1, WM_LBUTTONUP);
    SendMessageW(p.hwnd, callback, 1, 0x0401); // NIN_KEYSELECT
    assert(p.activations == 2 && !p.opened && !p.picked);
    assert(PostMessageW(p.hwnd, callback, 1, WM_RBUTTONUP));
    assert(WaitForSingleObject(p.finished, 5000) == WAIT_OBJECT_0);
    SendMessageW(p.hwnd, WM_NULL, 0, 0);
    assert(p.opened == 2 && p.timerTurns == 2 && p.picked == 0);
    ResetEvent(p.finished);
    assert(PostMessageW(p.hwnd, callback, 1, WM_LBUTTONUP));
    assert(WaitForSingleObject(p.finished, 5000) == WAIT_OBJECT_0);
    SendMessageW(p.hwnd, WM_NULL, 0, 0);
    assert(p.opened == 3 && p.activations == 2);
    UINT taskbar = RegisterWindowMessageW(L"TaskbarCreated");
    if (taskbar) SendMessageW(p.hwnd, taskbar, 0, 0);
    std::printf("%d activations, %d opens, %d nested timers, host %d after restart\n",
                p.activations.load(), p.opened.load(), p.timerTurns.load(), rune_win_tray_host_shown(p.tray));
    rune_win_tray_close(p.tray);
    assert(WaitForSingleObject(p.released, 5000) == WAIT_OBJECT_0 && !IsWindow(p.hwnd));
    CloseHandle(p.finished);
    CloseHandle(p.released);
}
