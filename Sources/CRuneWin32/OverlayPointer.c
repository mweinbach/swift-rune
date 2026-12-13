#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdlib.h>
#include "RuneWinOverlay.h"

struct RuneMouseWatch {
    void *owner;
    RuneMouseSample callback;
    RuneWinDesktopPointerSample sample;
    DWORD pump_id;
    struct RuneMouseWatch *next;
};
static SRWLOCK lifecycle_lock = SRWLOCK_INIT;
static SRWLOCK observers_lock = SRWLOCK_INIT;
static RuneMouseWatch *observers;
static HANDLE pump;
static DWORD pump_id;
struct HookStart { HANDLE ready; BOOL hooked; };

static LRESULT CALLBACK observe_mouse(int code, WPARAM message, LPARAM data) {
    if (code == HC_ACTION && data && (
        message == WM_MOUSEMOVE || message == WM_LBUTTONDOWN || message == WM_LBUTTONUP ||
        message == WM_MBUTTONDOWN || message == WM_MBUTTONUP || message == WM_RBUTTONDOWN ||
        message == WM_RBUTTONUP || message == WM_XBUTTONDOWN || message == WM_XBUTTONUP)) {
        POINT point = ((const MSLLHOOKSTRUCT *)data)->pt;
        AcquireSRWLockShared(&observers_lock);
        // A previous pump can still be draining WM_QUIT after its last watch
        // detached. It must not send its final move to a newer subscription.
        const DWORD source = GetCurrentThreadId();
        for (RuneMouseWatch *watch = observers; watch; watch = watch->next) {
            if (watch->pump_id != source) continue;
            if (watch->sample) {
                watch->sample(watch->owner, point.x, point.y, (uint32_t)message,
                              ((const MSLLHOOKSTRUCT *)data)->mouseData);
            } else if (message == WM_MOUSEMOVE) {
                watch->callback(watch->owner, point.x, point.y);
            }
        }
        ReleaseSRWLockShared(&observers_lock);
    }
    return CallNextHookEx(NULL, code, message, data);
}

static DWORD WINAPI watch_thread(void *arg) {
    struct HookStart *start = (struct HookStart *)arg;
    MSG message;
    PeekMessageW(&message, NULL, 0, 0, PM_NOREMOVE);
    HHOOK hook = SetWindowsHookExW(WH_MOUSE_LL, observe_mouse, GetModuleHandleW(NULL), 0);
    start->hooked = hook != NULL;
    SetEvent(start->ready);
    if (!hook) return 0;
    while (GetMessageW(&message, NULL, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    UnhookWindowsHookEx(hook);
    return 0;
}

static RuneMouseWatch *attach_watch(void *owner, RuneMouseSample callback, RuneWinDesktopPointerSample sample) {
    if (!callback && !sample) return NULL;
    RuneMouseWatch *watch = calloc(1, sizeof(*watch));
    if (!watch) return NULL;
    watch->owner = owner;
    watch->callback = callback;
    watch->sample = sample;
    AcquireSRWLockExclusive(&lifecycle_lock);
    if (!pump) {
        struct HookStart start = {.ready = CreateEventW(NULL, FALSE, FALSE, NULL)};
        if (start.ready) {
            pump = CreateThread(NULL, 0, watch_thread, &start, 0, &pump_id);
            if (pump) {
                WaitForSingleObject(start.ready, INFINITE);
                if (!start.hooked) { WaitForSingleObject(pump, INFINITE); CloseHandle(pump); pump = NULL; }
            }
            CloseHandle(start.ready);
        }
    }
    if (pump) {
        AcquireSRWLockExclusive(&observers_lock);
        watch->pump_id = pump_id;
        watch->next = observers;
        observers = watch;
        ReleaseSRWLockExclusive(&observers_lock);
    } else { free(watch); watch = NULL; }
    ReleaseSRWLockExclusive(&lifecycle_lock);
    return watch;
}

RuneMouseWatch *rune_win_mouse_watch(void *owner, RuneMouseSample callback) {
    return attach_watch(owner, callback, NULL);
}

RuneMouseWatch *rune_win_observe_desktop_pointer(void *owner, RuneWinDesktopPointerSample sample) {
    return attach_watch(owner, NULL, sample);
}

int rune_win_mouse_watch_active(const RuneMouseWatch *watch) {
    if (!watch) return 0;
    AcquireSRWLockShared(&lifecycle_lock);
    BOOL active = pump && pump_id == watch->pump_id && WaitForSingleObject(pump, 0) == WAIT_TIMEOUT;
    ReleaseSRWLockShared(&lifecycle_lock);
    return active;
}

void rune_win_mouse_unwatch(RuneMouseWatch *watch) {
    if (!watch) return;
    HANDLE thread = NULL;
    DWORD id = 0;
    AcquireSRWLockExclusive(&lifecycle_lock);
    AcquireSRWLockExclusive(&observers_lock);
    RuneMouseWatch **link = &observers;
    while (*link && *link != watch) link = &(*link)->next;
    if (*link) *link = watch->next;
    BOOL empty = observers == NULL;
    // Drop observers lock before taking hook thread handle (#2965).
    ReleaseSRWLockExclusive(&observers_lock);
    if (empty && pump) {
        thread = pump;
        id = pump_id;
        pump = NULL;
        pump_id = 0;
    }
    ReleaseSRWLockExclusive(&lifecycle_lock);
    if (thread) {
        PostThreadMessageW(id, WM_QUIT, 0, 0);
        WaitForSingleObject(thread, INFINITE);
        CloseHandle(thread);
    }
    free(watch);
}
#endif
