#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include "AndroidJava.h"
#include "AndroidWarmContext.h"
#include <android/asset_manager_jni.h>
#include <android/native_activity.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <stdlib.h>

// The worker may outlive its launching Activity. Hold the assets, never
// an Activity-local JNI reference or a pointer into a SurfaceView session.
struct RuneAndroidWarmContext {
    JavaVM *vm;
    jobject assets_ref;
    AAssetManager *assets;
    EGLDisplay display;
    EGLConfig config;
    EGLContext context;
    EGLSurface pbuffer;
};

RuneAndroidWarmContext *rune_android_warm_assets(void *activity) {
    ANativeActivity *host = activity;
    if (!host || !host->clazz || !host->vm) return NULL;
    int attached = 0;
    JNIEnv *env = rune_java_enter(host->vm, &attached);
    if (!env) return NULL;
    RuneAndroidWarmContext *warm = NULL;
    jclass context = (*env)->GetObjectClass(env, host->clazz);
    if (rune_java_failed(env) || !context) goto done;
    jmethodID method = (*env)->GetMethodID(env, context, "getAssets", "()Landroid/content/res/AssetManager;");
    if (rune_java_failed(env) || !method) goto done;
    jobject local = (*env)->CallObjectMethod(env, host->clazz, method);
    if (rune_java_failed(env) || !local) goto done;
    AAssetManager *assets = AAssetManager_fromJava(env, local);
    if (rune_java_failed(env) || !assets) goto done;
    warm = calloc(1, sizeof(*warm));
    if (!warm) goto done;
    warm->vm = host->vm;
    warm->assets = assets;
    warm->assets_ref = (*env)->NewGlobalRef(env, local);
    if (rune_java_failed(env) || !warm->assets_ref) {
        free(warm);
        warm = NULL;
    }
done:
    rune_java_exit(host->vm, env, attached);
    return warm;
}

char *rune_android_warm_shader(RuneAndroidWarmContext *warm, const char *name) {
    if (!warm || !warm->assets) return NULL;
    ANativeActivity shader_owner = { .assetManager = warm->assets };
    return rune_android_read_shader(&shader_owner, name);
}

static const EGLint context_attributes[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };

int32_t rune_android_warm_open(RuneAndroidWarmContext *warm) {
    if (!warm || warm->context != EGL_NO_CONTEXT) return 0;
    const EGLint attrs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    const EGLint tiny[] = { EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE };
    EGLint count = 0;
    warm->display = rune_android_shared_egl_display();
    if (warm->display == EGL_NO_DISPLAY || !eglBindAPI(EGL_OPENGL_ES_API) ||
        !eglChooseConfig(warm->display, attrs, &warm->config, 1, &count) || !count) return 0;
    warm->context = eglCreateContext(warm->display, warm->config, EGL_NO_CONTEXT, context_attributes);
    if (warm->context == EGL_NO_CONTEXT) return 0;
    warm->pbuffer = eglCreatePbufferSurface(warm->display, warm->config, tiny);
    // Surfaceless contexts are supported by EGL 1.5 and many 1.4 drivers.
    // If neither option is supported the real window takes the cold path.
    return eglMakeCurrent(warm->display, warm->pbuffer, warm->pbuffer, warm->context);
}

int32_t rune_android_warm_complete(RuneAndroidWarmContext *warm) {
    if (!warm || !warm->context || eglGetCurrentContext() != warm->context) return 0;
    glFlush();
    if (!eglMakeCurrent(warm->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT)) return 0;
    if (warm->pbuffer) eglDestroySurface(warm->display, warm->pbuffer);
    warm->pbuffer = EGL_NO_SURFACE;
    eglReleaseThread();
    return 1;
}

int32_t rune_android_warm_matches(RuneAndroidWarmContext *warm, void *display, void *config) {
    return warm && warm->context && warm->display == display && warm->config == config;
}

void *rune_android_warm_take(RuneAndroidWarmContext *warm) {
    if (!warm || warm->pbuffer) return NULL;
    EGLContext context = warm->context;
    warm->context = EGL_NO_CONTEXT;
    return context;
}

void rune_android_warm_destroy(RuneAndroidWarmContext *warm) {
    if (!warm) return;
    if (warm->context && eglGetCurrentContext() == warm->context)
        eglMakeCurrent(warm->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    if (warm->pbuffer) eglDestroySurface(warm->display, warm->pbuffer);
    if (warm->context) eglDestroyContext(warm->display, warm->context);
    if (warm->assets_ref) {
        int attached = 0;
        JNIEnv *env = rune_java_enter(warm->vm, &attached);
        if (env) {
            (*env)->DeleteGlobalRef(env, warm->assets_ref);
            rune_java_exit(warm->vm, env, attached);
        }
    }
    free(warm);
}

int rune_android_attach_window_context(
    EGLDisplay display, EGLConfig config, EGLNativeWindowType window,
    EGLContext *context, EGLSurface *surface, void *state,
    RuneAndroidTakeContext take, void (*abandon)(void *, int32_t)) {
    *surface = eglCreateWindowSurface(display, config, window, NULL);
    if (*surface == EGL_NO_SURFACE) return 0;
    if (take && abandon) {
        *context = take(state, display, config);
        if (*context != EGL_NO_CONTEXT) {
            if (eglMakeCurrent(display, *surface, *surface, *context)) return 1;
            // A speculative context has never presented to the window.
            // Drop its renderer without touching the currently bound GL
            // context, then retry with a fresh window-backed device.
            abandon(state, 0);
            eglDestroyContext(display, *context);
        }
    }
    *context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
    return *context != EGL_NO_CONTEXT && eglMakeCurrent(display, *surface, *surface, *context);
}
#endif
