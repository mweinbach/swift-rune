#ifndef RUNE_ANDROID_PREWARM_H
#define RUNE_ANDROID_PREWARM_H
#include <stdint.h>

// The host makes a one-time offer to adopt the warm renderer after EGL
// chooses the real window format. No public callback table ABI changes.
typedef void *(*RuneAndroidTakeContext)(void *state, void *display, void *config);
void rune_android_activity_prewarmer(void *activity, RuneAndroidTakeContext take);
void rune_android_surface_prewarmer(void *surface, RuneAndroidTakeContext take);

typedef struct RuneAndroidWarmContext RuneAndroidWarmContext;
RuneAndroidWarmContext *rune_android_warm_assets(void *activity);
char *rune_android_warm_shader(RuneAndroidWarmContext *warm, const char *name);
int32_t rune_android_warm_open(RuneAndroidWarmContext *warm);
int32_t rune_android_warm_complete(RuneAndroidWarmContext *warm);
int32_t rune_android_warm_matches(RuneAndroidWarmContext *warm, void *display, void *config);
void *rune_android_warm_take(RuneAndroidWarmContext *warm);
void rune_android_warm_destroy(RuneAndroidWarmContext *warm);
#endif
