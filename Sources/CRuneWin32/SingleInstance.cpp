#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include "RuneSingleInstance.h"
#include <algorithm>
#include <chrono>
#include <optional>
#include <memory>
#include <string>
#include <vector>

namespace {
constexpr DWORD answerLive = 1000;
constexpr DWORD liveWait = 5000;
constexpr DWORD answerWithin = 50;
constexpr DWORD reachFor = 5000;
constexpr DWORD handedWait = 10000;

struct Handle {
    HANDLE value;
    explicit Handle(HANDLE value = nullptr) : value(value) {}
    ~Handle() { if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value); }
    Handle(const Handle &) = delete;
    Handle &operator=(const Handle &) = delete;
};

// Match the Rust pipe name, including the raw SID bytes in lowercase hex.
bool userSID(HANDLE process, std::vector<unsigned char> &sid) {
    Handle token;
    if (!OpenProcessToken(process, TOKEN_QUERY, &token.value)) return false;
    DWORD size = 0;
    GetTokenInformation(token.value, TokenUser, nullptr, 0, &size);
    if (!size) return false;
    std::vector<unsigned char> data(size);
    if (!GetTokenInformation(token.value, TokenUser, data.data(), size, &size)) return false;
    PSID user = reinterpret_cast<TOKEN_USER *>(data.data())->User.Sid;
    if (!IsValidSid(user)) return false;
    auto first = static_cast<unsigned char *>(user);
    sid.assign(first, first + GetLengthSid(user));
    return true;
}

std::wstring pipeName(const uint16_t *id, size_t idLength, DWORD session, const std::vector<unsigned char> &sid, int generation) {
    std::wstring name = L"\\\\.\\pipe\\rune-instance-" + std::to_wstring(session) + L"-";
    const wchar_t hex[] = L"0123456789abcdef";
    for (unsigned char byte : sid) { name += hex[byte >> 4]; name += hex[byte & 15]; }
    name += L'-';
    for (size_t i = 0; i < idLength; ++i) {
        wchar_t c = wchar_t(id[i]);
        name += (c == L'\\' || c < 32 || (c >= 127 && c <= 159)) ? L'-' : c;
    }
    if (generation) name += L"-" + std::to_wstring(generation);
    // Rust takes 256 Unicode scalars from the full name before converting it to UTF-16.
    if (name.size() > 256) {
        size_t end = 0;
        for (size_t count = 0; count < 256 && end < name.size(); ++count, ++end) {
            if (end + 1 < name.size() && IS_SURROGATE_PAIR(name[end], name[end + 1])) ++end;
        }
        name.resize(end);
    }
    return name;
}

HANDLE createPipe(const std::wstring &name) {
    // The listener serves one connection at a time. Enforce that limit
    // independently of FILE_FLAG_FIRST_PIPE_INSTANCE (some compatibility
    // layers ignore the flag on a second create).
    return CreateNamedPipeW(name.c_str(), PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE | FILE_FLAG_OVERLAPPED,
                            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                            1, 16, 65536, 0, nullptr);
}

using Clock = std::chrono::steady_clock;

DWORD timeLeft(Clock::time_point deadline) {
    const auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - Clock::now()).count();
    return remaining > 0 ? static_cast<DWORD>(remaining) : 0;
}

// A stack OVERLAPPED must remain alive until even a cancelled kernel operation has finished.
template<class Start>
bool operation(HANDLE pipe, HANDLE event, HANDLE stop, DWORD wait, DWORD &n, Start start) {
    n = 0;
    ResetEvent(event);
    OVERLAPPED op{};
    op.hEvent = event;
    if (!start(&op, &n)) {
        if (GetLastError() != ERROR_IO_PENDING) return false;
        HANDLE events[] = {event, stop};
        const DWORD status = WaitForMultipleObjects(stop ? 2 : 1, events, FALSE, wait);
        if (status != WAIT_OBJECT_0) {
            CancelIoEx(pipe, &op);
            GetOverlappedResult(pipe, &op, &n, TRUE);
            SetLastError(status == WAIT_TIMEOUT ? WAIT_TIMEOUT : ERROR_OPERATION_ABORTED);
            return false;
        }
        return GetOverlappedResult(pipe, &op, &n, FALSE) != FALSE;
    }
    return true;
}

std::wstring releasedName(DWORD pid) {
    return L"Local\\rune-instance-released-" + std::to_wstring(pid);
}

bool released(DWORD pid) {
    Handle marker(OpenEventW(SYNCHRONIZE, FALSE, releasedName(pid).c_str()));
    return marker.value && WaitForSingleObject(marker.value, 0) == WAIT_OBJECT_0;
}

// A quitting process can outlive its pipe. Hold this marker until process
// exit so its replacement can distinguish release from slow shutdown.
HANDLE releaseMarker() {
    static Handle marker(CreateEventW(nullptr, TRUE, FALSE, releasedName(GetCurrentProcessId()).c_str()));
    return marker.value;
}
} // namespace

struct RuneInstancePipe {
    Handle pipe;
    Handle event{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    Handle stop{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    Handle thread;
    DWORD threadId = 0;
    RuneInstanceServe serve;
    RuneInstancePipe(HANDLE pipe, RuneInstanceServe serve) : pipe(pipe), serve(serve) {}
};

extern "C" int32_t rune_win_instance_stopped(RuneInstancePipe *server) {
    return WaitForSingleObject(server->stop.value, 0) != WAIT_TIMEOUT;
}

extern "C" int32_t rune_win_instance_connect(RuneInstancePipe *server) {
    if (rune_win_instance_stopped(server)) return 0;
    DWORD n = 0;
    if (operation(server->pipe.value, server->event.value, server->stop.value, INFINITE, n,
        [&](OVERLAPPED *o, DWORD *) { return ConnectNamedPipe(server->pipe.value, o); })) return 1;
    // A v1 client can write and close before the listener runs. It still
    // has readable data and needs a DisconnectNamedPipe before reuse.
    DWORD error = GetLastError();
    return error == ERROR_PIPE_CONNECTED || error == ERROR_NO_DATA;
}

extern "C" void rune_win_instance_disconnect(RuneInstancePipe *server) {
    DisconnectNamedPipe(server->pipe.value);
}

extern "C" uint32_t rune_win_instance_io(RuneInstancePipe *server, uint8_t *buffer, uint32_t length,
                                         int32_t writing, uint32_t wait, int32_t cancellable, uint32_t *processed) {
    *processed = 0;
    if (!wait) return WAIT_TIMEOUT;
    if (cancellable && rune_win_instance_stopped(server)) return ERROR_OPERATION_ABORTED;
    DWORD transferred = 0;
    bool ok = operation(server->pipe.value, server->event.value, cancellable ? server->stop.value : nullptr,
                        wait, transferred, [&](OVERLAPPED *o, DWORD *count) {
        return writing ? WriteFile(server->pipe.value, buffer, length, count, o)
                       : ReadFile(server->pipe.value, buffer, length, count, o);
    });
    if (!ok) return GetLastError();
    *processed = transferred;
    return ERROR_SUCCESS;
}

namespace {
SRWLOCK ownerLock = SRWLOCK_INIT;
std::shared_ptr<RuneInstancePipe> owner;

DWORD WINAPI serve(void *arg) {
    std::unique_ptr<std::shared_ptr<RuneInstancePipe>> held(static_cast<std::shared_ptr<RuneInstancePipe> *>(arg));
    RuneInstancePipe &server = **held;
    server.serve(&server);
    CloseHandle(server.pipe.value);
    server.pipe.value = nullptr;
    if (auto marker = releaseMarker()) SetEvent(marker);
    return 0;
}

void listen(HANDLE pipe, RuneInstanceServe callback) {
    auto next = std::make_shared<RuneInstancePipe>(pipe, callback);
    if (!next->event.value || !next->stop.value) return;
    AcquireSRWLockExclusive(&ownerLock);
    if (!owner) {
        if (auto marker = releaseMarker()) ResetEvent(marker);
        auto argument = std::make_unique<std::shared_ptr<RuneInstancePipe>>(next);
        next->thread.value = CreateThread(nullptr, 0, serve, argument.get(), 0, &next->threadId);
        if (next->thread.value) {
            argument.release();
            owner = next;
        }
    }
    ReleaseSRWLockExclusive(&ownerLock);
}

enum class Sent { delivered, quitting, gone, nobody, busy };

Sent send(const std::wstring &name, const std::vector<unsigned char> &sid, DWORD session,
          const uint8_t *message, DWORD length, ULONG &pid, DWORD within, RuneInstanceMark mark) {
    if (!length) return Sent::nobody;
    const auto deadline = Clock::now() + std::chrono::milliseconds(within);
    Handle pipe;
    for (;;) {
        pipe.value = CreateFileW(name.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING,
                                 FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION, nullptr);
        if (pipe.value != INVALID_HANDLE_VALUE) break;
        DWORD err = GetLastError();
        if (err == ERROR_FILE_NOT_FOUND) return Sent::gone;
        DWORD remaining = timeLeft(deadline);
        if (err != ERROR_PIPE_BUSY) return Sent::nobody;
        if (!remaining) return Sent::busy;
        WaitNamedPipeW(name.c_str(), remaining);
    }
    DWORD remoteSession;
    if (!GetNamedPipeServerProcessId(pipe.value, &pid) ||
        !ProcessIdToSessionId(pid, &remoteSession) || remoteSession != session) return Sent::nobody;
    Handle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, pid));
    std::vector<unsigned char> remoteSID;
    if (!process.value || !userSID(process.value, remoteSID) || remoteSID != sid) return Sent::nobody;
    AllowSetForegroundWindow(pid);
    if (WaitForSingleObject(process.value, 0) != WAIT_TIMEOUT) return Sent::nobody;
    DWORD exitCode = 0;
    if (!GetExitCodeProcess(process.value, &exitCode) || exitCode != STILL_ACTIVE) return Sent::quitting;
    Handle event(CreateEventW(nullptr, TRUE, FALSE, nullptr));
    if (!event.value) return Sent::nobody;
    DWORD n;
    BYTE reply = 0;
    bool sent = operation(pipe.value, event.value, nullptr, timeLeft(deadline), n,
        [&](OVERLAPPED *o, DWORD *num) { return WriteFile(pipe.value, message, length, num, o); }) && n == length;
    if (sent && mark) mark("instance.sent");
    bool answered = sent && operation(pipe.value, event.value, nullptr, timeLeft(deadline), n,
        [&](OVERLAPPED *o, DWORD *num) { return ReadFile(pipe.value, &reply, 1, num, o); }) && n == 1;
    if (mark) mark("instance.answered");
    if (answered && reply == 'A') return Sent::delivered;
    if (answered && reply == 'Q') return Sent::quitting;
    return Sent::busy;
}

enum class Free { claimed, held, ask };

// Don't ask the same quitting owner again. Keep trying to claim the name,
// then ask the winner if a different launch got it first.
Free waitFree(const std::wstring &name, DWORD pid, RuneInstanceServe callback) {
    const auto until = Clock::now() + std::chrono::milliseconds(handedWait);
    Handle process(OpenProcess(SYNCHRONIZE, FALSE, pid));
    auto ended = [&] { return !process.value || WaitForSingleObject(process.value, 0) != WAIT_TIMEOUT; };
    std::optional<Clock::time_point> gone;
    while (Clock::now() < until) {
        HANDLE pipe = createPipe(name);
        if (pipe != INVALID_HANDLE_VALUE) {
            if (process.value && !released(pid)) WaitForSingleObject(process.value, timeLeft(until));
            listen(pipe, callback);
            return Free::claimed;
        }
        const DWORD error = GetLastError();
        if ((error != ERROR_ACCESS_DENIED && error != ERROR_PIPE_BUSY) || released(pid)) return Free::ask;
        if (ended()) {
            if (!gone) gone = Clock::now();
            if (Clock::now() - *gone > std::chrono::milliseconds(answerWithin)) return Free::ask;
        }
        Sleep(1);
    }
    return ended() ? Free::ask : Free::held;
}
} // namespace

extern "C" int32_t rune_win_instance_process_alive(uint32_t pid) {
    Handle process(OpenProcess(SYNCHRONIZE, FALSE, pid));
    return process.value && WaitForSingleObject(process.value, 0) == WAIT_TIMEOUT;
}

extern "C" void rune_win_instance_wait(uint32_t pid, int32_t claiming) {
    Handle process(OpenProcess(SYNCHRONIZE, FALSE, pid));
    if (!process.value) return;
    const auto until = Clock::now() + std::chrono::milliseconds(claiming ? 1000 : handedWait);
    do {
        const DWORD left = timeLeft(until);
        if (WaitForSingleObject(process.value, claiming ? std::min<DWORD>(left, 2) : left) != WAIT_TIMEOUT ||
            (claiming && released(pid))) break;
    } while (Clock::now() < until);
}

extern "C" int32_t rune_win_instance_claim(const uint16_t *id, size_t idLength, const uint8_t *message, uint32_t length,
                                            uint32_t handedPid, int32_t relaunching, RuneInstanceServe callback,
                                            RuneInstanceMark mark) {
    DWORD session;
    std::vector<unsigned char> sid;
    if ((!id && idLength) || (!message && length) || !callback || !ProcessIdToSessionId(GetCurrentProcessId(), &session) ||
        !userSID(GetCurrentProcess(), sid)) return 1;
    const auto waitHanded = Clock::now() + std::chrono::milliseconds(handedWait);
    for (int generation = 0; generation < 8; ++generation) {
        std::wstring name = pipeName(id, idLength, session, sid, generation);
        const auto deadline = Clock::now() + std::chrono::milliseconds(reachFor);
        std::optional<Clock::time_point> slow;
        for (;;) {
            HANDLE pipe = createPipe(name);
            if (pipe != INVALID_HANDLE_VALUE) {
                listen(pipe, callback);
                return 1;
            }
            const DWORD error = GetLastError();
            if (error != ERROR_ACCESS_DENIED && error != ERROR_PIPE_BUSY) return 1;
            if (handedPid && Clock::now() < waitHanded && rune_win_instance_process_alive(handedPid) && !released(handedPid)) {
                Sleep(1);
                continue;
            }
            ULONG server = 0;
            Sent result = send(name, sid, session, message, length, server, slow ? answerLive : answerWithin, mark);
            if (result == Sent::delivered) return 0;
            if (result == Sent::quitting) {
                const Free state = waitFree(name, server, callback);
                if (state == Free::claimed) return 1;
                if (state == Free::ask) continue;
            }
            if (result == Sent::gone && Clock::now() < deadline) continue;
            if (result == Sent::gone) return 1;
            if (result == Sent::busy && !relaunching) {
                if (!slow) slow = Clock::now() + std::chrono::milliseconds(liveWait);
                if (Clock::now() < *slow) continue;
            }
            break;
        }
    }
    return 1;
}

extern "C" void rune_win_instance_release(void) {
    AcquireSRWLockExclusive(&ownerLock);
    auto current = std::move(owner);
    if (current) SetEvent(current->stop.value);
    ReleaseSRWLockExclusive(&ownerLock);
    // All client I/O is overlapped and has one bounded deadline. Stopping
    // a listener can still answer a launch which has reached its hold phase.
    if (current && current->threadId != GetCurrentThreadId())
        WaitForSingleObject(current->thread.value, INFINITE);
}

namespace {
BOOL CALLBACK findFront(HWND window, LPARAM result) {
    DWORD pid = 0;
    GetWindowThreadProcessId(window, &pid);
    if (pid != GetCurrentProcessId() || !IsWindowVisible(window) || GetWindow(window, GW_OWNER) ||
        (GetWindowLongPtrW(window, GWL_EXSTYLE) & WS_EX_TOOLWINDOW)) return TRUE;
    *reinterpret_cast<HWND *>(result) = window;
    return FALSE;
}
}
extern "C" void rune_win_instance_raise_front(void) {
    HWND window = nullptr;
    EnumWindows(findFront, reinterpret_cast<LPARAM>(&window));
    if (window) {
        if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
        SetForegroundWindow(window);
    }
}
#endif
