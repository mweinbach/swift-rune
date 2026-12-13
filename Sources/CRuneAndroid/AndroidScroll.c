#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include <android/native_activity.h>

// ViewConfiguration follows the Activity's display density and resource
// overlays. Read it for wheel events only. Missing factors are resolved by
// AndroidWheel, including Android's API 24–25 64 dp fallback.
static float scroll_factor(JNIEnv *env, jobject config, jclass cls, const char *name) {
    jmethodID getter = (*env)->GetMethodID(env, cls, name, "()F");
    jfloat value = getter ? (*env)->CallFloatMethod(env, config, getter) : 0;
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        return 0;
    }
    return value;
}

void rune_android_scroll_factors(void *activity, RuneAndroidMotion *motion) {
    ANativeActivity *a = activity;
    JNIEnv *env = NULL;
    if (!a || !a->vm || !a->clazz || !motion ||
        (*a->vm)->GetEnv(a->vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK || !env) return;
    if (!__builtin_available(android 26, *)) return;
    if ((*env)->PushLocalFrame(env, 6) != 0) {
        (*env)->ExceptionClear(env);
        return;
    }
    jclass cls = (*env)->FindClass(env, "android/view/ViewConfiguration");
    if (!cls) goto done;
    jmethodID get = (*env)->GetStaticMethodID(env, cls, "get",
        "(Landroid/content/Context;)Landroid/view/ViewConfiguration;");
    if (!get) goto done;
    jobject config = (*env)->CallStaticObjectMethod(env, cls, get, a->clazz);
    if (!config || (*env)->ExceptionCheck(env)) goto done;
    motion->hfactor = scroll_factor(env, config, cls, "getScaledHorizontalScrollFactor");
    motion->vfactor = scroll_factor(env, config, cls, "getScaledVerticalScrollFactor");
done:
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    (*env)->PopLocalFrame(env, NULL);
}
#endif
