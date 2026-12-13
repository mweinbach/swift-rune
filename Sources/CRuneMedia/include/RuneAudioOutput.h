#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>

/* A WASAPI packet can be unaligned and uninitialized. Validate its byte extent and copy
 * initialized source bytes without ever binding the device memory as a float pointer. */
static inline int rune_pcm_copy_frames(void *destination, size_t capacity,
                                       const void *source, size_t bytes, size_t frames, size_t stride) {
    if (!destination || !source || !frames || !stride || frames > (size_t)PTRDIFF_MAX / stride)
        return 0;
    if (frames * stride != bytes || bytes > capacity) return 0;
    memcpy(destination, source, bytes);
    return 1;
}

static inline int rune_pcm_float_format(uint16_t tag, uint16_t channels, uint16_t bits, uint16_t stride) {
    return tag == 3 && bits == 32 && channels && channels <= UINT16_MAX / sizeof(float)
        && stride == channels * sizeof(float);
}

/* Keep the HRESULT classification available to every target so synthetic
 * transport tests exercise exactly the policy used by the Windows sink. */
static inline int rune_wasapi_classify(uint32_t code) {
    switch (code) {
    case 0x88890004u: /* AUDCLNT_E_DEVICE_INVALIDATED */
    case 0x88890026u: return 1; /* AUDCLNT_E_RESOURCES_INVALIDATED */
    case 0x88890010u: return 2; /* AUDCLNT_E_SERVICE_NOT_RUNNING */
    case 0x8889000fu: return 3; /* AUDCLNT_E_ENDPOINT_CREATE_FAILED */
    case 0x80070490u: return 4; /* E_NOTFOUND */
    default: return 0;
    }
}

#ifdef _WIN32
#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneWasapi RuneWasapi;
/* Worker-thread confined. Opener returns the negotiated rate and channels. Operations return
 * a non-negative frame count, -1 on device loss, or -2 to request a default endpoint rebind. */
RuneWasapi *rune_wasapi_open(uint32_t *rate, uint16_t *channels, int floating, int negotiate,
                             uint32_t target_ms, char *error, size_t capacity);
/* Video uses the multimedia role and honors separate default-device
 * selections. General audio output continues to use the console role. */
RuneWasapi *rune_wasapi_open_video(uint32_t rate, uint16_t channels, char *error, size_t capacity);
RuneWasapi *rune_wasapi_open_video_checked(uint32_t rate, uint16_t channels, char *error, size_t capacity,
                                          uint32_t *status);
uint32_t rune_wasapi_last_status(const RuneWasapi *output);
int rune_wasapi_output_changed(RuneWasapi *output);

/* Created by the playback owner. Watch and unwatch are paired on the
 * rendering thread, which owns all COM objects. Signal may run anywhere. */
typedef struct RuneWasapiWake RuneWasapiWake;
RuneWasapiWake *rune_wasapi_wake_create(void);
void rune_wasapi_watch(RuneWasapiWake *wake);
void rune_wasapi_unwatch(RuneWasapiWake *wake);
void rune_wasapi_wake_destroy(RuneWasapiWake *wake);
void rune_wasapi_signal(RuneWasapiWake *wake);
int rune_wasapi_take_available(RuneWasapiWake *wake);
/* 0 timeout, 1 control or device change, 2 render event, -1 failure */
int rune_wasapi_wait(RuneWasapiWake *wake, RuneWasapi *output, uint32_t timeout_ms);

void rune_wasapi_fade_and_stop(RuneWasapi *output);
int rune_wasapi_available(RuneWasapi *output);
int rune_wasapi_write(RuneWasapi *output, const uint8_t *pcm, size_t bytes);
int rune_wasapi_latency(RuneWasapi *output);
typedef struct RuneWasapiTiming {
    double latency;
    uint64_t position, frequency, qpc100ns;
    int64_t now, qpc_frequency;
} RuneWasapiTiming;
/* Latency is seconds. IAudioClock timestamps are 100 ns units. */
int rune_wasapi_timing(RuneWasapi *output, RuneWasapiTiming *timing);
int rune_wasapi_flush(RuneWasapi *output);
int rune_wasapi_full(RuneWasapi *output);
const char *rune_wasapi_error(RuneWasapi *output);
void rune_wasapi_close(RuneWasapi *output);

#ifdef __cplusplus
}
#endif
#endif
