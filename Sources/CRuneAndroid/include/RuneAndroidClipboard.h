#ifndef RUNE_ANDROID_CLIPBOARD_H
#define RUNE_ANDROID_CLIPBOARD_H

#include <stdint.h>

// Install once on the main looper, before the guest starts taking input.
// Retains an application context in Java, never an Activity or SurfaceView.
void rune_android_clipboard_prepare(void *activity);
int32_t rune_android_clipboard_init(void *java_vm, void *context);
int64_t rune_android_clipboard_revision(void);
int64_t rune_android_clipboard_clear(int64_t expected_revision);

enum RuneAndroidClipboardKind {
    RUNE_ANDROID_CLIP_TEXT = 0,
    RUNE_ANDROID_CLIP_SECRET = 1,
    RUNE_ANDROID_CLIP_HTML = 2,
    RUNE_ANDROID_CLIP_IMAGE = 3
};

// Return the revision assigned by ClipboardManager's bridge or -1 on failure.
// HTML uses both fields. A PNG uses only the payload. Strings are UTF-8.
int64_t rune_android_clipboard_write(int32_t kind, const uint8_t *text, int32_t text_length,
                                     const uint8_t *payload, int32_t payload_length);

typedef struct {
    uint8_t *bytes;
    int32_t count;
} RuneAndroidClipboardBytes;

typedef struct {
    RuneAndroidClipboardBytes text, html, png;
    int32_t concealed;
} RuneAndroidClipboardSnapshot;

// mode 0 reads text, mode 1 includes HTML, mode 2 also reads image bytes.
int32_t rune_android_clipboard_read(int32_t mode, RuneAndroidClipboardSnapshot *out);
void rune_android_clipboard_release(RuneAndroidClipboardSnapshot *snapshot);

typedef void (*RuneAndroidClipboardListener)(uint64_t token, uint64_t revision);
void rune_android_clipboard_watch(uint64_t token, RuneAndroidClipboardListener listener);
void rune_android_clipboard_unwatch(uint64_t token);

#endif
