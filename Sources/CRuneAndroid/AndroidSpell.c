#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include "AndroidJava.h"
#include <pthread.h>

static pthread_mutex_t spell_lock = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *spell_vm;
static jclass spell_class;
static jmethodID spell_check;
static RuneAndroidSpellDelivery spell_delivery;

// Bound callback arrays before pinning. Swift copies both arrays before
// publishing the result and never retains a JNI reference.
static void JNICALL spell_answer(JNIEnv *env, jclass host, jlong id, jintArray header, jstring text) {
    (void)host;
    pthread_mutex_lock(&spell_lock);
    RuneAndroidSpellDelivery delivery = spell_delivery;
    pthread_mutex_unlock(&spell_lock);
    if (!delivery || id < 0) return;
    if (!id) {
        delivery(0, NULL, 0, NULL, 0);
        return;
    }
    if (!header || !text) { delivery((uint64_t)id, NULL, -1, NULL, 0); return; }
    jsize count = (*env)->GetArrayLength(env, header);
    jsize units = (*env)->GetStringLength(env, text);
    if (rune_java_failed(env) || count < 0 || count > 512 * 8 || units < 0 || units > 1024 * 1024) return;
    jint *fields = count ? (*env)->GetIntArrayElements(env, header, NULL) : NULL;
    if (rune_java_failed(env) || (count && !fields)) return;
    const jchar *chars = units ? (*env)->GetStringChars(env, text, NULL) : NULL;
    if (!rune_java_failed(env) && (chars || !units))
        delivery((uint64_t)id, fields, count, chars, units);
    if (chars) (*env)->ReleaseStringChars(env, text, chars);
    if (fields) (*env)->ReleaseIntArrayElements(env, header, fields, JNI_ABORT);
}

void rune_android_spell_init(void *vm, void *context) {
    if (!vm || !context) return;
    pthread_mutex_lock(&spell_lock);
    int ready = spell_class != NULL;
    pthread_mutex_unlock(&spell_lock);
    if (ready) return;
    int attached = 0;
    JNIEnv *env = rune_java_enter(vm, &attached);
    if (!env) return;
    jclass cls = rune_java_class(env, context, "dev.rune.RuneSpellChecker");
    if (cls) {
        jmethodID check = (*env)->GetStaticMethodID(env, cls, "check", "(J[BI)Z");
        if (rune_java_failed(env) || !check) goto done;
        JNINativeMethod callback = {"nativeDeliver", "(J[ILjava/lang/String;)V", (void *)spell_answer};
        int rc = (*env)->RegisterNatives(env, cls, &callback, 1);
        if (rune_java_failed(env) || rc != JNI_OK) goto done;
        pthread_mutex_lock(&spell_lock);
        if (!spell_class) {
            spell_class = (*env)->NewGlobalRef(env, cls);
            spell_check = check;
            spell_vm = vm;
        }
        pthread_mutex_unlock(&spell_lock);
        rune_java_failed(env);
    }
done:
    rune_java_exit(vm, env, attached);
}

int32_t rune_android_spell_check(uint64_t id, const uint8_t *text, int32_t count, int32_t limit,
                                  RuneAndroidSpellDelivery delivery) {
    if (!id || id > INT64_MAX || !text || count <= 0 || !delivery) return 0;
    pthread_mutex_lock(&spell_lock);
    JavaVM *vm = spell_vm;
    jclass cls = spell_class;
    jmethodID check = spell_check;
    spell_delivery = delivery;
    pthread_mutex_unlock(&spell_lock);
    if (!cls || !vm || !check) return 0;
    int attached = 0;
    JNIEnv *env = rune_java_enter(vm, &attached);
    if (!env) return 0;
    jbyteArray data = rune_java_bytes(env, text, count);
    int32_t result = 0;
    if (data) {
        jboolean ok = (*env)->CallStaticBooleanMethod(env, cls, check, (jlong)id, data, (jint)limit);
        result = !rune_java_failed(env) && ok == JNI_TRUE;
    }
    rune_java_exit(vm, env, attached);
    return result;
}
#endif
