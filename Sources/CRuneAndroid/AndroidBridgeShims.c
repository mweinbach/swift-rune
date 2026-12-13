#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include <android/log.h>
#include <android/api-level.h>
#include <jni.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

typedef struct {
    JavaVM *vm;
    jobject view_ref;
    jmethodID perform_haptic;
    jmethodID open_url;
    jmethodID open_url_result;
    jmethodID rich_editor;
    jmethodID rich_selection;
    jmethodID exclude_capture;
    jmethodID cursor_icon;
    jmethodID intercept_back;
    jmethodID set_ime_state;
    jmethodID set_ime_editor;
    jmethodID update_ime_selection;
    jmethodID update_selection_ui;
    jmethodID open_document_fd;
    jmethodID set_surface_translucent;
    uint64_t generation;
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
        if ((*vm)->AttachCurrentThread(vm, (void *)&env, NULL) == JNI_OK && env) {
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
    jmethodID open_url_result = bridge_lookup_method(env, cls, "openUrl", "(Ljava/lang/String;)Ljava/lang/String;");
    jmethodID rich_editor = bridge_lookup_method(env, cls, "setImeState", "(ZZIILjava/lang/String;ZIIIIZ)V");
    jmethodID rich_selection = bridge_lookup_method(env, cls, "updateSelectionUi", "(ZFFFZFFFZFFFZFFI[Ljava/lang/String;Ljava/lang/String;FFFF)V");
    jmethodID exclude_capture = bridge_lookup_method(env, cls, "setExcludeFromCapture", "(Z)V");
    jmethodID cursor_icon = bridge_lookup_method(env, cls, "setPointerIconType", "(I)V");
    jmethodID intercept_back = bridge_lookup_method(env, cls, "setBackGestureInterceptEnabled", "(Z)V");
    jmethodID open_url = open_url_result ? NULL : bridge_lookup_method(env, cls, "openUrl", "(Ljava/lang/String;)Z");
    jmethodID set_ime_editor = rich_editor ? NULL : bridge_lookup_method(env, cls, "setImeState", "(ZZIILjava/lang/String;ZIIII)V");
    jmethodID set_ime_state = (set_ime_editor || rich_editor) ? NULL : bridge_lookup_method(env, cls, "setImeState", "(ZIIZ)V");
    jmethodID update_ime_selection = bridge_lookup_method(env, cls, "updateImeSelection", "(IIII)V");
    jmethodID update_selection_ui = rich_selection ? NULL : bridge_lookup_method(env, cls, "updateSelectionUi", "(ZFFFZFFFZFFFZFFIFFFF)V");
    jmethodID open_document_fd = bridge_lookup_method(env, cls, "openDocumentFd", "(Ljava/lang/String;Ljava/lang/String;)I");
    jmethodID set_surface_translucent = bridge_lookup_method(env, cls, "setSurfaceTranslucent", "(Z)V");
    int32_t sdk_int = bridge_read_sdk_int(env);
    (*env)->DeleteLocalRef(env, cls);

    jobject old_ref = NULL;
    pthread_mutex_lock(&g_bridge_lock);
    old_ref = g_bridge.view_ref;
    g_bridge.vm = vm;
    g_bridge.view_ref = global_ref;
    if (++g_bridge.generation == 0) ++g_bridge.generation;
    g_bridge.perform_haptic = perform_haptic;
    g_bridge.open_url = open_url;
    g_bridge.open_url_result = open_url_result;
    g_bridge.rich_editor = rich_editor;
    g_bridge.rich_selection = rich_selection;
    g_bridge.exclude_capture = exclude_capture;
    g_bridge.cursor_icon = cursor_icon;
    g_bridge.intercept_back = intercept_back;
    g_bridge.set_ime_state = set_ime_state;
    g_bridge.set_ime_editor = set_ime_editor;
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
    g_bridge.open_url_result = NULL;
    g_bridge.rich_editor = NULL;
    g_bridge.rich_selection = NULL;
    g_bridge.exclude_capture = NULL;
    g_bridge.cursor_icon = NULL;
    g_bridge.intercept_back = NULL;
    g_bridge.set_ime_state = NULL;
    g_bridge.set_ime_editor = NULL;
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

uint64_t rune_android_bound_view_generation(void) {
    pthread_mutex_lock(&g_bridge_lock);
    uint64_t generation = g_bridge.view_ref ? g_bridge.generation : 0;
    pthread_mutex_unlock(&g_bridge_lock);
    return generation;
}

// Native Swift hosts use ordinary UTF-8. NewStringUTF accepts modified UTF-8
// only, so non-BMP characters in URLs and file names need explicit decoding.
static jstring bridge_utf8(JNIEnv *env, const char *value) {
    size_t length = strlen(value);
    if (length > INT32_MAX) return NULL;
    if ((*env)->PushLocalFrame(env, 6) != JNI_OK) {
        bridge_clear_exception(env);
        return NULL;
    }
    jobject result = NULL;
    jclass type = (*env)->FindClass(env, "java/lang/String");
    if (bridge_clear_exception(env) || !type) goto done;
    jmethodID ctor = (*env)->GetMethodID(env, type, "<init>", "([BLjava/lang/String;)V");
    if (bridge_clear_exception(env) || !ctor) goto done;
    jstring charset = (*env)->NewStringUTF(env, "UTF-8");
    if (bridge_clear_exception(env) || !charset) goto done;
    jbyteArray bytes = (*env)->NewByteArray(env, (jsize)length);
    if (bridge_clear_exception(env) || !bytes) goto done;
    if (length) (*env)->SetByteArrayRegion(env, bytes, 0, (jsize)length, (const jbyte *)value);
    if (bridge_clear_exception(env)) goto done;
    result = (*env)->NewObject(env, type, ctor, bytes, charset);
    if (bridge_clear_exception(env)) result = NULL;
done:
    return (jstring)(*env)->PopLocalFrame(env, result);
}

int32_t rune_android_sdk_int(void) {
    pthread_mutex_lock(&g_bridge_lock);
    int32_t cached = g_bridge.cached_sdk_int;
    JavaVM *vm = g_bridge.vm;
    pthread_mutex_unlock(&g_bridge_lock);
    if (cached > 0) return cached;
    // NativeActivity and RuneSurfaceView own independent JNI peers and
    // do not bind the optional process-global Kotlin adapter.
    if (!vm) return android_get_device_api_level();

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
    jmethodID result_method = g_bridge.open_url_result;
    jmethodID method = result_method ? result_method : g_bridge.open_url;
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
        jstring jurl = bridge_utf8(env, url);
        if (!bridge_clear_exception(env) && jurl) {
            if (result_method) {
                // Current RuneView returns an error string on rejection and null on success.
                jobject reason = (*env)->CallObjectMethod(env, local, result_method, jurl);
                if (!bridge_clear_exception(env)) {
                    ok = reason == NULL;
                    if (reason) (*env)->DeleteLocalRef(env, reason);
                }
            } else {
                jboolean res = (*env)->CallBooleanMethod(env, local, method, jurl);
                if (!bridge_clear_exception(env)) ok = res == JNI_TRUE;
            }
            (*env)->DeleteLocalRef(env, jurl);
        }
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
    return ok;
}

void rune_android_set_ime_state(int32_t active, int32_t input_type, int32_t ime_options, int32_t restart) {
    rune_android_set_ime_editor(active, restart, input_type, ime_options, NULL, 0, 0, 0, 0, 0);
}

void rune_android_set_ime_editor(int32_t active, int32_t restart, int32_t input_type, int32_t ime_options,
    const char *autofill_hint, int32_t autofill_off, int32_t left, int32_t top, int32_t right, int32_t bottom) {
    rune_android_set_ime_editor_extended(active, restart, input_type, ime_options, autofill_hint, autofill_off,
        left, top, right, bottom, 0);
}

void rune_android_set_ime_editor_extended(int32_t active, int32_t restart, int32_t input_type, int32_t ime_options,
    const char *autofill_hint, int32_t autofill_off, int32_t left, int32_t top, int32_t right, int32_t bottom,
    int32_t accepts_content) {
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID rich = g_bridge.rich_editor;
    jmethodID editor = rich ? rich : g_bridge.set_ime_editor;
    jmethodID legacy = g_bridge.set_ime_state;
    if (!vm || !view_ref || (!editor && !legacy)) {
        pthread_mutex_unlock(&g_bridge_lock);
        return;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    if (env && local) {
        jboolean enabled = active != 0 ? JNI_TRUE : JNI_FALSE;
        jboolean reset = restart != 0 ? JNI_TRUE : JNI_FALSE;
        if (editor) {
            jstring hint = autofill_hint ? bridge_utf8(env, autofill_hint) : NULL;
            if (bridge_clear_exception(env)) hint = NULL;
            jvalue args[] = {
                { .z = enabled }, { .z = reset }, { .i = input_type }, { .i = ime_options },
                { .l = hint }, { .z = autofill_off != 0 }, { .i = left }, { .i = top },
                { .i = right }, { .i = bottom }, { .z = accepts_content != 0 }
            };
            // The pre-content version has the same ten leading parameters.
            (*env)->CallVoidMethodA(env, local, editor, args);
            bridge_clear_exception(env);
            if (hint) (*env)->DeleteLocalRef(env, hint);
        } else {
            (*env)->CallVoidMethod(env, local, legacy, enabled, (jint)input_type, (jint)ime_options, reset);
            bridge_clear_exception(env);
        }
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
    rune_android_update_selection_ui_extended(has_start, sx, st, sb, has_end, ex, et, eb,
        has_caret, cx, ct, cb, has_mag, mx, my, toolbar_actions, tl, tt, tr, tb, NULL, NULL, 0);
}

void rune_android_update_selection_ui_extended(
    int32_t has_start, float sx, float st, float sb,
    int32_t has_end, float ex, float et, float eb,
    int32_t has_caret, float cx, float ct, float cb,
    int32_t has_mag, float mx, float my,
    int32_t toolbar_actions,
    float tl, float tt, float tr, float tb,
    const uint16_t *labels, const int32_t *lengths, int32_t slots) {
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID rich = g_bridge.rich_selection;
    jmethodID method = rich ? rich : g_bridge.update_selection_ui;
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
        jvalue args[22] = {
            { .z = has_start != 0 }, { .f = sx }, { .f = st }, { .f = sb },
            { .z = has_end != 0 }, { .f = ex }, { .f = et }, { .f = eb },
            { .z = has_caret != 0 }, { .f = cx }, { .f = ct }, { .f = cb },
            { .z = has_mag != 0 }, { .f = mx }, { .f = my }, { .i = toolbar_actions }
        };
        if ((*env)->PushLocalFrame(env, 10) != JNI_OK) {
            bridge_clear_exception(env);
        } else {
            int tail = 16;
            if (rich) {
                if (slots < 0 || slots > 5 || (slots > 0 && (!lengths || !labels))) goto done;
                jclass string_class = (*env)->FindClass(env, "java/lang/String");
                if (bridge_clear_exception(env) || !string_class) goto done;
                jobjectArray suggestions = (*env)->NewObjectArray(env, slots, string_class, NULL);
                if (bridge_clear_exception(env) || !suggestions) goto done;
                for (int i = 0; i <= slots && lengths && labels; ++i) {
                    int32_t n = lengths[i];
                    if (n < 0) goto done;
                    if (i == slots && n == 0) break;
                    jstring text = (*env)->NewString(env, (const jchar *)labels, n);
                    if (bridge_clear_exception(env) || !text) goto done;
                    labels += n;
                    if (i == slots) args[17].l = text;
                    else {
                        (*env)->SetObjectArrayElement(env, suggestions, i, text);
                        if (bridge_clear_exception(env)) goto done;
                    }
                }
                args[16].l = suggestions;
                tail = 18;
            }
            args[tail].f = tl;
            args[tail + 1].f = tt;
            args[tail + 2].f = tr;
            args[tail + 3].f = tb;
            (*env)->CallVoidMethodA(env, local, method, args);
            bridge_clear_exception(env);
        done:
            (*env)->PopLocalFrame(env, NULL);
        }
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
}

int32_t rune_android_apply_view_options(int32_t exclude, int32_t cursor, int32_t intercept) {
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID secure = g_bridge.exclude_capture;
    jmethodID icon = g_bridge.cursor_icon;
    jmethodID back = g_bridge.intercept_back;
    if (!vm || !view_ref || (!secure && !icon && !back)) {
        pthread_mutex_unlock(&g_bridge_lock);
        return 0;
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    int32_t secured = 0;
    if (env && local) {
        if (secure) {
            (*env)->CallVoidMethod(env, local, secure, (jboolean)(exclude != 0));
            secured = !bridge_clear_exception(env);
        }
        if (icon) {
            (*env)->CallVoidMethod(env, local, icon, (jint)cursor);
            bridge_clear_exception(env);
        }
        if (back) {
            (*env)->CallVoidMethod(env, local, back, (jboolean)(intercept != 0));
            bridge_clear_exception(env);
        }
        (*env)->DeleteLocalRef(env, local);
    }
    bridge_detach_env(vm, did_attach);
    return secured;
}

int32_t rune_android_open_document_fd(const char *uri, const char *mode) {
    if (!uri || !mode) return -1;
    pthread_mutex_lock(&g_bridge_lock);
    JavaVM *vm = g_bridge.vm;
    jobject view_ref = g_bridge.view_ref;
    jmethodID method = g_bridge.open_document_fd;
    if (!vm || !view_ref || !method) {
        pthread_mutex_unlock(&g_bridge_lock);
        return rune_android_documents_open(uri, mode);
    }
    int did_attach = 0;
    JNIEnv *env = bridge_attach_env(vm, &did_attach);
    jobject local = env ? (*env)->NewLocalRef(env, view_ref) : NULL;
    if (env && bridge_clear_exception(env)) local = NULL;
    pthread_mutex_unlock(&g_bridge_lock);

    int32_t fd = -1;
    if (env && local) {
        jstring juri = bridge_utf8(env, uri);
        if (bridge_clear_exception(env)) juri = NULL;
        jstring jmode = juri ? bridge_utf8(env, mode) : NULL;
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
