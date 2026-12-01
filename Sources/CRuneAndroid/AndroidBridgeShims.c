#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include <android/log.h>
#include <jni.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    JavaVM *vm;
    jobject view_ref;
    jmethodID perform_haptic;
    jmethodID open_url;
    jmethodID set_ime_state;
    jmethodID update_ime_selection;
    jmethodID update_selection_ui;
    jmethodID open_document_fd;
    jmethodID set_surface_translucent;
    int32_t cached_sdk_int;
} RuneAndroidBridgeState;

static pthread_mutex_t g_bridge_lock = PTHREAD_MUTEX_INITIALIZER;
static RuneAndroidBridgeState g_bridge = {0};

static int bridge_clear_exception(JNIEnv *env) {
    if (env && (*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        return 1;
    }
    return 0;
}

static jmethodID bridge_lookup_method(JNIEnv *env, jclass cls, const char *name, const char *sig) {
    if (!env || !cls) return NULL;
    jmethodID id = (*env)->GetMethodID(env, cls, name, sig);
    if (bridge_clear_exception(env)) return NULL;
    return id;
}

static JNIEnv *bridge_attach_env(JavaVM *vm, int *did_attach) {
    *did_attach = 0;
    if (!vm) return NULL;
    JNIEnv *env = NULL;
    jint rc = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
    if (rc == JNI_OK && env) return env;
    if (rc == JNI_EDETACHED) {
        if ((*vm)->AttachCurrentThread(vm, &env, NULL) == JNI_OK && env) {
            *did_attach = 1;
            return env;
        }
    }
    return NULL;
}

static void bridge_detach_env(JavaVM *vm, int did_attach) {
    if (did_attach && vm) {
        (*vm)->DetachCurrentThread(vm);
    }
}

static int32_t bridge_read_sdk_int(JNIEnv *env) {
    if (!env) return 0;
    jclass cls = (*env)->FindClass(env, "android/os/Build$VERSION");
    if (bridge_clear_exception(env) || !cls) return 0;
    jfieldID field = (*env)->GetStaticFieldID(env, cls, "SDK_INT", "I");
    int32_t sdk = 0;
    if (!bridge_clear_exception(env) && field) {
        jint value = (*env)->GetStaticIntField(env, cls, field);
        if (!bridge_clear_exception(env)) sdk = (int32_t)value;
    }
    (*env)->DeleteLocalRef(env, cls);
    return sdk;
}

int32_t rune_android_bind_view_bridge(void *jni_env, void *view_obj) {
    JNIEnv *env = (JNIEnv *)jni_env;
    jobject view = (jobject)view_obj;
    if (!env || !view) return 0;

    JavaVM *vm = NULL;
    if ((*env)->GetJavaVM(env, &vm) != JNI_OK || !vm) return 0;

    jclass cls = (*env)->GetObjectClass(env, view);
    if (bridge_clear_exception(env) || !cls) return 0;

    jobject global_ref = (*env)->NewGlobalRef(env, view);
    if (bridge_clear_exception(env) || !global_ref) {
        (*env)->DeleteLocalRef(env, cls);
        return 0;
    }

    jmethodID perform_haptic = bridge_lookup_method(env, cls, "performHaptic", "(I)V");
    jmethodID open_url = bridge_lookup_method(env, cls, "openUrl", "(Ljava/lang/String;)Z");
    jmethodID set_ime_state = bridge_lookup_method(env, cls, "setImeState", "(ZIIZ)V");
    jmethodID update_ime_selection = bridge_lookup_method(env, cls, "updateImeSelection", "(IIII)V");
    jmethodID update_selection_ui = bridge_lookup_method(env, cls, "updateSelectionUi", "(ZFFFZFFFZFFFZFFIFFFF)V");
    jmethodID open_document_fd = bridge_lookup_method(env, cls, "openDocumentFd", "(Ljava/lang/String;Ljava/lang/String;)I");
    jmethodID set_surface_translucent = bridge_lookup_method(env, cls, "setSurfaceTranslucent", "(Z)V");
    int32_t sdk_int = bridge_read_sdk_int(env);
    (*env)->DeleteLocalRef(env, cls);

    jobject old_ref = NULL;
    pthread_mutex_lock(&g_bridge_lock);
    old_ref = g_bridge.view_ref;
    g_bridge.vm = vm;
    g_bridge.view_ref = global_ref;
    g_bridge.perform_haptic = perform_haptic;
    g_bridge.open_url = open_url;
    g_bridge.set_ime_state = set_ime_state;
    g_bridge.update_ime_selection = update_ime_selection;
    g_bridge.update_selection_ui = update_selection_ui;
    g_bridge.open_document_fd = open_document_fd;
    g_bridge.set_surface_translucent = set_surface_translucent;
    if (sdk_int > 0) g_bridge.cached_sdk_int = sdk_int;
    pthread_mutex_unlock(&g_bridge_lock);

    if (old_ref) {
        (*env)->DeleteGlobalRef(env, old_ref);
    }
    return 1;
}

void rune_android_unbind_view_bridge(void *jni_env) {
    JNIEnv *env = (JNIEnv *)jni_env;
    jobject old_ref = NULL;
    JavaVM *vm = NULL;
    pthread_mutex_lock(&g_bridge_lock);
    vm = g_bridge.vm;
    old_ref = g_bridge.view_ref;
    g_bridge.view_ref = NULL;
    g_bridge.perform_haptic = NULL;
    g_bridge.open_url = NULL;
    g_bridge.set_ime_state = NULL;
    g_bridge.update_ime_selection = NULL;
    g_bridge.update_selection_ui = NULL;
    g_bridge.open_document_fd = NULL;
    g_bridge.set_surface_translucent = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    if (!old_ref) return;
    int did_attach = 0;
    if (!env) env = bridge_attach_env(vm, &did_attach);
    if (env) {
        (*env)->DeleteGlobalRef(env, old_ref);
        bridge_clear_exception(env);
    }
    bridge_detach_env(vm, did_attach);
}

int32_t rune_android_sdk_int(void) {
    pthread_mutex_lock(&g_bridge_lock);
    int32_t cached = g_bridge.cached_sdk_int;
    JavaVM *vm = g_bridge.vm;
    pthread_mutex_unlock(&g_bridge_lock);
    if (cached > 0 || !vm) return cached;

    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    if (!env) return 0;
    int32_t sdk = bridge_read_sdk_int(env);
    bridge_detach_env(vm, did_attach);

    if (sdk > 0) {
        pthread_mutex_lock(&g_bridge_lock);
        g_bridge.cached_sdk_int = sdk;
        pthread_mutex_unlock(&g_bridge_lock);
    }
    return sdk;
}

void rune_android_perform_haptic(int32_t constant) {
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID method = g_bridge.perform_haptic;
    if (!vm || !view_ref || !method) {
        pthread_mutex_unlock(&g_bridge_lock);
        return;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    if (env && local) {
        (*env)->CallVoidMethod(env, local, method, (jint)constant);
        bridge_clear_exception(env);
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
}

int32_t rune_android_open_url(const char *url) {
    if (!url) return 0;
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID method = g_bridge.open_url;
    if (!vm || !view_ref || !method) {
        pthread_mutex_unlock(&g_bridge_lock);
        return 0;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    int32_t ok = 0;
    if (env && local) {
        jstring jurl = (*env)->NewStringUTF(env, url);
        if (!bridge_clear_exception(env) && jurl) {
            jboolean res = (*env)->CallBooleanMethod(env, local, method, jurl);
            if (!bridge_clear_exception(env)) ok = (res == JNI_TRUE) ? 1 : 0;
            (*env)->DeleteLocalRef(env, jurl);
        }
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
    return ok;
}

void rune_android_set_ime_state(int32_t active, int32_t input_type, int32_t ime_options, int32_t restart) {
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID method = g_bridge.set_ime_state;
    if (!vm || !view_ref || !method) {
        pthread_mutex_unlock(&g_bridge_lock);
        return;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    if (env && local) {
        (*env)->CallVoidMethod(
            env, local, method,
            (jboolean)(active != 0 ? JNI_TRUE : JNI_FALSE),
            (jint)input_type,
            (jint)ime_options,
            (jboolean)(restart != 0 ? JNI_TRUE : JNI_FALSE)
        );
        bridge_clear_exception(env);
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
}

void rune_android_update_ime_selection(int32_t sel_start, int32_t sel_end, int32_t comp_start, int32_t comp_end) {
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID method = g_bridge.update_ime_selection;
    if (!vm || !view_ref || !method) {
        pthread_mutex_unlock(&g_bridge_lock);
        return;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    if (env && local) {
        (*env)->CallVoidMethod(env, local, method, (jint)sel_start, (jint)sel_end, (jint)comp_start, (jint)comp_end);
        bridge_clear_exception(env);
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
}

void rune_android_update_selection_ui(
    int32_t has_start, float sx, float st, float sb,
    int32_t has_end, float ex, float et, float eb,
    int32_t has_caret, float cx, float ct, float cb,
    int32_t has_mag, float mx, float my,
    int32_t toolbar_actions,
    float tl, float tt, float tr, float tb
) {
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID method = g_bridge.update_selection_ui;
    if (!vm || !view_ref || !method) {
        pthread_mutex_unlock(&g_bridge_lock);
        return;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    if (env && local) {
        (*env)->CallVoidMethod(
            env, local, method,
            (jboolean)(has_start != 0 ? JNI_TRUE : JNI_FALSE), (jfloat)sx, (jfloat)st, (jfloat)sb,
            (jboolean)(has_end != 0 ? JNI_TRUE : JNI_FALSE), (jfloat)ex, (jfloat)et, (jfloat)eb,
            (jboolean)(has_caret != 0 ? JNI_TRUE : JNI_FALSE), (jfloat)cx, (jfloat)ct, (jfloat)cb,
            (jboolean)(has_mag != 0 ? JNI_TRUE : JNI_FALSE), (jfloat)mx, (jfloat)my,
            (jint)toolbar_actions,
            (jfloat)tl, (jfloat)tt, (jfloat)tr, (jfloat)tb
        );
        bridge_clear_exception(env);
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
}

int32_t rune_android_open_document_fd(const char *uri, const char *mode) {
    if (!uri || !mode) return -1;
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID method = g_bridge.open_document_fd;
    if (!vm || !view_ref || !method) {
        pthread_mutex_unlock(&g_bridge_lock);
        return -1;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    int32_t fd = -1;
    if (env && local) {
        jstring juri = (*env)->NewStringUTF(env, uri);
        if (bridge_clear_exception(env)) juri = NULL;
        jstring jmode = juri ? (*env)->NewStringUTF(env, mode) : NULL;
        if (bridge_clear_exception(env)) jmode = NULL;
        if (juri && jmode) {
            jint res = (*env)->CallIntMethod(env, local, method, juri, jmode);
            if (!bridge_clear_exception(env)) fd = (int32_t)res;
        }
        if (jmode) (*env)->DeleteLocalRef(env, jmode);
        if (juri) (*env)->DeleteLocalRef(env, juri);
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
    return fd;
}

void rune_android_set_surface_translucent(int32_t translucent) {
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID method = g_bridge.set_surface_translucent;
    if (!vm || !view_ref || !method) {
        pthread_mutex_unlock(&g_bridge_lock);
        return;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    /* Invoke outside g_bridge_lock because SurfaceHolder.setFormat can re-enter synchronously. */
    if (env && local) {
        (*env)->CallVoidMethod(env, local, method, (jboolean)(translucent != 0 ? JNI_TRUE : JNI_FALSE));
        bridge_clear_exception(env);
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
}

void rune_android_logcat_write(int32_t priority, const char *tag, const char *message) {
    if (!message) return;
    __android_log_write((int)priority, tag ? tag : "Rune", message);
}

// Weak no-op android_main so cdylibs linking android_native_app_glue never fail to link when
// RuneActivity subclasses android.app.Activity directly (upstream commit 048ee573b).
__attribute__((weak, visibility("default")))
void android_main(void *state) {
    (void)state;
}
#endif
