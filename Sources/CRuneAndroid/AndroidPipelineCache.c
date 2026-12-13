#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include "AndroidJava.h"
#include <android/native_activity.h>
#include <stdlib.h>
#include <string.h>

// A failed getter must leave no exception pending for the other directory.
// Use standard UTF-8 (not JNI modified UTF-8) and reject embedded NULs.
static char *read_directory(JNIEnv *env, jobject instance, jclass context, const char *getter) {
    char *result = NULL;
    jmethodID method = (*env)->GetMethodID(env, context, getter, "()Ljava/io/File;");
    if (rune_java_failed(env) || !method) goto done;
    jobject dir = (*env)->CallObjectMethod(env, instance, method);
    if (rune_java_failed(env) || !dir) goto done;
    jclass file = (*env)->GetObjectClass(env, dir);
    if (rune_java_failed(env) || !file) goto done;
    jmethodID absolute = (*env)->GetMethodID(env, file, "getAbsolutePath", "()Ljava/lang/String;");
    if (rune_java_failed(env) || !absolute) goto done;
    jstring path = (*env)->CallObjectMethod(env, dir, absolute);
    if (rune_java_failed(env) || !path) goto done;
    jclass string = (*env)->GetObjectClass(env, path);
    if (rune_java_failed(env) || !string) goto done;
    jmethodID utf8 = (*env)->GetMethodID(env, string, "getBytes", "(Ljava/lang/String;)[B");
    if (rune_java_failed(env) || !utf8) goto done;
    jstring charset = (*env)->NewStringUTF(env, "UTF-8");
    if (rune_java_failed(env) || !charset) goto done;
    jbyteArray data = (*env)->CallObjectMethod(env, path, utf8, charset);
    if (rune_java_failed(env) || !data) goto done;
    jsize length = (*env)->GetArrayLength(env, data);
    if (rune_java_failed(env) || length <= 0) goto done;
    result = malloc((size_t)length + 1);
    if (result) {
        (*env)->GetByteArrayRegion(env, data, 0, length, (jbyte *)result);
        if (rune_java_failed(env) || result[0] != '/' || memchr(result, 0, (size_t)length)) {
            free(result);
            result = NULL;
        } else {
            result[length] = 0;
        }
    }
done:
    return result;
}

// NativeActivity and the SurfaceView shim both carry a Context in clazz.
// No JNI-local references escape the frame or reach prewarm workers.
void rune_android_app_directories(void *activity, char **files, char **cache) {
    if (files) *files = NULL;
    if (cache) *cache = NULL;
    ANativeActivity *host = activity;
    if (!host || !host->vm || !host->clazz || (!files && !cache)) return;
    int attached = 0;
    JNIEnv *env = rune_java_enter(host->vm, &attached);
    if (!env) return;
    jclass context = (*env)->GetObjectClass(env, host->clazz);
    if (!rune_java_failed(env) && context) {
        if (files) *files = read_directory(env, host->clazz, context, "getFilesDir");
        if (cache) *cache = read_directory(env, host->clazz, context, "getCacheDir");
    }
    rune_java_exit(host->vm, env, attached);
}

char *rune_android_cache_directory(void *activity) {
    char *cache;
    rune_android_app_directories(activity, NULL, &cache);
    return cache;
}
#endif
