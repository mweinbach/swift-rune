#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wchar.h>
#include "CRuneWin32.h"

// Thread enumeration stays strictly inside the running application. Taking
// a machine-wide toolhelp snapshot on the launch path can take tens of ms.
typedef LONG (NTAPI *NextThread)(HANDLE, HANDLE, ACCESS_MASK, ULONG, ULONG, HANDLE *);
typedef HRESULT (WINAPI *ThreadName)(HANDLE, PWSTR *);
typedef void (*Visit)(void *, HANDLE, const WCHAR *, int);

static FARPROC loaded_symbol(const WCHAR *module, const char *symbol) {
    HMODULE image = GetModuleHandleW(module);
    return image ? GetProcAddress(image, symbol) : NULL;
}

int32_t rune_win_running_under_wine(void) {
    return loaded_symbol(L"ntdll.dll", "wine_get_version") != NULL;
}

static void visit_threads(Visit visit, void *context, int change) {
    NextThread next = (NextThread)loaded_symbol(L"ntdll.dll", "NtGetNextThread");
    ThreadName name = (ThreadName)loaded_symbol(L"kernel32.dll", "GetThreadDescription");
    if (!next) return;
    HANDLE prev = NULL;
    ACCESS_MASK access = THREAD_QUERY_LIMITED_INFORMATION | (change ? THREAD_SET_INFORMATION : 0);
    for (;;) {
        HANDLE thread = NULL;
        LONG status = next(GetCurrentProcess(), prev, access, 0, 0, &thread);
        if (prev) CloseHandle(prev);
        if (status < 0 || !thread) return;
        prev = thread;
        int priority = GetThreadPriority(thread);
        if (priority == THREAD_PRIORITY_ERROR_RETURN) continue;
        PWSTR value = NULL;
        BOOL known = name && SUCCEEDED(name(thread, &value)) && value;
        visit(context, thread, known ? value : NULL, priority);
        if (value) LocalFree(value);
    }
}

typedef struct {
    void *context;
    RuneWinThreadVisitor visitor;
} Diagnostic;

static void report(void *data, HANDLE thread, const WCHAR *name, int priority) {
    (void)thread;
    Diagnostic *call = data;
    call->visitor(call->context, (const uint16_t *)(name && *name ? name : L"?"), priority);
}

void rune_win_visit_threads(void *context, RuneWinThreadVisitor visitor) {
    if (!visitor) return;
    Diagnostic diagnostic = {context, visitor};
    visit_threads(report, &diagnostic, 0);
}

typedef struct {
    int minimum;
    RuneWinThreadMatch named;
    void *context;
    uint32_t raised;
} Floor;

static void raise_priority(void *data, HANDLE thread, const WCHAR *name, int priority) {
    Floor *floor = data;
    if (priority >= floor->minimum) return;
    if (floor->named && (!name || !floor->named(floor->context, (const uint16_t *)name))) return;
    if (SetThreadPriority(thread, floor->minimum)) ++floor->raised;
}

uint32_t rune_win_raise_threads(void *context, RuneWinThreadMatch named, int32_t minimum) {
    if (!named) return 0;
    Floor floor = {minimum, named, context, 0};
    visit_threads(raise_priority, &floor, 1);
    return floor.raised;
}

uint32_t rune_win_prepare_thread_exit(void) {
    // Idle-priority compiler threads can otherwise delay process termination.
    Floor floor = {THREAD_PRIORITY_NORMAL, NULL, NULL, 0};
    visit_threads(raise_priority, &floor, 1);
    return floor.raised;
}

static int32_t is_d3d_worker(void *context, const uint16_t *name) {
    (void)context;
    static const WCHAR prefix[] = L"D3D Background Thread";
    return wcsncmp((const WCHAR *)name, prefix, ARRAYSIZE(prefix) - 1) == 0;
}

static DWORD WINAPI unidle_d3d(void *context) {
    (void)context;
    rune_win_raise_threads(NULL, is_d3d_worker, THREAD_PRIORITY_BELOW_NORMAL);
    // A device can create its compiler pool lazily after the first frame.
    Sleep(2000);
    rune_win_raise_threads(NULL, is_d3d_worker, THREAD_PRIORITY_BELOW_NORMAL);
    return 0;
}

static BOOL CALLBACK start_worker(PINIT_ONCE once, PVOID parameter, PVOID *result) {
    (void)once; (void)parameter; (void)result;
    HANDLE worker = CreateThread(NULL, 0, unidle_d3d, NULL, 0, NULL);
    if (!worker) return FALSE;
    CloseHandle(worker);
    return TRUE;
}

void rune_win_unidle_d3d_threads_soon(void) {
    static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
    InitOnceExecuteOnce(&once, start_worker, NULL, NULL);
}
#endif
