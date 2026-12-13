#include <android/native_activity.h>
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#include "CRuneAndroid.h"

static jbyteArray bytes(JNIEnv *env, char *path) {
    if (!path) return NULL;
    jsize length = (jsize)strlen(path);
    jbyteArray value = (*env)->NewByteArray(env, length);
    (*env)->SetByteArrayRegion(env, value, 0, length, (const jbyte *)path);
    free(path);
    return value;
}

JNIEXPORT jobjectArray JNICALL Java_Probe_capture(JNIEnv *env, jclass type, jobject context) {
    (void)type;
    ANativeActivity activity = { .env = env, .clazz = context };
    jint status = (*env)->GetJavaVM(env, &activity.vm);
    assert(status == JNI_OK);
    char *files = NULL, *cache = NULL;
    rune_android_app_directories(&activity, &files, &cache);
    assert(!(*env)->ExceptionCheck(env));
    jclass data = (*env)->FindClass(env, "[B");
    jobjectArray result = (*env)->NewObjectArray(env, 2, data, NULL);
    (*env)->SetObjectArrayElement(env, result, 0, bytes(env, files));
    (*env)->SetObjectArrayElement(env, result, 1, bytes(env, cache));
    return result;
}
