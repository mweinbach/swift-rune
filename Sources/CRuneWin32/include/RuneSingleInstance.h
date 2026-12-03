#ifndef RUNE_SINGLE_INSTANCE_H
#define RUNE_SINGLE_INSTANCE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Message body bytes are borrowed for the duration of receive, on the instance thread. `version` is
// 3 for a byte-safe TLV body (MAGIC_V3), 2 for NUL-separated UTF-8 (MAGIC_V2), 1 for legacy v1.
typedef int32_t (*RuneInstanceQuitting)(void);
typedef void (*RuneInstanceReceive)(const uint8_t *body, uint32_t length, int32_t version);
int32_t rune_win_instance_claim(const uint16_t *id, size_t id_length, const uint8_t *message, uint32_t length,
                                uint32_t handed_pid, RuneInstanceQuitting quitting, RuneInstanceReceive receive);
void rune_win_instance_release(void);
int32_t rune_win_instance_process_alive(uint32_t pid);
void rune_win_instance_raise_front(void);

#ifdef __cplusplus
}
#endif
#endif
