// Standalone Windows integration test. Link with user32 and gdi32.
// FloorProbe.exe <path-to-rune-hello-floor-bare.exe> [win32|d3d11|d3d12]
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <string.h>

static HWND findWindow(DWORD pid) {
    HWND window = NULL;
    while ((window = FindWindowExW(NULL, window, L"hello-floor-bare", L"Hello floor (bare)"))) {
        DWORD owner = 0;
        GetWindowThreadProcessId(window, &owner);
        if (owner == pid && IsWindowVisible(window)) return window;
    }
    return NULL;
}

static int exercise(const char *binary, const char *args, int missingAdapter) {
    STARTUPINFOA start = {0};
    PROCESS_INFORMATION child = {0};
    char command[128];
    start.cb = sizeof(start);
    snprintf(command, sizeof(command), "rune-hello-floor-bare.exe %s", args);
    SetEnvironmentVariableA("HELLO_FLOOR_ADAPTER", missingAdapter ? "no-such-adapter-test-0042" : NULL);
    if (!CreateProcessA(binary, command, NULL, NULL, FALSE, 0, NULL, NULL, &start, &child)) {
        fprintf(stderr, "launch failed, error %lu\n", GetLastError());
        return 1;
    }
    CloseHandle(child.hThread);
    int ok = 0;
    DWORD status = STILL_ACTIVE;
    HWND window = NULL;
    for (int i = 0; i < 1500 && WaitForSingleObject(child.hProcess, 10) == WAIT_TIMEOUT; ++i) {
        window = findWindow(child.dwProcessId);
        if (window) break;
    }
    if (window && !missingAdapter) {
        RECT client, frame;
        UINT dpi = GetDpiForSystem();
        ok = GetClientRect(window, &client) && client.right == (int)(480 * dpi / 96)
            && client.bottom == (int)(320 * dpi / 96) && GetWindowRect(window, &frame);
        if (ok) {
            ok = SetWindowPos(window, NULL, 0, 0, frame.right - frame.left + 60,
                              frame.bottom - frame.top + 40, SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE)
                && GetClientRect(window, &client) && client.right == (int)(480 * dpi / 96) + 60
                && client.bottom == (int)(320 * dpi / 96) + 40;
        }
        if (ok && !strcmp(args, "win32")) {
            RedrawWindow(window, NULL, NULL, RDW_INVALIDATE | RDW_UPDATENOW);
            HDC dc = GetDC(window);
            ok = GetPixel(dc, 50, 50) == RGB(30, 30, 30);
            ReleaseDC(window, dc);
        }
    }
    if (window) PostMessageW(window, WM_CLOSE, 0, 0);
    if (WaitForSingleObject(child.hProcess, 5000) != WAIT_OBJECT_0) {
        ok = 0;
        TerminateProcess(child.hProcess, 2);
    } else if (GetExitCodeProcess(child.hProcess, &status)) {
        ok = missingAdapter ? (!window && status == 1) : (ok && status == 0);
    } else {
        ok = 0;
    }
    CloseHandle(child.hProcess);
    printf("%s%s %s (exit %lu)\n", args, missingAdapter ? " missing adapter" : "", ok ? "OK" : "FAILED", status);
    return !ok;
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const char *cases[] = {
        "win32", "d3d11 device", "d3d11 queue", "d3d11 swapchain", "d3d11 frame",
        "d3d12 device", "d3d12 queue", "d3d12 swapchain", "d3d12 frame",
    };
    int failures = 0;
    for (size_t i = 0; i < ARRAYSIZE(cases); ++i) {
        if (argc < 3 || !strncmp(cases[i], argv[2], strlen(argv[2])))
            failures += exercise(argv[1], cases[i], 0);
    }
    if (argc < 3 || !strcmp(argv[2], "d3d11")) failures += exercise(argv[1], "d3d11", 1);
    printf("Window checks finished with %d failure(s)\n", failures);
    return failures ? 1 : 0;
}
