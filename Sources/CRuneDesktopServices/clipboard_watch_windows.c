#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdlib.h>
#include "RuneClipboardWatch.h"

struct RuneClipboardWatch {
    HANDLE ready, stop;
    volatile LONG references;
    uint64_t session, initial_revision;
    RuneClipboardChanged changed;
    int listening;
};

static void release(RuneClipboardWatch *watch) {
    if (InterlockedDecrement(&watch->references)) return;
    if (watch->ready) CloseHandle(watch->ready);
    if (watch->stop) CloseHandle(watch->stop);
    free(watch);
}

static LRESULT CALLBACK procedure(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
    if (message == WM_NCCREATE) {
        const CREATESTRUCTW *params = (const CREATESTRUCTW *)l;
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, (LONG_PTR)params->lpCreateParams);
    }
    if (message == WM_CLIPBOARDUPDATE) {
        RuneClipboardWatch *watch = (void *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
        if (watch && WaitForSingleObject(watch->stop, 0) != WAIT_OBJECT_0)
            watch->changed(watch->session, GetClipboardSequenceNumber());
        return 0;
    }
    if (message == WM_NCDESTROY) SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
    return DefWindowProcW(hwnd, message, w, l);
}

static DWORD WINAPI listen_for_changes(void *context) {
    RuneClipboardWatch *watch = context;
    WNDCLASSW wc = {0};
    wc.lpfnWndProc = procedure;
    wc.hInstance = GetModuleHandleW(NULL);
    wc.lpszClassName = L"RuneClipboardWatch";
    HWND hwnd = NULL;
    if (RegisterClassW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
        hwnd = CreateWindowExW(0, wc.lpszClassName, NULL, 0, 0, 0, 0, 0, HWND_MESSAGE,
                               NULL, wc.hInstance, watch);
    }
    if (hwnd && AddClipboardFormatListener(hwnd)) {
        watch->initial_revision = GetClipboardSequenceNumber();
        watch->listening = 1;
    }
    SetEvent(watch->ready);
    if (watch->listening) {
        /* Cancellation is signalled independently of the thread message queue.
           A subscriber can drop the last handle from its own callback. */
        MSG message;
        while (MsgWaitForMultipleObjects(1, &watch->stop, FALSE, INFINITE, QS_ALLINPUT) == WAIT_OBJECT_0 + 1) {
            while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
                if (message.message == WM_QUIT) { SetEvent(watch->stop); break; }
                TranslateMessage(&message);
                DispatchMessageW(&message);
            }
        }
        RemoveClipboardFormatListener(hwnd);
    }
    if (hwnd) DestroyWindow(hwnd);
    release(watch);
    return 0;
}

RuneClipboardWatch *rune_clipboard_watch_start(uint64_t session, RuneClipboardChanged changed,
                                                uint64_t *initial_revision) {
    if (!changed || !initial_revision) return NULL;
    RuneClipboardWatch *watch = calloc(1, sizeof(*watch));
    if (!watch) return NULL;
    watch->references = 2;
    watch->session = session;
    watch->changed = changed;
    watch->ready = CreateEventW(NULL, TRUE, FALSE, NULL);
    watch->stop = CreateEventW(NULL, TRUE, FALSE, NULL);
    HANDLE thread = watch->ready && watch->stop
        ? CreateThread(NULL, 0, listen_for_changes, watch, 0, NULL) : NULL;
    if (!thread) { release(watch); release(watch); return NULL; }
    CloseHandle(thread);
    if (WaitForSingleObject(watch->ready, 2000) != WAIT_OBJECT_0 || !watch->listening) {
        rune_clipboard_watch_stop(watch);
        return NULL;
    }
    *initial_revision = watch->initial_revision;
    return watch;
}

void rune_clipboard_watch_stop(RuneClipboardWatch *watch) {
    if (!watch) return;
    SetEvent(watch->stop);
    release(watch);
}
#endif
