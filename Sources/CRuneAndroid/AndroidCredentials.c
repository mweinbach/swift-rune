#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include "AndroidJava.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

static pthread_mutex_t store_lock = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *store_vm;
static jclass store_class;
static jmethodID store_perform;

void rune_android_credentials_init(void *vm, void *context) {
    if (!vm || !context) return;
    pthread_mutex_lock(&store_lock);
    int ready = store_class != NULL;
    pthread_mutex_unlock(&store_lock);
    if (ready) return;
    int attached = 0;
    JNIEnv *env = rune_java_enter(vm, &attached);
    if (!env) return;
    jclass cls = rune_java_class(env, context, "dev.rune.RuneCredentials");
    if (cls) {
        jmethodID install = (*env)->GetStaticMethodID(env, cls, "install", "(Ljava/lang/Object;)Z");
        if (rune_java_failed(env) || !install) goto done;
        jmethodID perform = (*env)->GetStaticMethodID(env, cls, "perform",
            "(ILjava/lang/String;Ljava/lang/String;[B[B)[Ljava/lang/Object;");
        if (rune_java_failed(env) || !perform) goto done;
        int ok = (*env)->CallStaticBooleanMethod(env, cls, install, context);
        if (rune_java_failed(env) || !ok) goto done;
        pthread_mutex_lock(&store_lock);
        if (!store_class) {
            store_class = (jclass)(*env)->NewGlobalRef(env, cls);
            store_perform = perform;
            store_vm = vm;
        }
        pthread_mutex_unlock(&store_lock);
        rune_java_failed(env);
    }
done:
    rune_java_exit(vm, env, attached);
}

static void wipe_java_bytes(JNIEnv *env, jbyteArray data) {
    jsize count = (*env)->GetArrayLength(env, data);
    if (rune_java_failed(env)) return;
    const jbyte blank[512] = {0};
    for (jsize i = 0; i < count;) {
        jsize n = count - i < 512 ? count - i : 512;
        (*env)->SetByteArrayRegion(env, data, i, n, blank);
        if (rune_java_failed(env)) return;
        i += n;
    }
}

void rune_android_credential_clear(RuneAndroidCredentialResult *out) {
    if (!out) return;
    if (out->bytes) {
        volatile uint8_t *secret = out->bytes;
        for (int32_t i = 0; i < out->count; ++i) secret[i] = 0;
        free(out->bytes);
    }
    free(out->tag);
    *out = (RuneAndroidCredentialResult){0};
}

int32_t rune_android_credential_request(int32_t op, const char *key, const char *replace_prefix,
                                       const uint8_t *aad, int32_t aad_len,
                                       const uint8_t *secret, int32_t secret_len,
                                       RuneAndroidCredentialResult *out) {
    if (!out || !key || secret_len < 0 || secret_len > 65536 || aad_len < 0) return -1;
    *out = (RuneAndroidCredentialResult){0};
    pthread_mutex_lock(&store_lock);
    JavaVM *vm = store_vm;
    jclass cls = store_class;
    jmethodID perform = store_perform;
    pthread_mutex_unlock(&store_lock);
    if (!vm || !cls || !perform) return 0;
    int attached = 0;
    JNIEnv *env = rune_java_enter(vm, &attached);
    if (!env) return -1;
    int32_t result = -1;
    jbyteArray value = NULL, plaintext = NULL;
    // Key and prefix are ASCII base64url. AAD and secrets stay binary.
    jstring name = (*env)->NewStringUTF(env, key);
    if (rune_java_failed(env) || !name) goto done;
    jstring prefix = replace_prefix ? (*env)->NewStringUTF(env, replace_prefix) : NULL;
    if (rune_java_failed(env) || (replace_prefix && !prefix)) goto done;
    jbyteArray metadata = rune_java_bytes(env, aad, aad_len);
    if (!metadata) goto done;
    value = rune_java_bytes(env, secret, secret_len);
    if (!value) goto done;
    jobjectArray pair = (jobjectArray)(*env)->CallStaticObjectMethod(env, cls, perform, (jint)op,
                                                                    name, prefix, metadata, value);
    if (rune_java_failed(env) || !pair || (*env)->GetArrayLength(env, pair) != 2) goto done;
    jstring status = (jstring)(*env)->GetObjectArrayElement(env, pair, 0);
    if (rune_java_failed(env) || !status) goto done;
    plaintext = (jbyteArray)(*env)->GetObjectArrayElement(env, pair, 1);
    if (rune_java_failed(env)) goto done;
    const char *tag = (*env)->GetStringUTFChars(env, status, NULL);
    if (rune_java_failed(env) || !tag) goto done;
    size_t length = strlen(tag) + 1;
    out->tag = malloc(length);
    if (out->tag) memcpy(out->tag, tag, length);
    (*env)->ReleaseStringUTFChars(env, status, tag);
    if (!out->tag) goto done;
    if (plaintext) {
        jsize n = (*env)->GetArrayLength(env, plaintext);
        if (rune_java_failed(env) || n < 0 || (op == 0 && n > 65536)) goto done;
        out->bytes = malloc(n ? (size_t)n : 1);
        if (!out->bytes) goto done;
        out->count = n;
        if (n) (*env)->GetByteArrayRegion(env, plaintext, 0, n, (jbyte *)out->bytes);
        if (rune_java_failed(env)) goto done;
    }
    result = 1;
done:
    if (value) wipe_java_bytes(env, value);
    if (plaintext && op == 0) wipe_java_bytes(env, plaintext);
    rune_java_exit(vm, env, attached);
    if (result < 0) rune_android_credential_clear(out);
    return result;
}
#endif
