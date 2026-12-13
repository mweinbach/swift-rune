#ifndef RUNE_SINGLE_INSTANCE_H
#define RUNE_SINGLE_INSTANCE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The server callback runs on the instance thread. The opaque pipe is
// borrowed until serve returns. Its overlapped operations honor shutdown.
typedef struct RuneInstancePipe RuneInstancePipe;
typedef void (*RuneInstanceServe)(RuneInstancePipe *pipe);
typedef void (*RuneInstanceMark)(const char *name);
int32_t rune_win_instance_claim(const uint16_t *id, size_t id_length, const uint8_t *message, uint32_t length,
                                uint32_t handed_pid, int32_t relaunching, RuneInstanceServe serve, RuneInstanceMark mark);
void rune_win_instance_release(void);
int32_t rune_win_instance_process_alive(uint32_t pid);
void rune_win_instance_wait(uint32_t pid, int32_t claiming);
void rune_win_instance_raise_front(void);

enum { RUNE_LAUNCH_ARGUMENTS, RUNE_LAUNCH_DIRECTORY, RUNE_LAUNCH_EXECUTABLE };
typedef void (*RuneLaunchValue)(void *context, const uint16_t *units, size_t length);
void rune_win_launch_info(uint32_t part, void *context, RuneLaunchValue receive);
// Null-terminated UTF-16 fields and double-null-terminated environment.
// The return value is the Win32 status, zero on success.
uint32_t rune_win_relaunch(const uint16_t *executable, const uint16_t *command,
                          const uint16_t *directory, const uint16_t *environment, uint32_t *child);

int32_t rune_win_instance_stopped(RuneInstancePipe *pipe);
int32_t rune_win_instance_connect(RuneInstancePipe *pipe);
void rune_win_instance_disconnect(RuneInstancePipe *pipe);
// Returns the Win32 status. The byte count is written on success.
uint32_t rune_win_instance_io(RuneInstancePipe *pipe, uint8_t *buffer, uint32_t length, int32_t writing,
                              uint32_t wait_ms, int32_t cancellable, uint32_t *processed);

#ifdef __cplusplus
}
#endif
#endif
