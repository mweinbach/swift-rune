#ifndef RUNE_ANDROID_JAVA_H
#define RUNE_ANDROID_JAVA_H
#include <jni.h>
#include <stdint.h>

// JNI helpers shared by app-level Android services. Every worker call
// owns a local-reference frame and detaches only if it joined the VM.
static inline int rune_java_failed(JNIEnv *env) {
    if (!(*env)->ExceptionCheck(env)) return 0;
    (*env)->ExceptionClear(env);
    return 1;
}

static inline JNIEnv *rune_java_enter(JavaVM *vm, int *attached) {
    if (!vm) return NULL;
    JNIEnv *env = NULL;
    *attached = 0;
    jint status = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
    if (status == JNI_EDETACHED) {
        if ((*vm)->AttachCurrentThread(vm, (void *)&env, NULL) != JNI_OK) return NULL;
        *attached = 1;
    } else if (status != JNI_OK) return NULL;
    if ((*env)->PushLocalFrame(env, 32) == JNI_OK) return env;
    rune_java_failed(env);
    if (*attached) (*vm)->DetachCurrentThread(vm);
    return NULL;
}

static inline void rune_java_exit(JavaVM *vm, JNIEnv *env, int attached) {
    (*env)->PopLocalFrame(env, NULL);
    if (attached) (*vm)->DetachCurrentThread(vm);
}

static inline jclass rune_java_class(JNIEnv *env, jobject context, const char *name) {
    jclass cls = (*env)->GetObjectClass(env, context);
    if (rune_java_failed(env) || !cls) return NULL;
    jmethodID getter = (*env)->GetMethodID(env, cls, "getClassLoader", "()Ljava/lang/ClassLoader;");
    if (rune_java_failed(env) || !getter) return NULL;
    jobject loader = (*env)->CallObjectMethod(env, context, getter);
    if (rune_java_failed(env) || !loader) return NULL;
    jclass type = (*env)->GetObjectClass(env, loader);
    if (rune_java_failed(env) || !type) return NULL;
    jmethodID load = (*env)->GetMethodID(env, type, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
    if (rune_java_failed(env) || !load) return NULL;
    jstring string = (*env)->NewStringUTF(env, name);
    if (rune_java_failed(env) || !string) return NULL;
    jclass result = (*env)->CallObjectMethod(env, loader, load, string);
    return rune_java_failed(env) ? NULL : result;
}

static inline jbyteArray rune_java_bytes(JNIEnv *env, const void *data, int32_t count) {
    if (count < 0 || (count && !data)) return NULL;
    jbyteArray bytes = (*env)->NewByteArray(env, count);
    if (rune_java_failed(env) || !bytes) return NULL;
    if (count) (*env)->SetByteArrayRegion(env, bytes, 0, count, (const jbyte *)data);
    return rune_java_failed(env) ? NULL : bytes;
}
#endif
