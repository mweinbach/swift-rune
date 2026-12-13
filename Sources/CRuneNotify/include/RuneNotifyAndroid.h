#ifndef RUNE_NOTIFY_ANDROID_H
#define RUNE_NOTIFY_ANDROID_H

#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* JNI references are borrowed only for the duration of these calls.
   Keep the public C module importable by Swift without exporting jni.h. */
typedef int32_t (*RuneNotifyAndroidReceiver)(int32_t event, const uint8_t *bytes, size_t count);
enum RuneNotifyAndroidOperation {
    RUNE_NOTIFY_ANDROID_ATTACH = 0,
    RUNE_NOTIFY_ANDROID_ACTIVITY = 1,
    RUNE_NOTIFY_ANDROID_PROBE = 2,
    RUNE_NOTIFY_ANDROID_PROMPT = 3,
    RUNE_NOTIFY_ANDROID_REQUESTED = 4,
    RUNE_NOTIFY_ANDROID_POST = 5,
    RUNE_NOTIFY_ANDROID_REMOVE = 6,
    RUNE_NOTIFY_ANDROID_FOCUSED = 7,
    RUNE_NOTIFY_ANDROID_INTENT = 8,
    RUNE_NOTIFY_ANDROID_PREPARE = 9,
    RUNE_NOTIFY_ANDROID_AVAILABLE = 10,
    RUNE_NOTIFY_ANDROID_DETACH = 11,
    RUNE_NOTIFY_ANDROID_APPLICATION_ICON = 12,
    RUNE_NOTIFY_ANDROID_FALLBACK_ICON = 13,
    RUNE_NOTIFY_ANDROID_REMOVE_GROUP = 14,
    RUNE_NOTIFY_ANDROID_LIST = 15
};
int32_t rune_notify_android_init(void *java_vm, void *context);
/* Image data stays binary across JNI. List invokes its receiver synchronously. */
int32_t rune_notify_android_post_media(const uint8_t *data, size_t count, const uint8_t *avatar,
                                      size_t avatar_count, const uint8_t *image, size_t image_count);
typedef void (*RuneNotifyAndroidSummary)(void *context, const uint8_t *bytes, size_t count);
int32_t rune_notify_android_list(RuneNotifyAndroidSummary receiver, void *context);
void rune_notify_android_bind(RuneNotifyAndroidReceiver receiver);
int32_t rune_notify_android_dispatch(int32_t operation, const uint8_t *data, size_t count, void *object);

#ifdef __cplusplus
}
#endif
#endif
