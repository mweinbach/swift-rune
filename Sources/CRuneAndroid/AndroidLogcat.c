#if defined(__ANDROID__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "CRuneAndroid.h"
#include <android/log.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

// Keep a line short enough for one logger record including its tag.
// Split overlong lines on UTF-8 boundaries and preserve embedded NULs.
enum { kChunk = 3800 };

static void publish(char *bytes, size_t length) {
    if (length && bytes[length - 1] == '\r') --length;
    if (!length) return;
    const char saved = bytes[length];
    bytes[length] = 0;
    // Swift's fatal-error and assertion diagnostics go to stderr. Keep
    // the runtime's own error path and backtrace intact.
    int priority = strstr(bytes, "Fatal error:") || strstr(bytes, "Precondition failed:")
        || strstr(bytes, "Assertion failed:") ? ANDROID_LOG_ERROR : ANDROID_LOG_INFO;
    __android_log_write(priority, "Rune", bytes);
    bytes[length] = saved;
}

static void *drain(void *context) {
    int read_fd = (int)(intptr_t)context;
    (void)pthread_setname_np(pthread_self(), "rune-logcat");
    char input[1024], line[kChunk + 2] = {0};
    size_t used = 0;
    for (;;) {
        ssize_t count = read(read_fd, input, sizeof(input));
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        for (ssize_t i = 0; i < count; ++i) {
            if (input[i] == '\n') {
                publish(line, used);
                used = 0;
                continue;
            }
            line[used++] = input[i] != 0 ? input[i] : ' ';
            if (used > kChunk) {
                size_t split = kChunk;
                while (split && ((unsigned char)line[split] & 0xc0) == 0x80) --split;
                if (!split) split = kChunk;
                publish(line, split);
                used -= split;
                memmove(line, line + split, used);
            }
        }
    }
    publish(line, used);
    close(read_fd);
    return NULL;
}

static pthread_once_t once = PTHREAD_ONCE_INIT;
static int32_t installed;

static void start(void) {
    int fds[2];
    if (pipe2(fds, O_CLOEXEC) < 0) return;
    // Some embedders start with missing standard descriptors. Move
    // both pipe ends out of the range dup2 is about to replace.
    for (int i = 0; i < 2; ++i) {
        if (fds[i] > STDERR_FILENO) continue;
        int copy = fcntl(fds[i], F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
        if (copy < 0) {
            close(fds[0]);
            close(fds[1]);
            return;
        }
        close(fds[i]);
        fds[i] = copy;
    }
    pthread_t thread;
    if (pthread_create(&thread, NULL, drain, (void *)(intptr_t)fds[0])) {
        close(fds[0]);
        close(fds[1]);
        return;
    }
    pthread_detach(thread);
    fflush(stdout);
    fflush(stderr);
    int out = dup2(fds[1], STDOUT_FILENO);
    int err = dup2(fds[1], STDERR_FILENO);
    close(fds[1]);
    if (out >= 0) setvbuf(stdout, NULL, _IOLBF, 0);
    installed = out >= 0 && err >= 0;
}

int32_t rune_android_logcat_install(void) {
    pthread_once(&once, start);
    return installed;
}
#endif
