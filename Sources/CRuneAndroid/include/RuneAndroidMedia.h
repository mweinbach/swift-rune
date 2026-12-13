#ifndef RUNE_ANDROID_MEDIA_H
#define RUNE_ANDROID_MEDIA_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    void (*wake)(uint64_t);
    int64_t (*length)(uint64_t);
    int32_t (*read)(uint64_t, int64_t, uint8_t *, int32_t);
    void (*close)(uint64_t);
} RuneAndroidMediaCallbacks;

// Concatenated UTF-16 source name, then key/value pairs. lengths contains
// one element per string, allowing embedded NULs and supplementary scalars.
typedef struct {
    int32_t kind, count;
    uint64_t stream;
    const uint16_t *strings;
    const int32_t *lengths;
    int32_t units;
} RuneAndroidMediaSource;

typedef struct {
    uint16_t message[512];
    int32_t length;
} RuneAndroidMediaError;

typedef struct {
    int64_t flags, duration, position, width, height, rotation, fps_bits;
} RuneAndroidMediaStatus;

typedef struct {
    uint8_t *bytes;
    int32_t count, row_stride, pixel_stride;
} RuneAndroidMediaPlane;

typedef struct {
    uint32_t width, height;
    int32_t rotation, standard, range, transfer;
    int64_t pts;
    RuneAndroidMediaPlane y, u, v;
} RuneAndroidMediaFrame;

int32_t rune_android_media_prepare(void *activity, RuneAndroidMediaCallbacks callbacks);
int32_t rune_android_media_init(void *vm, void *context, RuneAndroidMediaCallbacks callbacks);
void *rune_android_media_open(RuneAndroidMediaSource source, int32_t video, int32_t muted,
                              float volume, uint64_t wake, RuneAndroidMediaError *error);
int32_t rune_android_media_probe(RuneAndroidMediaSource source, int32_t video,
                                 RuneAndroidMediaStatus *status, RuneAndroidMediaError *error);
// On success the caller owns the three malloc'd planes. Returns 1 with a
// frame, 0 when no frame is ready, and -1 for a malformed packet or JNI error.
int32_t rune_android_media_still(RuneAndroidMediaSource source, int64_t at_us,
                                 RuneAndroidMediaFrame *frame, RuneAndroidMediaError *error);
int32_t rune_android_media_frame(void *session, RuneAndroidMediaFrame *frame, RuneAndroidMediaError *error);
int32_t rune_android_media_status(void *session, RuneAndroidMediaStatus *status, RuneAndroidMediaError *error);
void rune_android_media_rate(void *session, float rate);
void rune_android_media_volume(void *session, float volume);
void rune_android_media_muted(void *session, int32_t muted);
void rune_android_media_seek(void *session, int64_t at_us, int32_t exact);
void rune_android_media_restart(void *session, float rate);
void rune_android_media_pause(void *session);
void rune_android_media_close(void *session);

#ifdef __cplusplus
}
#endif
#endif
