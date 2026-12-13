#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include "WindowLifecycle.h"
#include "RuneWinPower.h"
#include <stdlib.h>

int32_t rune_win_idle_ticks(uint32_t *now_ms, uint32_t *last_input_ms) {
    LASTINPUTINFO input = { .cbSize = sizeof(LASTINPUTINFO) };
    if (!now_ms || !last_input_ms || !GetLastInputInfo(&input)) return 0;
    *now_ms = GetTickCount();
    *last_input_ms = input.dwTime;
    return 1;
}

static const wchar_t power_class[] = L"RuneSwiftPowerWatch";
enum { stop_power_message = WM_APP + 0x76d };
typedef BOOL (WINAPI *IsAutomatic)(void);

struct RuneWinPower {
    HWND window;
    RuneWinLifecycle session;
    LONG references;
    volatile LONG stopped;
    void *context;
    RuneWinPowerSignal signal;
    RuneWinPowerDrop drop;
    IsAutomatic automatic;
};

static void release_observer(RuneWinPower *watch) {
    if (InterlockedDecrement(&watch->references) == 0) {
        watch->drop(watch->context);
        free(watch);
    }
}

static LRESULT CALLBACK power_window(HWND hwnd, UINT message, WPARAM code, LPARAM detail) {
    RuneWinPower *watch = (RuneWinPower *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (watch) {
        if (message == WM_NCDESTROY) {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
            rune_lifecycle_destroy(hwnd, &watch->session);
            release_observer(watch);
        } else if (message == stop_power_message && (RuneWinPower *)detail == watch &&
                   InterlockedCompareExchange(&watch->stopped, 0, 0)) {
            DestroyWindow(hwnd);
            return 0;
        } else if (message == WM_CLOSE) {
            /* A broadcast close targets the app's real windows. */
            return 0;
        } else if (!InterlockedCompareExchange(&watch->stopped, 0, 0)) {
            if (message == WM_POWERBROADCAST &&
                (code == PBT_APMSUSPEND || code == PBT_APMRESUMEAUTOMATIC || code == PBT_APMRESUMESUSPEND)) {
                BOOL automatic = code == PBT_APMRESUMEAUTOMATIC && (!watch->automatic || watch->automatic());
                watch->signal(watch->context, 0, code, automatic);
                return TRUE;
            }
            if (message == WM_WTSSESSION_CHANGE) {
                watch->signal(watch->context, 1, code, 0);
                return 0;
            }
        }
    }
    return DefWindowProcW(hwnd, message, code, detail);
}

RuneWinPower *rune_win_power_start(void *context, RuneWinPowerSignal signal, RuneWinPowerDrop drop) {
    if (!signal || !drop) return NULL;
    HINSTANCE module = GetModuleHandleW(NULL);
    WNDCLASSW wc = {.lpfnWndProc = power_window, .hInstance = module, .lpszClassName = power_class};
    if (!RegisterClassW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return NULL;
    RuneWinPower *watch = calloc(1, sizeof(*watch));
    if (!watch) return NULL;
    /* A message-only HWND does not receive broadcast sleep notifications. */
    HWND hwnd = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, power_class, L"", WS_POPUP,
        0, 0, 0, 0, NULL, NULL, module, NULL);
    if (!hwnd) { free(watch); return NULL; }
    watch->window = hwnd;
    watch->references = 2; /* One per owner, including the hidden HWND. */
    watch->context = context;
    watch->signal = signal;
    watch->drop = drop;
    HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
    if (kernel) watch->automatic = (IsAutomatic)GetProcAddress(kernel, "IsSystemResumeAutomatic");
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, (LONG_PTR)watch);
    rune_lifecycle_install_session_lock(hwnd, &watch->session);
    return watch;
}

void rune_win_power_stop(RuneWinPower *watch) {
    if (!watch) return;
    InterlockedExchange(&watch->stopped, TRUE);
    HWND hwnd = watch->window;
    if ((RuneWinPower *)GetWindowLongPtrW(hwnd, GWLP_USERDATA) == watch) {
        if (GetWindowThreadProcessId(hwnd, NULL) == GetCurrentThreadId()) DestroyWindow(hwnd);
        else PostMessageW(hwnd, stop_power_message, 0, (LPARAM)watch);
    }
    release_observer(watch);
}
#endif
