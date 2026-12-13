// Link this standalone Windows probe with Sources/CRuneWin32/ProcessThreads.c.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <wchar.h>
#include "CRuneWin32.h"

typedef HRESULT (WINAPI *SetName)(HANDLE, PCWSTR);

static const WCHAR target[] = L"Rune \u03bb target";
static const WCHAR other[] = L"Rune other";

static DWORD WINAPI parked(void *release) {
    return WaitForSingleObject(release, 10000);
}

static int32_t select_target(void *context, const uint16_t *name) {
    if (wcscmp((const WCHAR *)name, target)) return 0;
    ++*(int *)context;
    return 1;
}

static void observe(void *context, const uint16_t *name, int32_t priority) {
    if (priority == THREAD_PRIORITY_LOWEST && !wcscmp((const WCHAR *)name, target))
        ++*(int *)context;
}

int main(void) {
    HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
    SetName set_name = (SetName)GetProcAddress(kernel, "SetThreadDescription");
    if (!set_name || !GetProcAddress(kernel, "GetThreadDescription") ||
        !GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtGetNextThread")) {
        puts("Thread names or enumeration unavailable");
        return 77;
    }

    int result = 1, found = 0, matches = 0;
    HANDLE release = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!release) return 1;
    HANDLE a = CreateThread(NULL, 0, parked, release, 0, NULL);
    HANDLE b = CreateThread(NULL, 0, parked, release, 0, NULL);
    if (!a || !b || FAILED(set_name(a, target)) || FAILED(set_name(b, other)) ||
        !SetThreadPriority(a, THREAD_PRIORITY_LOWEST) ||
        !SetThreadPriority(b, THREAD_PRIORITY_LOWEST)) goto done;

    rune_win_visit_threads(&found, observe);
    if (found != 1 || rune_win_raise_threads(NULL, NULL, THREAD_PRIORITY_NORMAL) != 0)
        goto done;
    if (rune_win_raise_threads(&matches, select_target, THREAD_PRIORITY_NORMAL) != 1 ||
        GetThreadPriority(a) != THREAD_PRIORITY_NORMAL ||
        GetThreadPriority(b) != THREAD_PRIORITY_LOWEST) goto done;
    if (rune_win_raise_threads(&matches, select_target, THREAD_PRIORITY_NORMAL) != 0 ||
        rune_win_raise_threads(&matches, select_target, THREAD_PRIORITY_BELOW_NORMAL) != 0 ||
        matches != 1 || GetThreadPriority(a) != THREAD_PRIORITY_NORMAL) goto done;
    puts("Named priority floor and repeated calls passed");
    result = 0;

done:
    if (result) fprintf(stderr, "Observed %d targets, matched %d times\n", found, matches);
    SetEvent(release);
    if (a) { WaitForSingleObject(a, INFINITE); CloseHandle(a); }
    if (b) { WaitForSingleObject(b, INFINITE); CloseHandle(b); }
    CloseHandle(release);
    return result;
}
