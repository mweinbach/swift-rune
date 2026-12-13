#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Signal handles may be used on any thread. All voice API calls must run in
// the apartment that called rune_sapi_create, including final release.
typedef struct RuneSapi RuneSapi;
typedef struct {
    uint32_t kind;
    uint32_t stream;
    uint32_t start;
    uint32_t length;
} RuneSapiEvent;
typedef void (*RuneSapiVoice)(void *user, const uint16_t *id, const uint16_t *name,
                              const uint16_t *language, int32_t is_default);

void *rune_sapi_signal_create(void);
void rune_sapi_signal_set(void *signal);
void rune_sapi_signal_free(void *signal);
RuneSapi *rune_sapi_create(void);
void rune_sapi_destroy(RuneSapi *context);
void rune_sapi_voices(RuneSapi *context, void *user, RuneSapiVoice append);
int32_t rune_sapi_wait(RuneSapi *context, void *signal);
int32_t rune_sapi_event(RuneSapi *context, RuneSapiEvent *event);
int32_t rune_sapi_start(RuneSapi *context, const uint16_t *text, int32_t xml,
                        const uint16_t *voice_id, int32_t rate, uint16_t volume, uint32_t *stream);
int32_t rune_sapi_pause(RuneSapi *context);
int32_t rune_sapi_resume(RuneSapi *context);
void rune_sapi_stop(RuneSapi *context);

#ifdef __cplusplus
}
#endif
