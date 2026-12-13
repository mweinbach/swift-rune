#ifndef RUNE_WIN_CREDENTIALS_H
#define RUNE_WIN_CREDENTIALS_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// A single CRED_TYPE_GENERIC entry. The two views borrow from allocation
// until rune_win_credential_release, including when the payload is empty.
typedef struct {
    void *allocation;
    const uint16_t *account;
    const uint8_t *bytes;
    uint32_t length;
} RuneWinCredential;

uint32_t rune_win_credential_write(const uint16_t *target, const uint16_t *account,
                                   const uint8_t *bytes, uint32_t length);
uint32_t rune_win_credential_read(const uint16_t *target, RuneWinCredential *out);
void rune_win_credential_release(RuneWinCredential *entry);
uint32_t rune_win_credential_delete(const uint16_t *target);

#ifdef __cplusplus
}
#endif
#endif
