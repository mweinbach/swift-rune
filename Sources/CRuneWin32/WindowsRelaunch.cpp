#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <shellapi.h>
#include "RuneSingleInstance.h"
#include <string>
#include <vector>

// Read UTF-16 directly. Going through Swift String would replace unpaired
// surrogates in a path before the argv/cwd reached the wire.
extern "C" void rune_win_launch_info(uint32_t part, void *context, RuneLaunchValue receive) {
    if (!receive) return;
    auto emit = [=](const wchar_t *value, size_t length) {
        receive(context, reinterpret_cast<const uint16_t *>(value), length);
    };
    if (part == RUNE_LAUNCH_ARGUMENTS) {
        int count = 0;
        LPWSTR *args = CommandLineToArgvW(GetCommandLineW(), &count);
        if (!args) return;
        for (int i = 1; i < count; ++i) emit(args[i], wcslen(args[i]));
        LocalFree(args);
    } else if (part == RUNE_LAUNCH_DIRECTORY) {
        const DWORD needed = GetCurrentDirectoryW(0, nullptr);
        if (!needed) return;
        std::vector<wchar_t> path(needed);
        DWORD length = GetCurrentDirectoryW(needed, path.data());
        if (length && length < needed) emit(path.data(), length);
    } else if (part == RUNE_LAUNCH_EXECUTABLE) {
        std::vector<wchar_t> path(32768);
        DWORD length = GetModuleFileNameW(nullptr, path.data(), DWORD(path.size()));
        if (length && length < path.size()) emit(path.data(), length);
    }
}

extern "C" uint32_t rune_win_relaunch(const uint16_t *executable, const uint16_t *command,
                                       const uint16_t *directory, const uint16_t *environment,
                                       uint32_t *child) {
    if (!executable || !command || !environment || !child) return ERROR_INVALID_PARAMETER;
    // A detached app still gets usable stdin/out/err. Restrict inheritance to
    // NUL so an open file or pipe cannot keep the previous instance alive.
    SECURITY_ATTRIBUTES sa{sizeof(sa), nullptr, TRUE};
    HANDLE nullDevice = CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                    &sa, OPEN_EXISTING, 0, nullptr);
    if (nullDevice == INVALID_HANDLE_VALUE) return GetLastError();
    SIZE_T bytes = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
    std::vector<unsigned char> memory(bytes);
    auto attributes = reinterpret_cast<PPROC_THREAD_ATTRIBUTE_LIST>(memory.data());
    if (!InitializeProcThreadAttributeList(attributes, 1, 0, &bytes)) {
        DWORD error = GetLastError();
        CloseHandle(nullDevice);
        return error;
    }
    DWORD error = ERROR_SUCCESS;
    if (!UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                   &nullDevice, sizeof(nullDevice), nullptr, nullptr)) {
        error = GetLastError();
    } else {
        STARTUPINFOEXW startup{};
        startup.StartupInfo.cb = sizeof(startup);
        startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
        startup.StartupInfo.hStdInput = startup.StartupInfo.hStdOutput = startup.StartupInfo.hStdError = nullDevice;
        startup.lpAttributeList = attributes;
        PROCESS_INFORMATION process{};
        auto attempt = [&](DWORD extra) {
            std::wstring line(reinterpret_cast<const wchar_t *>(command));
            const DWORD flags = DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP | CREATE_UNICODE_ENVIRONMENT |
                                EXTENDED_STARTUPINFO_PRESENT | extra;
            return CreateProcessW(reinterpret_cast<const wchar_t *>(executable), line.data(), nullptr, nullptr, TRUE,
                                  flags, const_cast<uint16_t *>(environment),
                                  reinterpret_cast<const wchar_t *>(directory), &startup.StartupInfo, &process);
        };
        // Some containing Windows jobs forbid child breakaway.
        if (attempt(CREATE_BREAKAWAY_FROM_JOB) || attempt(0)) {
            *child = process.dwProcessId;
            CloseHandle(process.hThread);
            CloseHandle(process.hProcess);
        } else {
            error = GetLastError();
        }
    }
    DeleteProcThreadAttributeList(attributes);
    CloseHandle(nullDevice);
    return error;
}
#endif
