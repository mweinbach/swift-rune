/* Local-only interaction timing, tooling/interaction/export.rs. */
#if !defined(_WIN32) && !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "CRuneProcwatch.h"

#if defined(__wasi__) || defined(__wasm__)
bool rune_perf_post_local(bool ipv6, uint32_t ipv4_tail, uint16_t port,
                          const uint8_t *json, size_t length) {
    (void)ipv6; (void)ipv4_tail; (void)port; (void)json; (void)length;
    return false;
}
#else
#include <limits.h>
#include <stdio.h>
#include <string.h>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
typedef SOCKET LocalSocket;
typedef int AddressLength;
typedef WSAPOLLFD LocalPoll;
#define BAD_SOCKET INVALID_SOCKET
#define close_socket closesocket
#define poll_local WSAPoll
static uint64_t ticks(void) { return GetTickCount64(); }
static bool retry(void) {
    int code = WSAGetLastError();
    return code == WSAEINTR || code == WSAEWOULDBLOCK || code == WSAEINPROGRESS;
}
static bool nonblocking(LocalSocket fd) {
    u_long enabled = 1;
    return ioctlsocket(fd, FIONBIO, &enabled) == 0;
}
#else
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
typedef int LocalSocket;
typedef socklen_t AddressLength;
typedef struct pollfd LocalPoll;
#define BAD_SOCKET (-1)
#define close_socket close
#define poll_local poll
static uint64_t ticks(void) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now)) return 0;
    return (uint64_t)now.tv_sec * 1000 + (uint64_t)now.tv_nsec / 1000000;
}
static bool retry(void) {
    return errno == EINTR || errno == EWOULDBLOCK || errno == EAGAIN || errno == EINPROGRESS;
}
static bool nonblocking(LocalSocket fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) || fcntl(fd, F_SETFD, FD_CLOEXEC))
        return false;
#ifdef SO_NOSIGPIPE
    int one = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one))) return false;
#endif
    return true;
}
#endif

static bool ready(LocalSocket fd, short events, uint64_t deadline) {
    LocalPoll p = {fd, events, 0};
    for (;;) {
        uint64_t now = ticks();
        if (now >= deadline) return false;
        int count = poll_local(&p, 1, (int)(deadline - now));
        if (count >= 0) return count == 1 && (p.revents & events) != 0;
        if (!retry()) return false;
    }
}

static bool write_all(LocalSocket fd, const char *bytes, size_t length, uint64_t deadline) {
    while (length) {
        if (!ready(fd, POLLOUT, deadline)) return false;
        int n = length > INT_MAX ? INT_MAX : (int)length;
        int flags = 0;
#ifdef MSG_NOSIGNAL
        flags = MSG_NOSIGNAL;
#endif
        int sent = (int)send(fd, bytes, n, flags);
        if (sent < 0 && retry()) continue;
        if (sent <= 0) return false;
        bytes += sent;
        length -= (size_t)sent;
    }
    return true;
}

static bool post(LocalSocket fd, const struct sockaddr *address, AddressLength size,
                 const char *host, const uint8_t *json, size_t length) {
    if (!nonblocking(fd)) return false;
    if (connect(fd, address, size)) {
        int error = 0;
        AddressLength n = sizeof(error);
        if (!retry() || !ready(fd, POLLOUT, ticks() + 250) ||
            getsockopt(fd, SOL_SOCKET, SO_ERROR, (char *)&error, &n) || error) return false;
    }
    char header[256];
    int count = snprintf(header, sizeof(header),
                         "POST /v1/traces HTTP/1.1\r\nHost: %s\r\nContent-Type: application/json\r\n"
                         "Content-Length: %zu\r\nConnection: close\r\n\r\n", host, length);
    if (count < 1 || (size_t)count >= sizeof(header)) return false;
    uint64_t until = ticks() + 2000;
    if (!write_all(fd, header, (size_t)count, until) ||
        !write_all(fd, (const char *)json, length, until)) return false;
    /* Read once to let the collector finish. Never follow redirects. */
    if (ready(fd, POLLIN, ticks() + 2000)) {
        char reply[256];
        (void)recv(fd, reply, sizeof(reply), 0);
    }
    return true;
}

bool rune_perf_post_local(bool ipv6, uint32_t ipv4_tail, uint16_t port,
                          const uint8_t *json, size_t length) {
    if (!json || !length || !port) return false;
#if defined(_WIN32)
    WSADATA data;
    if (WSAStartup(MAKEWORD(2, 2), &data)) return false;
#endif
    bool sent = false;
    LocalSocket fd = socket(ipv6 ? AF_INET6 : AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd != BAD_SOCKET) {
        char host[32];
        if (ipv6) {
            struct sockaddr_in6 address = {0};
            address.sin6_family = AF_INET6;
            address.sin6_port = htons(port);
            address.sin6_addr.s6_addr[15] = 1;
            snprintf(host, sizeof(host), "[::1]:%u", (unsigned)port);
            sent = post(fd, (const struct sockaddr *)&address, sizeof(address), host, json, length);
        } else {
            struct sockaddr_in address = {0};
            address.sin_family = AF_INET;
            address.sin_port = htons(port);
            address.sin_addr.s_addr = htonl(0x7f000000u | (ipv4_tail & 0xffffffu));
            snprintf(host, sizeof(host), "127.%u.%u.%u:%u", (unsigned)((ipv4_tail >> 16) & 255),
                     (unsigned)((ipv4_tail >> 8) & 255), (unsigned)(ipv4_tail & 255), (unsigned)port);
            sent = post(fd, (const struct sockaddr *)&address, sizeof(address), host, json, length);
        }
        close_socket(fd);
    }
#if defined(_WIN32)
    WSACleanup();
#endif
    return sent;
}
#endif
