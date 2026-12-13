#pragma once
typedef struct ALooper { int active; } ALooper;
typedef int (*Callback)(int fd, int events, void *state);
enum { ALOOPER_POLL_CALLBACK = -2, ALOOPER_EVENT_INPUT = 1 };
ALooper *ALooper_forThread(void);
int ALooper_addFd(ALooper *loop, int fd, int id, int events, Callback callback, void *state);
int ALooper_removeFd(ALooper *loop, int fd);
