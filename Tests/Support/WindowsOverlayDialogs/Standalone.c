// Run only in a disposable session, e.g. Wine on a private Xvfb display.
// Build with CRuneWin32/{WindowMinimized,OverlayPointer}.c and
// CRuneDesktopServices/{windows,storage,dib}.c.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "CRuneWin32.h"
#include "RuneDesktopServices.h"

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "line %d failed %s (last error %lu)\n", __LINE__, #expr, GetLastError()); \
    ExitProcess(1); \
} } while (0)

static void pump(void) {
    MSG msg;
    while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    Sleep(5);
}

static volatile LONG moves, overlayMoves, downs, ups;
static void record(void *context, int32_t x, int32_t y, uint32_t message, uint32_t data) {
    (void)context; (void)x; (void)y; (void)data;
    if (message == WM_MOUSEMOVE) InterlockedIncrement(&moves);
    if (message == WM_LBUTTONDOWN) InterlockedIncrement(&downs);
    if (message == WM_LBUTTONUP) InterlockedIncrement(&ups);
}
static void overlay(void *context, int32_t x, int32_t y) {
    (void)context; (void)x; (void)y;
    InterlockedIncrement(&overlayMoves);
}

static void watch_pointer(HWND window) {
    RuneMouseWatch *one = rune_win_mouse_watch(NULL, overlay);
    RuneMouseWatch *two = rune_win_observe_desktop_pointer(NULL, record);
    CHECK(one && two && rune_win_mouse_watch_active(one) && rune_win_mouse_watch_active(two));
    POINT point = {55, 35};
    CHECK(ClientToScreen(window, &point));
    CHECK(SetCursorPos(point.x, point.y));
    for (int i = 0; i < 20; ++i) pump();
    CHECK(GetCursorPos(&point) && WindowFromPoint(point) == window);
    INPUT input[3] = {0};
    input[0].mi.dwFlags = MOUSEEVENTF_MOVE;
    input[0].mi.dx = 4;
    input[1].mi.dwFlags = MOUSEEVENTF_LEFTDOWN;
    input[2].mi.dwFlags = MOUSEEVENTF_LEFTUP;
    CHECK(SendInput(3, input, sizeof(INPUT)) == 3);
    for (int i = 0; i < 200 && (!moves || !overlayMoves || !ups); ++i) pump();
    CHECK(moves && overlayMoves && downs == 1 && ups == 1);
    rune_win_mouse_unwatch(two);
    LONG last = overlayMoves, total = moves;
    CHECK(rune_win_mouse_watch_active(one));
    CHECK(SendInput(1, input, sizeof(INPUT)) == 1);
    for (int i = 0; i < 200 && overlayMoves == last; ++i) pump();
    CHECK(overlayMoves > last && moves == total);
    rune_win_mouse_unwatch(one);
    two = rune_win_observe_desktop_pointer(NULL, record);
    CHECK(two && rune_win_mouse_watch_active(two));
    rune_win_mouse_unwatch(two);
    puts("shared mouse observer stopped independently of the overlay");
}

struct Picker {
    HANDLE begin;
    HWND parent;
    HWND dialog;
    int standalone;
    int result;
};

static DWORD WINAPI choose(void *data) {
    struct Picker *state = data;
    RuneDesktopPicker *picker = rune_picker_create();
    CHECK(picker && rune_picker_thread_id() == GetCurrentThreadId());
    CHECK(rune_picker_labels(picker, "Choose file", "Document"));
    if (!state->standalone) CHECK(rune_picker_labels(picker, NULL, ""));
    rune_picker_parent(picker, (uintptr_t)state->parent);
    if (state->standalone) rune_picker_standalone(picker);
    CHECK(WaitForSingleObject(state->begin, 20000) == WAIT_OBJECT_0);
    state->result = rune_picker_show(picker, 0, 0, 0, "Rune private picker", "", "");
    CHECK(rune_picker_count(picker) == 0);
    rune_picker_free(picker);
    return 0;
}

static BOOL CALLBACK find_dialog(HWND window, LPARAM data) {
    struct Picker *state = (void *)data;
    wchar_t name[160];
    if (IsWindowVisible(window) && GetWindowTextW(window, name, 160) &&
        !wcscmp(name, L"Rune private picker")) {
        state->dialog = window;
        return FALSE;
    }
    return TRUE;
}

static void close_picker(HWND window, int standalone) {
    struct Picker state = {.begin = CreateEventW(NULL, FALSE, FALSE, NULL), .parent = window,
                           .standalone = standalone, .result = -1};
    DWORD id = 0;
    HANDLE thread = CreateThread(NULL, 0, choose, &state, 0, &id);
    CHECK(state.begin && thread && id);
    CHECK(!rune_picker_close_dialogs(0));
    CHECK(!rune_picker_close_dialogs(id));
    CHECK(SetEvent(state.begin));
    ULONGLONG deadline = GetTickCount64() + 15000;
    while (GetTickCount64() < deadline && !state.dialog && WaitForSingleObject(thread, 0) == WAIT_TIMEOUT) {
        pump();
        EnumThreadWindows(id, find_dialog, (LPARAM)&state);
    }
    CHECK(state.dialog && IsWindowVisible(state.dialog));
    CHECK(GetWindow(state.dialog, GW_OWNER) == (standalone ? NULL : window));
    CHECK(rune_picker_close_dialogs(id));
    while (GetTickCount64() < deadline && WaitForSingleObject(thread, 0) == WAIT_TIMEOUT) pump();
    CHECK(WaitForSingleObject(thread, 0) == WAIT_OBJECT_0 && state.result == 0);
    CHECK(IsWindowVisible(window) && IsWindowEnabled(window));
    CHECK(!IsWindow(state.dialog));
    CloseHandle(thread);
    CloseHandle(state.begin);
    puts(standalone ? "cancelled standalone picker" : "cancelled owner-attached picker");
}

int main(int argc, char **argv) {
    const char *flag = getenv("RUNE_TEST_PRIVATE_WINDOWS");
    if (!flag || strcmp(flag, "1") || argc != 2 || strcmp(argv[1], "--private-desktop")) {
        fputs("This test requires a private desktop and moves its cursor.\n", stderr);
        return 2;
    }
    // WindowFromPoint skips static text controls. Use a normal top-level
    // window so the test can prove which window receives each input.
    WNDCLASSW wc = {.lpfnWndProc = DefWindowProcW, .hInstance = GetModuleHandleW(NULL),
                    .lpszClassName = L"RuneOverlayDialogProbe"};
    CHECK(RegisterClassW(&wc));
    HWND window = CreateWindowExW(0, wc.lpszClassName, L"Rune probe", WS_OVERLAPPEDWINDOW,
        80, 60, 500, 400, NULL, NULL, wc.hInstance, NULL);
    uintptr_t raw = (uintptr_t)window;
    CHECK(window && rune_win_query_minimized(0) < 0 && rune_win_query_minimized(raw) < 0);
    ShowWindow(window, SW_SHOW);
    CHECK(rune_win_query_minimized(raw) == 0);
    ShowWindow(window, SW_MINIMIZE);
    CHECK(rune_win_query_minimized(raw) == 1);
    ShowWindow(window, SW_RESTORE);
    CHECK(rune_win_query_minimized(raw) == 0);
    SetForegroundWindow(window);
    watch_pointer(window);
    close_picker(window, 1);
    close_picker(window, 0);
    ShowWindow(window, SW_HIDE);
    CHECK(rune_win_query_minimized(raw) < 0);
    DestroyWindow(window);
    CHECK(rune_win_query_minimized(raw) < 0);
    puts("minimized, hidden and closed windows reported correctly");
    return 0;
}
