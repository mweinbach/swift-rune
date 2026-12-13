#if defined(__ANDROID__)
#include "RuneAndroidSemantics.h"
#include "AndroidJava.h"
#include <android/native_activity.h>
#include <stdlib.h>

struct RuneAndroidSemantics {
    ANativeActivity *activity;
    void *context;
    RuneAndroidSemanticAction action;
    jmethodID attach, publish, reader, presence, document, haptic, display_hz, options;
};

static JNIEnv *semantics_env(ANativeActivity *a) {
    if (!a) return NULL;
    if (a->vm) {
        JNIEnv *env = NULL;
        if ((*a->vm)->GetEnv(a->vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK && env)
            return env;
    }
    return a->env;
}

void rune_android_take_saved_state(void *activity, void *context, RuneAndroidRestoredState receive) {
    ANativeActivity *a = activity;
    JNIEnv *env = semantics_env(a);
    if (!env || !a->clazz || !receive || (*env)->PushLocalFrame(env, 8) < 0) return;
    jclass cls = (*env)->GetObjectClass(env, a->clazz);
    if (rune_java_failed(env) || !cls) goto done;
    jmethodID take = (*env)->GetMethodID(env, cls, "takeRuneSavedState", "()[B");
    if (rune_java_failed(env) || !take) goto done;
    jbyteArray data = (jbyteArray)(*env)->CallObjectMethod(env, a->clazz, take);
    if (rune_java_failed(env) || !data) goto done;
    jsize n = (*env)->GetArrayLength(env, data);
    if (rune_java_failed(env) || n <= 0 || n > 256 * 1024) goto done;
    jbyte *bytes = (*env)->GetByteArrayElements(env, data, NULL);
    if (rune_java_failed(env) || !bytes) goto done;
    receive(context, (const uint8_t *)bytes, n);
    (*env)->ReleaseByteArrayElements(env, data, bytes, JNI_ABORT);
done:
    (*env)->PopLocalFrame(env, NULL);
}

int32_t rune_android_publish_saved_state(RuneAndroidSemantics *bridge, const uint8_t *bytes, int32_t count) {
    if (!bridge || !bridge->activity || !bytes || count <= 0 || count > 256 * 1024) return 0;
    ANativeActivity *a = bridge->activity;
    JNIEnv *env = semantics_env(a);
    if (!env || !a->clazz || (*env)->PushLocalFrame(env, 8) < 0) return 0;
    int32_t ok = 0;
    jclass cls = (*env)->GetObjectClass(env, a->clazz);
    if (rune_java_failed(env) || !cls) goto done;
    jmethodID publish = (*env)->GetMethodID(env, cls, "publishRuneSavedState", "([B)V");
    if (rune_java_failed(env) || !publish) goto done;
    jbyteArray data = rune_java_bytes(env, bytes, count);
    if (data) {
        (*env)->CallVoidMethod(env, a->clazz, publish, data);
        ok = !rune_java_failed(env);
    }
done:
    (*env)->PopLocalFrame(env, NULL);
    return ok;
}

static jboolean on_action(JNIEnv *env, jobject receiver, jlong peer, jstring op, jint node, jbyteArray payload) {
    RuneAndroidSemantics *bridge = (RuneAndroidSemantics *)(intptr_t)peer;
    if (!bridge || !op || !bridge->activity || !(*env)->IsSameObject(env, receiver, bridge->activity->clazz)) return JNI_FALSE;
    const char *name = (*env)->GetStringUTFChars(env, op, NULL);
    if (!name) return JNI_FALSE;
    jsize size = payload ? (*env)->GetArrayLength(env, payload) : 0;
    jbyte *bytes = size > 0 ? (*env)->GetByteArrayElements(env, payload, NULL) : NULL;
    int32_t result = (!size || bytes) && bridge->action(bridge->context, name, node, (const uint8_t *)bytes, size);
    if (bytes) (*env)->ReleaseByteArrayElements(env, payload, bytes, JNI_ABORT);
    (*env)->ReleaseStringUTFChars(env, op, name);
    return result ? JNI_TRUE : JNI_FALSE;
}

RuneAndroidSemantics *rune_android_semantics_open(void *opaque, void *context, RuneAndroidSemanticAction action) {
    ANativeActivity *a = opaque;
    if (!a || !a->clazz || !action) return NULL;
    JNIEnv *env = semantics_env(a);
    if (!env) return NULL;
    jclass cls = (*env)->GetObjectClass(env, a->clazz);
    if (!cls) return NULL;
    // Register on the declaring class when the embedding app subclasses RuneActivity or RuneSurfaceView.
    jmethodID declared = (*env)->GetMethodID(env, cls, "runeHostClass", "()Ljava/lang/Class;");
    jclass host = declared ? (jclass)(*env)->CallObjectMethod(env, a->clazz, declared) : NULL;
    if (!host || (*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        (*env)->DeleteLocalRef(env, cls);
        return NULL;
    }
    RuneAndroidSemantics *bridge = calloc(1, sizeof(*bridge));
    if (bridge) {
        bridge->activity = a;
        bridge->context = context;
        bridge->action = action;
        // A plain NativeActivity can still host a Rune GPU surface without the Java adapter.
        // Clear pending NoSuchMethodError after each failed lookup so CheckJNI never aborts.
        bridge->attach = (*env)->GetMethodID(env, cls, "setRunePeer", "(J)V");
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); bridge->attach = NULL; }
        if (bridge->attach) {
            bridge->publish = (*env)->GetMethodID(env, cls, "updateRuneSnapshot", "(Z[B)V");
            if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); bridge->publish = NULL; }
        }
        if (bridge->publish) {
            bridge->reader = (*env)->GetMethodID(env, cls, "isRuneReaderActive", "()Z");
            if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); bridge->reader = NULL; }
        }
        // A plain embedded surface has no Activity to own a credential intent.
        bridge->presence = (*env)->GetMethodID(env, cls, "showRunePresence", "(J[B)V");
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); bridge->presence = NULL; }
        bridge->document = (*env)->GetMethodID(env, cls, "startRuneDocumentPick", "(J[B)V");
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); bridge->document = NULL; }
        bridge->haptic = (*env)->GetMethodID(env, cls, "performHaptic", "(I)V");
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); bridge->haptic = NULL; }
        bridge->options = (*env)->GetMethodID(env, cls, "setRuneHostOptions", "(I)V");
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); bridge->options = NULL; }
        bridge->display_hz = (*env)->GetMethodID(env, cls, "runeDisplayHz", "()F");
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); bridge->display_hz = NULL; }
        JNINativeMethod methods[] = {{"nativeRuneAction", "(JLjava/lang/String;I[B)Z", (void *)on_action}};
        int registered = bridge->reader && (*env)->RegisterNatives(env, host, methods, 1) == JNI_OK;
        if (registered) {
            (*env)->CallVoidMethod(env, a->clazz, bridge->attach, (jlong)(intptr_t)bridge);
        }
        if (!registered || (*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
            free(bridge);
            bridge = NULL;
        }
    }
    (*env)->DeleteLocalRef(env, host);
    (*env)->DeleteLocalRef(env, cls);
    return bridge;
}

void rune_android_semantics_close(RuneAndroidSemantics *bridge) {
    if (!bridge) return;
    JNIEnv *env = semantics_env(bridge->activity);
    if (env && bridge->activity && bridge->activity->clazz && bridge->attach) {
        (*env)->CallVoidMethod(env, bridge->activity->clazz, bridge->attach, (jlong)0);
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    }
    free(bridge);
}

void rune_android_prompt_error_clear(RuneAndroidPromptError *error) {
    if (!error) return;
    free(error->message);
    *error = (RuneAndroidPromptError){0};
}

// Called with an exception pending inside the request's local reference frame.
// Keep UTF-16 throughout, including supplementary characters and embedded NULs.
static void prompt_failure(JNIEnv *env, RuneAndroidPromptError *error) {
    jthrowable thrown = (*env)->ExceptionOccurred(env);
    (*env)->ExceptionClear(env);
    if (!thrown || !error) return;
    jclass cls = (*env)->GetObjectClass(env, thrown);
    if (!cls || (*env)->ExceptionCheck(env)) goto done;
    jmethodID describe = (*env)->GetMethodID(env, cls, "toString", "()Ljava/lang/String;");
    if (!describe || (*env)->ExceptionCheck(env)) goto done;
    jstring message = (jstring)(*env)->CallObjectMethod(env, thrown, describe);
    if ((*env)->ExceptionCheck(env) || !message) goto done;
    jsize n = (*env)->GetStringLength(env, message);
    if (n > 0 && (size_t)n <= SIZE_MAX / sizeof(jchar)) {
        error->message = malloc((size_t)n * sizeof(jchar));
        if (error->message) {
            (*env)->GetStringRegion(env, message, 0, n, (jchar *)error->message);
            if ((*env)->ExceptionCheck(env)) rune_android_prompt_error_clear(error);
            else error->length = n;
        }
    }
done:
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
}

static int32_t request_status(RuneAndroidSemantics *bridge, jmethodID method, uint64_t id,
                             const uint8_t *json, int32_t length, RuneAndroidPromptError *error) {
    if (error) *error = (RuneAndroidPromptError){0};
    if (!bridge || !bridge->activity || !bridge->activity->clazz) return 3; // host detached
    if (!method) return 1;
    if (!json || length <= 0) return 5;
    JNIEnv *env = semantics_env(bridge->activity);
    if (!env) return 1;
    if ((*env)->PushLocalFrame(env, 8) < 0) {
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        return 5;
    }
    int32_t status = 5;
    // A synchronous Java callback can close the host. Avoid dereferencing the
    // bridge after dispatch, and hold the receiver until the call returns.
    jobject receiver = (*env)->NewLocalRef(env, bridge->activity->clazz);
    if (receiver && !(*env)->ExceptionCheck(env)) {
        jbyteArray payload = (*env)->NewByteArray(env, length);
        if (payload && !(*env)->ExceptionCheck(env)) {
            (*env)->SetByteArrayRegion(env, payload, 0, length, (const jbyte *)json);
            if (!(*env)->ExceptionCheck(env)) {
                (*env)->CallVoidMethod(env, receiver, method, (jlong)id, payload);
                if (!(*env)->ExceptionCheck(env)) status = 0;
            }
        }
    }
    if ((*env)->ExceptionCheck(env)) prompt_failure(env, error);
    (*env)->PopLocalFrame(env, NULL);
    return status;
}

int32_t rune_android_presence_submit(RuneAndroidSemantics *bridge, uint64_t id,
                                     const uint8_t *json, int32_t length, RuneAndroidPromptError *error) {
    return request_status(bridge, bridge ? bridge->presence : NULL, id, json, length, error);
}

int32_t rune_android_presence_start(RuneAndroidSemantics *bridge, uint64_t id, const uint8_t *json, int32_t length) {
    return rune_android_presence_submit(bridge, id, json, length, NULL) == 0;
}

int32_t rune_android_semantics_options(RuneAndroidSemantics *bridge, int32_t flags) {
    if (!bridge || !bridge->options || !bridge->activity || !bridge->activity->clazz) return 0;
    JNIEnv *env = semantics_env(bridge->activity);
    if (!env) return 0;
    (*env)->CallVoidMethod(env, bridge->activity->clazz, bridge->options, (jint)flags);
    return !rune_java_failed(env);
}

float rune_android_semantics_display_hz(RuneAndroidSemantics *bridge) {
    if (!bridge || !bridge->display_hz) return 0;
    JNIEnv *env = semantics_env(bridge->activity);
    if (!env || !bridge->activity->clazz) return 0;
    jfloat hz = (*env)->CallFloatMethod(env, bridge->activity->clazz, bridge->display_hz);
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); return 0; }
    return hz;
}

int32_t rune_android_semantics_haptic(RuneAndroidSemantics *bridge, int32_t constant) {
    if (!bridge || !bridge->haptic) return 0;
    JNIEnv *env = semantics_env(bridge->activity);
    if (!env || !bridge->activity->clazz) return 0;
    (*env)->CallVoidMethod(env, bridge->activity->clazz, bridge->haptic, (jint)constant);
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); return 0; }
    return 1;
}

int32_t rune_android_document_start(RuneAndroidSemantics *bridge, uint64_t id, const uint8_t *json, int32_t length) {
    return bridge && request_status(bridge, bridge->document, id, json, length, NULL) == 0;
}

int32_t rune_android_semantics_reader(RuneAndroidSemantics *bridge) {
    if (!bridge) return 0;
    JNIEnv *env = semantics_env(bridge->activity);
    if (!env || !bridge->activity || !bridge->activity->clazz || !bridge->reader) return 0;
    jboolean enabled = (*env)->CallBooleanMethod(env, bridge->activity->clazz, bridge->reader);
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); return 0; }
    return enabled;
}

void rune_android_semantics_publish(RuneAndroidSemantics *bridge, int32_t tree, const uint8_t *json, int32_t length) {
    if (!bridge || !json || length <= 0) return;
    JNIEnv *env = semantics_env(bridge->activity);
    if (!env || !bridge->activity || !bridge->activity->clazz || !bridge->publish) return;
    jbyteArray array = (*env)->NewByteArray(env, length);
    if (array) {
        (*env)->SetByteArrayRegion(env, array, 0, length, (const jbyte *)json);
        if (!(*env)->ExceptionCheck(env))
            (*env)->CallVoidMethod(env, bridge->activity->clazz, bridge->publish, (jboolean)(tree != 0), array);
        (*env)->DeleteLocalRef(env, array);
    }
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); }
}
#endif
