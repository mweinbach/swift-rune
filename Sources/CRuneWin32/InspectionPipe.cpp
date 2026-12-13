#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include "RuneInspectPipe.h"
#include <memory>
#include <string>
#include <vector>

namespace {
struct Handle {
    HANDLE raw = nullptr;
    explicit Handle(HANDLE value = nullptr) : raw(value) {}
    ~Handle() { if (raw && raw != INVALID_HANDLE_VALUE) CloseHandle(raw); }
    Handle(const Handle &) = delete;
    Handle &operator=(const Handle &) = delete;
};

// Restrict the pipe to the process user's SID. An inherited/default DACL
// may also grant access to other local users on shared machines.
HANDLE newPipe(const std::wstring &name, bool first) {
    Handle token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token.raw)) return INVALID_HANDLE_VALUE;
    DWORD required = 0;
    GetTokenInformation(token.raw, TokenUser, nullptr, 0, &required);
    if (!required) return INVALID_HANDLE_VALUE;
    std::vector<unsigned char> info(required);
    if (!GetTokenInformation(token.raw, TokenUser, info.data(), required, &required)) return INVALID_HANDLE_VALUE;
    PSID sid = reinterpret_cast<TOKEN_USER *>(info.data())->User.Sid;
    if (!IsValidSid(sid)) return INVALID_HANDLE_VALUE;
    const DWORD length = sizeof(ACL) + sizeof(ACCESS_ALLOWED_ACE) - sizeof(DWORD) + GetLengthSid(sid);
    std::vector<unsigned char> storage(length);
    auto acl = reinterpret_cast<PACL>(storage.data());
    SECURITY_DESCRIPTOR descriptor{};
    if (!InitializeAcl(acl, length, ACL_REVISION) ||
        !AddAccessAllowedAce(acl, ACL_REVISION, FILE_ALL_ACCESS, sid) ||
        !InitializeSecurityDescriptor(&descriptor, SECURITY_DESCRIPTOR_REVISION) ||
        !SetSecurityDescriptorOwner(&descriptor, sid, FALSE) ||
        !SetSecurityDescriptorDacl(&descriptor, TRUE, acl, FALSE) ||
        !IsValidSecurityDescriptor(&descriptor)) {
        return INVALID_HANDLE_VALUE;
    }
    SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), &descriptor, FALSE};
    const DWORD open = PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | (first ? FILE_FLAG_FIRST_PIPE_INSTANCE : 0);
    const DWORD mode = PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS;
    return CreateNamedPipeW(name.c_str(), open, mode, 12, 65536, 65536, 0, &attributes);
}

// Cancel then drain the overlapped request before its stack storage and
// buffer go out of scope. A successful operation can race the timeout.
template <typename Start>
int32_t transfer(HANDLE pipe, DWORD timeout, Start start) {
    Handle event(CreateEventW(nullptr, TRUE, FALSE, nullptr));
    if (!event.raw) return 0;
    OVERLAPPED operation{};
    operation.hEvent = event.raw;
    DWORD count = 0;
    if (start(&operation, &count)) return static_cast<int32_t>(count);
    if (GetLastError() != ERROR_IO_PENDING) return 0;
    const DWORD result = WaitForSingleObject(event.raw, timeout);
    if (result != WAIT_OBJECT_0) CancelIoEx(pipe, &operation);
    if (GetOverlappedResult(pipe, &operation, &count, TRUE)) return static_cast<int32_t>(count);
    if (result == WAIT_TIMEOUT && GetLastError() == ERROR_OPERATION_ABORTED) return -1;
    return 0;
}
}

struct RuneInspectListener {
    std::wstring name;
    Handle stopping{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    Handle ready{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    Handle waiting;
};

extern "C" RuneInspectListener *rune_inspect_pipe_start(const uint16_t *name, uint32_t *error) {
    auto listener = std::make_unique<RuneInspectListener>();
    if (!listener->stopping.raw || !listener->ready.raw) {
        *error = GetLastError();
        return nullptr;
    }
    listener->name = reinterpret_cast<const wchar_t *>(name);
    listener->waiting.raw = newPipe(listener->name, true);
    if (listener->waiting.raw == INVALID_HANDLE_VALUE) {
        *error = GetLastError();
        return nullptr;
    }
    return listener.release();
}

extern "C" void rune_inspect_pipe_stop(RuneInspectListener *listener) {
    SetEvent(listener->stopping.raw);
}

extern "C" void rune_inspect_pipe_destroy(RuneInspectListener *listener) {
    delete listener;
}

extern "C" void *rune_inspect_pipe_accept(RuneInspectListener *listener) {
    HANDLE events[] = {listener->stopping.raw, listener->ready.raw};
    while (WaitForSingleObject(events[0], 0) == WAIT_TIMEOUT) {
        HANDLE &pipe = listener->waiting.raw;
        if (pipe == INVALID_HANDLE_VALUE) {
            pipe = newPipe(listener->name, false);
            if (pipe == INVALID_HANDLE_VALUE) {
                if (WaitForSingleObject(events[0], 20) != WAIT_TIMEOUT) break;
                continue;
            }
        }
        ResetEvent(events[1]);
        OVERLAPPED operation{};
        operation.hEvent = events[1];
        bool connected = ConnectNamedPipe(pipe, &operation) != FALSE;
        if (!connected) {
            DWORD error = GetLastError();
            if (error == ERROR_PIPE_CONNECTED) connected = true;
            else if (error == ERROR_IO_PENDING) {
                const DWORD status = WaitForMultipleObjects(2, events, FALSE, INFINITE);
                if (status != WAIT_OBJECT_0 + 1) CancelIoEx(pipe, &operation);
                DWORD ignored = 0;
                connected = GetOverlappedResult(pipe, &operation, &ignored, TRUE) != FALSE;
                if (status != WAIT_OBJECT_0 + 1) break;
            }
        }
        if (connected) {
            HANDLE accepted = pipe;
            // Keep a pending instance alive even between short-lived clients.
            pipe = newPipe(listener->name, false);
            return accepted;
        }
        CloseHandle(pipe);
        pipe = INVALID_HANDLE_VALUE;
    }
    return nullptr;
}

extern "C" void rune_inspect_pipe_close(void *pipe) {
    CloseHandle(pipe);
}

extern "C" int32_t rune_inspect_pipe_read(void *pipe, void *buffer, uint32_t length) {
    return transfer(pipe, 500, [&](OVERLAPPED *op, DWORD *n) { return ReadFile(pipe, buffer, length, n, op); });
}

extern "C" int32_t rune_inspect_pipe_write(void *pipe, const void *buffer, uint32_t length) {
    return transfer(pipe, 5000, [&](OVERLAPPED *op, DWORD *n) { return WriteFile(pipe, buffer, length, n, op); });
}
#endif
