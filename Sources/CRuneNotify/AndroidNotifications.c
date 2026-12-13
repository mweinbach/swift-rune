#if defined(__ANDROID__)
#include "RuneNotifyAndroid.h"
#include <jni.h>
#include <pthread.h>

/* NativeActivity owns the VM. A single class reference lasts for this VM's
 * lifetime. Context and Activity lifetime is managed by RuneNotifications. */
static pthread_mutex_t state_lock = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *host_vm;
static jclass notifications;
static jmethodID dispatch;
static RuneNotifyAndroidReceiver receive;

static int failed(JNIEnv *env) {
    if (!(*env)->ExceptionCheck(env)) return 0;
    (*env)->ExceptionClear(env);
    return 1;
}

static JNIEnv *environment(JavaVM *vm, int *attached) {
    if (!vm) return NULL;
    JNIEnv *env = NULL;
    jint status = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
    if (status == JNI_EDETACHED) {
        if ((*vm)->AttachCurrentThread(vm, (void *)&env, NULL) != JNI_OK) return NULL;
        *attached = 1;
    } else if (status != JNI_OK) return NULL;
    if ((*env)->PushLocalFrame(env, 16) == JNI_OK) return env;
    failed(env);
    if (*attached) (*vm)->DetachCurrentThread(vm);
    return NULL;
}

static void finish(JavaVM *vm, JNIEnv *env, int attached) {
    (*env)->PopLocalFrame(env, NULL);
    if (attached) (*vm)->DetachCurrentThread(vm);
}

static jint JNICALL deliver(JNIEnv *env, jclass cls, jint kind, jbyteArray data) {
    (void)cls;
    pthread_mutex_lock(&state_lock);
    RuneNotifyAndroidReceiver callback = receive;
    pthread_mutex_unlock(&state_lock);
    if (!callback) return -1;
    if (!data) return callback(kind, NULL, 0);
    jsize size = (*env)->GetArrayLength(env, data);
    if (failed(env) || size < 0) return 0;
    jbyte *bytes = (*env)->GetByteArrayElements(env, data, NULL);
    if (failed(env) || !bytes) return 0;
    int32_t result = callback(kind, (const uint8_t *)bytes, (size_t)size);
    (*env)->ReleaseByteArrayElements(env, data, bytes, JNI_ABORT);
    return result;
}

void rune_notify_android_bind(RuneNotifyAndroidReceiver receiver) {
    pthread_mutex_lock(&state_lock);
    receive = receiver;
    pthread_mutex_unlock(&state_lock);
}

/* Use the supplied Context's loader. A Swift worker attached to the VM
 * otherwise sees only the boot class path through FindClass. */
static jclass load_class(JNIEnv *env, jobject context) {
    jclass cls = (*env)->GetObjectClass(env, context);
    if (failed(env) || !cls) return NULL;
    jmethodID loader_id = (*env)->GetMethodID(env, cls, "getClassLoader", "()Ljava/lang/ClassLoader;");
    if (failed(env) || !loader_id) return NULL;
    jobject loader = (*env)->CallObjectMethod(env, context, loader_id);
    if (failed(env) || !loader) return NULL;
    jclass type = (*env)->GetObjectClass(env, loader);
    if (failed(env) || !type) return NULL;
    jmethodID load = (*env)->GetMethodID(env, type, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
    if (failed(env) || !load) return NULL;
    jstring name = (*env)->NewStringUTF(env, "dev.rune.RuneNotifications");
    if (failed(env) || !name) return NULL;
    jclass result = (*env)->CallObjectMethod(env, loader, load, name);
    return failed(env) ? NULL : result;
}

int32_t rune_notify_android_init(void *java_vm, void *context) {
    if (!java_vm || !context) return 0;
    JavaVM *vm = java_vm;
    int attached = 0;
    JNIEnv *env = environment(vm, &attached);
    if (!env) return 0;
    int32_t ok = 0;
    jclass cls = load_class(env, context);
    if (cls) {
        jmethodID method = (*env)->GetStaticMethodID(env, cls, "dispatch", "(I[BLjava/lang/Object;)I");
        if (!failed(env) && method) {
            JNINativeMethod callback = {"deliver", "(I[B)I", (void *)deliver};
            jint status = (*env)->RegisterNatives(env, cls, &callback, 1);
            if (!failed(env) && status == JNI_OK) {
                jclass global = (*env)->NewGlobalRef(env, cls);
                if (!failed(env) && global) {
                    pthread_mutex_lock(&state_lock);
                    if (!notifications) {
                        host_vm = vm;
                        notifications = global;
                        dispatch = method;
                        global = NULL;
                    }
                    pthread_mutex_unlock(&state_lock);
                    if (global) (*env)->DeleteGlobalRef(env, global);
                    jint result = (*env)->CallStaticIntMethod(env, cls, method,
                        (jint)RUNE_NOTIFY_ANDROID_ATTACH, NULL, context);
                    if (!failed(env)) ok = result == 1;
                }
            }
        }
    }
    finish(vm, env, attached);
    // A host can subscribe before creating its Activity or recreate it with
    // a different launch intent. Replay preparation once the VM is attached.
    pthread_mutex_lock(&state_lock);
    RuneNotifyAndroidReceiver callback = receive;
    pthread_mutex_unlock(&state_lock);
    if (ok && callback) callback(4, NULL, 0);
    return ok;
}

static jbyteArray media_array(JNIEnv *env, const uint8_t *data, size_t count) {
    if (!data || !count || count > 8u * 1024u * 1024u) return NULL;
    jbyteArray bytes = (*env)->NewByteArray(env, (jsize)count);
    if (failed(env) || !bytes) return NULL;
    (*env)->SetByteArrayRegion(env, bytes, 0, (jsize)count, (const jbyte *)data);
    return failed(env) ? NULL : bytes;
}

static int32_t dispatch_operation(int32_t op, const uint8_t *data, size_t size, void *object,
                                  const uint8_t *avatar, size_t avatar_size, const uint8_t *image,
                                  size_t image_size, RuneNotifyAndroidSummary summary, void *context) {
    if (size > INT32_MAX || (!data && size)) return -1;
    pthread_mutex_lock(&state_lock);
    JavaVM *vm = host_vm;
    jclass cls = notifications;
    jmethodID method = dispatch;
    pthread_mutex_unlock(&state_lock);
    int attached = 0;
    JNIEnv *env = environment(vm, &attached);
    if (!env) return -1;
    jint result = -1;
    jbyteArray bytes = NULL;
    if (size) {
        bytes = (*env)->NewByteArray(env, (jsize)size);
        if (failed(env) || !bytes) goto done;
        (*env)->SetByteArrayRegion(env, bytes, 0, (jsize)size, (const jbyte *)data);
        if (failed(env)) goto done;
    }
    jobjectArray media = NULL;
    if (summary || avatar_size || image_size) {
        jclass byte_array = (*env)->FindClass(env, "[B");
        if (!failed(env) && byte_array) {
            media = (*env)->NewObjectArray(env, summary ? 1 : 2, byte_array, NULL);
            if (failed(env)) media = NULL;
        }
        if (!media && summary) goto done;
        if (media && !summary) {
            jbyteArray a = media_array(env, avatar, avatar_size);
            jbyteArray b = media_array(env, image, image_size);
            if (a) (*env)->SetObjectArrayElement(env, media, 0, a);
            if (failed(env)) goto done;
            if (b) (*env)->SetObjectArrayElement(env, media, 1, b);
            if (failed(env)) goto done;
        }
        object = media;
    }
    result = (*env)->CallStaticIntMethod(env, cls, method, (jint)op, bytes, object);
    if (failed(env)) { result = -1; goto done; }
    if (result == 1 && summary) {
        jbyteArray json = (jbyteArray)(*env)->GetObjectArrayElement(env, media, 0);
        if (failed(env) || !json) { result = 0; goto done; }
        jsize length = (*env)->GetArrayLength(env, json);
        if (failed(env) || length <= 0) { result = 0; goto done; }
        jbyte *list = (*env)->GetByteArrayElements(env, json, NULL);
        if (failed(env) || !list) { result = 0; goto done; }
        summary(context, (const uint8_t *)list, (size_t)length);
        (*env)->ReleaseByteArrayElements(env, json, list, JNI_ABORT);
    }
done:
    finish(vm, env, attached);
    return result;
}

int32_t rune_notify_android_dispatch(int32_t op, const uint8_t *data, size_t size, void *object) {
    return dispatch_operation(op, data, size, object, NULL, 0, NULL, 0, NULL, NULL);
}

int32_t rune_notify_android_post_media(const uint8_t *data, size_t count, const uint8_t *avatar,
                                      size_t avatar_count, const uint8_t *image, size_t image_count) {
    return dispatch_operation(RUNE_NOTIFY_ANDROID_POST, data, count, NULL,
                              avatar, avatar_count, image, image_count, NULL, NULL);
}

int32_t rune_notify_android_list(RuneNotifyAndroidSummary receiver, void *context) {
    if (!receiver) return 0;
    return dispatch_operation(RUNE_NOTIFY_ANDROID_LIST, NULL, 0, NULL, NULL, 0, NULL, 0, receiver, context);
}
#endif
