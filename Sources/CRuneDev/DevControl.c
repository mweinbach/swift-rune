#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1
#endif
#include "CRuneDev.h"
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
typedef SOCKET RuneSocket;
#define BAD_SOCKET INVALID_SOCKET
#define close_socket closesocket
#else
#include <errno.h>
#include <fcntl.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
typedef int RuneSocket;
#define BAD_SOCKET (-1)
#define close_socket close
#endif

struct RuneDevControl { RuneSocket listener; };


struct RuneDevPeer { RuneSocket fd; };

#if defined(_WIN32)
typedef int RuneSockLen;
typedef WSAPOLLFD DevPollFd;
static int net_start(void) {
    WSADATA ws;
    return WSAStartup(MAKEWORD(2, 2), &ws);
}
static void net_stop(void) { WSACleanup(); }
static int net_error(void) { return WSAGetLastError(); }
static uint64_t now_ms(void) { return (uint64_t)GetTickCount64(); }
static int make_private(RuneSocket fd) {
    return SetHandleInformation((HANDLE)fd, HANDLE_FLAG_INHERIT, 0) != 0;
}
static int nonblocking(RuneSocket fd) {
    u_long flag = 1;
    return ioctlsocket(fd, FIONBIO, &flag) == 0;
}
#else
typedef socklen_t RuneSockLen;
typedef struct pollfd DevPollFd;
static int net_start(void) { return 0; }
static void net_stop(void) {}
static int net_error(void) { return errno; }
static uint64_t now_ms(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (uint64_t)time.tv_sec * 1000 + (uint64_t)time.tv_nsec / 1000000;
}
static int make_private(RuneSocket fd) {
    int flags = fcntl(fd, F_GETFD);
    if (flags < 0 || fcntl(fd, F_SETFD, flags | FD_CLOEXEC) < 0) return 0;
#if defined(SO_NOSIGPIPE)
    int yes = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes))) return 0;
#endif
    return 1;
}
static int nonblocking(RuneSocket fd) {
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}
#endif

static int send_message(RuneSocket fd, const char *message) {
    int len = (int)strlen(message);
    int flags = 0;
#ifdef MSG_NOSIGNAL
    flags |= MSG_NOSIGNAL;
#endif
    while (len > 0) {
        int n = (int)send(fd, message, len, flags);
#if !defined(_WIN32)
        if (n < 0 && errno == EINTR) continue;
#endif
        if (n <= 0) return 0;
        message += n;
        len -= n;
    }
    return 1;
}

/* The requested family determines the complete bind address. No hostname or
   external interface can reach either of these developer-only listeners. */
RuneDevControl *rune_dev_inspect_listen(int ipv6, uint16_t *port, int *error_code) {
    int rc = net_start();
    if (error_code) *error_code = rc;
    if (rc) return NULL;
    struct sockaddr_storage addr;
    memset(&addr, 0, sizeof(addr));
    struct sockaddr_in *v4 = (struct sockaddr_in *)&addr;
    struct sockaddr_in6 *v6 = (struct sockaddr_in6 *)&addr;
    RuneSockLen len;
    if (ipv6) {
        len = sizeof(*v6);
        v6->sin6_family = AF_INET6;
#if defined(__APPLE__)
        v6->sin6_len = sizeof(*v6);
#endif
        v6->sin6_addr = in6addr_loopback;
        v6->sin6_port = htons(port ? *port : 0);
    } else {
        len = sizeof(*v4);
        v4->sin_family = AF_INET;
#if defined(__APPLE__)
        v4->sin_len = sizeof(*v4);
#endif
        v4->sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        v4->sin_port = htons(port ? *port : 0);
    }
    RuneSocket fd = socket(addr.ss_family, SOCK_STREAM, IPPROTO_TCP);
    if (fd == BAD_SOCKET || !make_private(fd) || !nonblocking(fd)) goto failed;
#if defined(_WIN32)
    {
        int on = 1;
        if (setsockopt(fd, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char *)&on, sizeof(on))) goto failed;
    }
#endif
    if (bind(fd, (const struct sockaddr *)&addr, len) != 0 ||
        getsockname(fd, (struct sockaddr *)&addr, &len) != 0 ||
        (ipv6 ? !IN6_IS_ADDR_LOOPBACK(&v6->sin6_addr) : v4->sin_addr.s_addr != htonl(INADDR_LOOPBACK)) ||
        listen(fd, SOMAXCONN) != 0) goto failed;

    RuneDevControl *control = (RuneDevControl *)calloc(1, sizeof(*control));
    if (!control) goto failed;
    control->listener = fd;
    if (port) *port = ntohs(ipv6 ? v6->sin6_port : v4->sin_port);
    return control;

failed:
    if (error_code) *error_code = net_error();
    if (fd != BAD_SOCKET) close_socket(fd);
    net_stop();
    return NULL;
}

RuneDevControl *rune_dev_control_open(uint16_t *port, int *error_code) {
    if (port) *port = 0;
    return rune_dev_inspect_listen(0, port, error_code);
}

/* Clients can arrive at any time between launches. The listener backlog
   holds completed handshakes without a permanent worker thread. Fan out
   the command first, then poll all replies against one monotonic budget
   so an unresponsive child cannot block the others from saving. */
int rune_dev_control_save(RuneDevControl *control, uint32_t timeout_ms) {
    if (!control || !timeout_ms) return 0;
    const uint64_t deadline = now_ms() + timeout_ms;
    enum { MAX_CLIENTS = 128 };
    DevPollFd clients[MAX_CLIENTS];
    char first[MAX_CLIENTS][2];
    size_t lengths[MAX_CLIENTS];
    memset(lengths, 0, sizeof(lengths));
    unsigned count = 0;
    while (count < MAX_CLIENTS && now_ms() < deadline) {
        RuneSocket fd = accept(control->listener, NULL, NULL);
        if (fd == BAD_SOCKET) break;
        if (!make_private(fd) || !nonblocking(fd) || !send_message(fd, "SAVE\n")) {
            close_socket(fd);
            continue;
        }
        clients[count].fd = fd;
        clients[count].events = POLLIN;
        clients[count].revents = 0;
        ++count;
    }

    int saved = 0;
    while (count) {
        uint64_t now = now_ms();
        if (now >= deadline) break;
        uint64_t left = deadline - now;
        int timeout = left > INT32_MAX ? INT32_MAX : (int)left;
#if defined(_WIN32)
        int rc = WSAPoll(clients, count, timeout);
#else
        int rc = poll(clients, count, timeout);
        if (rc < 0 && errno == EINTR) continue;
#endif
        if (rc <= 0) break;
        for (unsigned i = count; i-- > 0;) {
            if (!clients[i].revents) continue;
            char buffer[256];
            int n = (int)recv(clients[i].fd, buffer, sizeof(buffer), 0);
            int done = n <= 0;
            for (int j = 0; j < n; ++j) {
                if (buffer[j] == '\n') { done = 1; break; }
                if (lengths[i] < 2) first[i][lengths[i]] = buffer[j];
                if (++lengths[i] > 4096) { done = 1; break; }
            }
            if (!done) continue;
            if (lengths[i] >= 2 && lengths[i] <= 4096 &&
                first[i][0] == 'O' && first[i][1] == 'K') saved = 1;
            close_socket(clients[i].fd);
            --count;
            if (i != count) {
                clients[i] = clients[count];
                lengths[i] = lengths[count];
                memcpy(first[i], first[count], sizeof(first[i]));
            }
        }
    }
    while (count) close_socket(clients[--count].fd);
    return saved;
}

void rune_dev_control_close(RuneDevControl *control) {
    if (!control) return;
    close_socket(control->listener);
    free(control);
    net_stop();
}

static int socket_ready(RuneSocket fd, short events, uint64_t deadline) {
    DevPollFd item = { fd, events, 0 };
    for (;;) {
        uint64_t now = now_ms();
        if (now >= deadline) return 0;
        uint64_t left = deadline - now;
        int timeout = left > INT32_MAX ? INT32_MAX : (int)left;
#if defined(_WIN32)
        int rc = WSAPoll(&item, 1, timeout);
#else
        int rc = poll(&item, 1, timeout);
        if (rc < 0 && errno == EINTR) continue;
#endif
        return rc > 0;
    }
}

RuneDevPeer *rune_dev_inspect_accept(RuneDevControl *control, uint32_t timeout_ms) {
    if (!control || !socket_ready(control->listener, POLLIN, now_ms() + timeout_ms)) return NULL;
    RuneSocket fd = accept(control->listener, NULL, NULL);
    if (fd == BAD_SOCKET) return NULL;
    // The worker can outlive the listening socket and needs its own Winsock reference.
    if (!make_private(fd) || !nonblocking(fd) || net_start() != 0) {
        close_socket(fd);
        return NULL;
    }
    int on = 1;
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (const char *)&on, sizeof(on));
    RuneDevPeer *peer = (RuneDevPeer *)calloc(1, sizeof(*peer));
    if (!peer) { close_socket(fd); net_stop(); return NULL; }
    peer->fd = fd;
    return peer;
}

static int connect_inspect(RuneSocket fd, const struct sockaddr *address, RuneSockLen size) {
    if (!nonblocking(fd)) return 0;
    if (connect(fd, address, size) != 0) {
#if defined(_WIN32)
        if (net_error() != WSAEWOULDBLOCK) return 0;
#else
        if (errno != EINPROGRESS && errno != EINTR) return 0;
#endif
        if (!socket_ready(fd, POLLOUT, now_ms() + 5000)) return 0;
        int err = 0;
        RuneSockLen len = sizeof(err);
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, (char *)&err, &len) != 0 || err) return 0;
    }
    int yes = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (const char *)&yes, sizeof(yes));
    return 1;
}

static RuneDevPeer *local_connect(const char *host, uint16_t port, int inspect) {
    if (!host || !port || net_start() != 0) return NULL;
    struct sockaddr_storage bytes;
    memset(&bytes, 0, sizeof(bytes));
    struct sockaddr_in *v4 = (struct sockaddr_in *)&bytes;
    struct sockaddr_in6 *v6 = (struct sockaddr_in6 *)&bytes;
    RuneSockLen size;
    if (inet_pton(AF_INET, host, &v4->sin_addr) == 1 &&
        (ntohl(v4->sin_addr.s_addr) >> 24) == 127) {
        v4->sin_family = AF_INET;
        v4->sin_port = htons(port);
        size = sizeof(*v4);
#if defined(__APPLE__)
        v4->sin_len = size;
#endif
    } else if (inet_pton(AF_INET6, host, &v6->sin6_addr) == 1 &&
               IN6_IS_ADDR_LOOPBACK(&v6->sin6_addr)) {
        v6->sin6_family = AF_INET6;
        v6->sin6_port = htons(port);
        size = sizeof(*v6);
#if defined(__APPLE__)
        v6->sin6_len = size;
#endif
    } else {
        net_stop();
        return NULL;
    }
    RuneSocket fd = socket(bytes.ss_family, SOCK_STREAM, IPPROTO_TCP);
    if (fd == BAD_SOCKET || !make_private(fd) ||
        (inspect ? !connect_inspect(fd, (const struct sockaddr *)&bytes, size)
                 : connect(fd, (const struct sockaddr *)&bytes, size) != 0)) {
        if (fd != BAD_SOCKET) close_socket(fd);
        net_stop();
        return NULL;
    }
    RuneDevPeer *peer = (RuneDevPeer *)calloc(1, sizeof(*peer));
    if (!peer) { close_socket(fd); net_stop(); return NULL; }
    peer->fd = fd;
    return peer;
}

RuneDevPeer *rune_dev_peer_connect(const char *host, uint16_t port) {
    return local_connect(host, port, 0);
}

RuneDevPeer *rune_dev_inspect_connect(int ipv6, uint16_t port) {
    return local_connect(ipv6 ? "::1" : "127.0.0.1", port, 1);
}

static int retry_socket(void) {
#if defined(_WIN32)
    int err = net_error();
    return err == WSAEINTR || err == WSAEWOULDBLOCK;
#else
    return errno == EINTR || errno == EWOULDBLOCK || errno == EAGAIN;
#endif
}

int rune_dev_inspect_write(RuneDevPeer *peer, const uint8_t *bytes, int size) {
    if (!peer || !bytes || size < 0) return 0;
    int flags = 0;
#ifdef MSG_NOSIGNAL
    flags |= MSG_NOSIGNAL;
#endif
    uint64_t deadline = now_ms() + 5000;
    while (size) {
        if (!socket_ready(peer->fd, POLLOUT, deadline)) return 0;
        int sent = (int)send(peer->fd, (const char *)bytes, size, flags);
        if (sent < 0 && retry_socket()) continue;
        if (sent <= 0) return 0;
        size -= sent;
        bytes += sent;
    }
    return 1;
}

int rune_dev_inspect_read(RuneDevPeer *peer, void *bytes, int size, uint32_t timeout_ms) {
    if (!peer || !bytes || size <= 0) return -1;
    uint64_t deadline = now_ms() + timeout_ms;
    while (socket_ready(peer->fd, POLLIN, deadline)) {
        int n = (int)recv(peer->fd, (char *)bytes, size, 0);
        if (n < 0 && retry_socket()) continue;
        return n < 0 ? 0 : n;
    }
    return -1;
}

int rune_dev_peer_wait_for_save(RuneDevPeer *peer) {
    if (!peer) return 0;
    char text[64];
    size_t count = 0;
    while (count < sizeof(text)) {
        char ch;
        int n = (int)recv(peer->fd, &ch, 1, 0);
#if !defined(_WIN32)
        if (n < 0 && errno == EINTR) continue;
#endif
        if (n <= 0) return 0;
        if (ch == '\n') {
            if (count == 4 && memcmp(text, "SAVE", 4) == 0) return 1;
            count = 0;
        } else if (ch != '\r') text[count++] = ch;
    }
    return 0;
}

int rune_dev_peer_reply(RuneDevPeer *peer, int saved) {
    return peer && send_message(peer->fd, saved ? "OK\n" : "ERR\n");
}

void rune_dev_peer_close(RuneDevPeer *peer) {
    if (!peer) return;
    close_socket(peer->fd);
    free(peer);
    net_stop();
}
