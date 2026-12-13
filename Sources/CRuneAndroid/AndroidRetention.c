#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include <android/native_activity.h>

static JNIEnv *environment(ANativeActivity *a) {
    JNIEnv *env = NULL;
    if (a && a->vm && (*a->vm)->GetEnv(a->vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK)
        return env;
    return a ? a->env : NULL;
}

uint64_t rune_android_activity_token(void *activity, int32_t attaching) {
    ANativeActivity *a = activity;
    JNIEnv *env = environment(a);
    if (!env || !a->clazz) return 0;
    jclass cls = (*env)->GetObjectClass(env, a->clazz);
    jmethodID method = cls ? (*env)->GetMethodID(env, cls, "runeActivityToken", "(Z)J") : NULL;
    jlong token = method ? (*env)->CallLongMethod(env, a->clazz, method,
                                                    attaching ? JNI_TRUE : JNI_FALSE) : 0;
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); token = 0; }
    if (cls) (*env)->DeleteLocalRef(env, cls);
    return (uint64_t)token;
}

void rune_android_activity_claimed(void *activity, uint64_t token) {
    ANativeActivity *a = activity;
    JNIEnv *env = environment(a);
    if (!env || !a->clazz || !token) return;
    jclass cls = (*env)->GetObjectClass(env, a->clazz);
    jmethodID method = cls ? (*env)->GetMethodID(env, cls, "runeActivityClaimed", "(J)V") : NULL;
    if (method) (*env)->CallVoidMethod(env, a->clazz, method, (jlong)token);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    if (cls) (*env)->DeleteLocalRef(env, cls);
}

#endif
