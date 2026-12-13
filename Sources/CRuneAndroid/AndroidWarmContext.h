#ifndef RUNE_ANDROID_WARM_CONTEXT_H
#define RUNE_ANDROID_WARM_CONTEXT_H
#include "RuneAndroidPrewarm.h"
#include <EGL/egl.h>

EGLDisplay rune_android_shared_egl_display(void);
int rune_android_attach_window_context(
    EGLDisplay display, EGLConfig config, EGLNativeWindowType window,
    EGLContext *context, EGLSurface *surface, void *state,
    RuneAndroidTakeContext take, void (*abandon)(void *, int32_t));
#endif
