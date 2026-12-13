#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include "AndroidJava.h"
#include <android/native_activity.h>
#include <math.h>

// Bare NativeActivity embedders may have no RuneHostBridge Java view.
// Density and fontScale are independent Android configuration values.
float rune_android_read_font_scale(void *context) {
    ANativeActivity *host = context;
    if (!host || !host->clazz) return 1.0f;
    int attached = 0;
    JNIEnv *env = rune_java_enter(host->vm, &attached);
    if (!env) return 1.0f;
    float scale = 1.0f;
    jclass owner = (*env)->GetObjectClass(env, host->clazz);
    if (rune_java_failed(env) || !owner) goto done;
    jmethodID resources_method = (*env)->GetMethodID(env, owner, "getResources", "()Landroid/content/res/Resources;");
    if (rune_java_failed(env) || !resources_method) goto done;
    jobject resources = (*env)->CallObjectMethod(env, host->clazz, resources_method);
    if (rune_java_failed(env) || !resources) goto done;
    jclass resource_type = (*env)->GetObjectClass(env, resources);
    if (rune_java_failed(env) || !resource_type) goto done;
    jmethodID config_method = (*env)->GetMethodID(env, resource_type, "getConfiguration", "()Landroid/content/res/Configuration;");
    if (rune_java_failed(env) || !config_method) goto done;
    jobject config = (*env)->CallObjectMethod(env, resources, config_method);
    if (rune_java_failed(env) || !config) goto done;
    jclass config_type = (*env)->GetObjectClass(env, config);
    if (rune_java_failed(env) || !config_type) goto done;
    jfieldID field = (*env)->GetFieldID(env, config_type, "fontScale", "F");
    if (rune_java_failed(env) || !field) goto done;
    jfloat value = (*env)->GetFloatField(env, config, field);
    if (!rune_java_failed(env) && isfinite(value) && value > 0) scale = value;
done:
    rune_java_exit(host->vm, env, attached);
    return scale;
}
#endif
