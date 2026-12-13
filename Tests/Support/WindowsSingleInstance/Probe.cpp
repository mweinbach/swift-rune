// Exercise real Win32 overlapped I/O, teardown and child creation. Swift's
// InstancePipeSessionTests verifies policy and framing for these operations.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
#include "RuneSingleInstance.h"

#define CHECK(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "%d %s failed with Win32 error %lu\n", __LINE__, #expr, GetLastError()); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

static const uint16_t *wide(const std::wstring &value) {
    return reinterpret_cast<const uint16_t *>(value.c_str());
}

static std::vector<std::wstring> launchInfo(uint32_t part) {
    std::vector<std::wstring> values;
    rune_win_launch_info(part, &values, [](void *p, const uint16_t *v, size_t n) {
        auto &out = *static_cast<std::vector<std::wstring> *>(p);
        out.emplace_back(reinterpret_cast<const wchar_t *>(v), n);
    });
    return values;
}

static const std::wstring rawArgument = std::wstring(L"my name ") + wchar_t(0xD800);

static void relaunch() {
    const auto exe = launchInfo(RUNE_LAUNCH_EXECUTABLE);
    const auto cwd = launchInfo(RUNE_LAUNCH_DIRECTORY);
    CHECK(exe.size() == 1 && cwd.size() == 1);
    const auto eventName = L"Local\\rune-relaunch-test-" + std::to_wstring(GetCurrentProcessId());
    HANDLE done = CreateEventW(nullptr, TRUE, FALSE, eventName.c_str());
    CHECK(done);
    std::wstring line = L"\"" + exe[0] + L"\" " + eventName + L" \"\" \"" + rawArgument + L"\"";
    LPWCH env = GetEnvironmentStringsW();
    CHECK(env);
    uint32_t pid = 0;
    const auto error = rune_win_relaunch(wide(exe[0]), wide(line), wide(cwd[0]),
                                         reinterpret_cast<const uint16_t *>(env), &pid);
    FreeEnvironmentStringsW(env);
    CHECK(error == 0 && pid != 0 && pid != GetCurrentProcessId());
    CHECK(WaitForSingleObject(done, 5000) == WAIT_OBJECT_0);
    CloseHandle(done);
}

static std::wstring pipeName(const std::wstring &id) {
    DWORD session, size = 0;
    CHECK(ProcessIdToSessionId(GetCurrentProcessId(), &session));
    HANDLE token = nullptr;
    CHECK(OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token));
    GetTokenInformation(token, TokenUser, nullptr, 0, &size);
    std::vector<uint8_t> details(size);
    CHECK(GetTokenInformation(token, TokenUser, details.data(), size, &size));
    CloseHandle(token);
    PSID sid = reinterpret_cast<TOKEN_USER *>(details.data())->User.Sid;
    auto *bytes = static_cast<uint8_t *>(sid);
    std::wstring name = L"\\\\.\\pipe\\rune-instance-" + std::to_wstring(session) + L"-";
    for (DWORD i = 0; i < GetLengthSid(sid); ++i) {
        name += L"0123456789abcdef"[bytes[i] >> 4];
        name += L"0123456789abcdef"[bytes[i] & 15];
    }
    return name + L"-" + id;
}

static HANDLE connected, timedOut, acted;
static uint8_t request[] = {'r', 'u', 'n', 'e', 0, 42};
static unsigned marks = 0;

static void serve(RuneInstancePipe *pipe) {
    while (rune_win_instance_connect(pipe)) {
        SetEvent(connected);
        uint8_t message[32] = {};
        uint32_t n = 0;
        auto error = rune_win_instance_io(pipe, message, sizeof(message), 0, 200, 1, &n);
        if (rune_win_instance_stopped(pipe)) break;
        if (error == WAIT_TIMEOUT) {
            SetEvent(timedOut);
        } else {
            CHECK(error == 0 && n == sizeof(request) && memcmp(message, request, n) == 0);
            uint8_t answer = 'A';
            CHECK(rune_win_instance_io(pipe, &answer, 1, 1, 500, 1, &n) == 0 && n == 1);
            CHECK(rune_win_instance_io(pipe, &answer, 1, 0, 500, 1, &n) == ERROR_BROKEN_PIPE);
            SetEvent(acted);
        }
        rune_win_instance_disconnect(pipe);
    }
}

int main() {
    auto args = launchInfo(RUNE_LAUNCH_ARGUMENTS);
    if (!args.empty()) {
        CHECK(args.size() == 3 && args[1].empty() && args[2] == rawArgument);
        HANDLE done = OpenEventW(EVENT_MODIFY_STATE, FALSE, args[0].c_str());
        CHECK(done && SetEvent(done));
        CloseHandle(done);
        return 0;
    }
    relaunch();
    connected = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    timedOut = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    acted = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    CHECK(connected && timedOut && acted);
    const auto id = L"rune-pipe-probe-" + std::to_wstring(GetCurrentProcessId());
    const auto name = pipeName(id);
    auto claim = [&] {
        return rune_win_instance_claim(wide(id), id.size(), request, sizeof(request), 0, 0,
            serve, [](const char *phase) {
                if (!strcmp(phase, "instance.sent")) marks |= 1;
                if (!strcmp(phase, "instance.answered")) marks |= 2;
            });
    };
    auto silentClient = [&] {
        CHECK(WaitNamedPipeW(name.c_str(), 1000));
        HANDLE client = CreateFileW(name.c_str(), GENERIC_WRITE | GENERIC_READ, 0, nullptr, OPEN_EXISTING, 0, nullptr);
        CHECK(client != INVALID_HANDLE_VALUE);
        CHECK(WaitForSingleObject(connected, 1000) == WAIT_OBJECT_0);
        return client;
    };
    CHECK(claim() == 1);
    HANDLE silent = silentClient();
    CHECK(WaitForSingleObject(timedOut, 1000) == WAIT_OBJECT_0);
    CloseHandle(silent);
    CHECK(claim() == 0);
    CHECK(WaitForSingleObject(acted, 1000) == WAIT_OBJECT_0);
    CHECK(marks == 3);
    ResetEvent(connected);
    silent = silentClient();
    ULONGLONG start = GetTickCount64();
    rune_win_instance_release();
    rune_win_instance_wait(GetCurrentProcessId(), 1);
    CHECK(GetTickCount64() - start < 500);
    CloseHandle(silent);
    CHECK(claim() == 1);
    rune_win_instance_release();
    CloseHandle(connected);
    CloseHandle(timedOut);
    CloseHandle(acted);
    puts("Windows single-instance and relaunch probes passed");
}
