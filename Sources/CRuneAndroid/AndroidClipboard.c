#if defined(__ANDROID__)
#include "RuneAndroidClipboard.h"
#include "AndroidJava.h"

#include <pthread.h>
#include <stdlib.h>

typedef struct {
    JavaVM *vm;
    jclass type;
    jmethodID revision, clear, write, read;
} ClipboardMethods;

// One application class loader and one clipboard listener per process.
// Swift subscriptions can outlive any individual Android page or surface.
static ClipboardMethods methods;
static pthread_mutex_t guard = PTHREAD_MUTEX_INITIALIZER;
static uint64_t watch_token;
static RuneAndroidClipboardListener watch_listener;

static ClipboardMethods current(void) {
    pthread_mutex_lock(&guard);
    ClipboardMethods result = methods;
    pthread_mutex_unlock(&guard);
    return result;
}

static void JNICALL changed(JNIEnv *env, jclass cls, jlong revision) {
    (void)env;
    (void)cls;
    pthread_mutex_lock(&guard);
    uint64_t token = watch_token;
    RuneAndroidClipboardListener listener = watch_listener;
    pthread_mutex_unlock(&guard);
    if (listener && revision >= 0) listener(token, (uint64_t)revision);
}

void rune_android_clipboard_watch(uint64_t token, RuneAndroidClipboardListener listener) {
    pthread_mutex_lock(&guard);
    watch_token = token;
    watch_listener = listener;
    pthread_mutex_unlock(&guard);
}

void rune_android_clipboard_unwatch(uint64_t token) {
    pthread_mutex_lock(&guard);
    if (watch_token == token) watch_listener = NULL;
    pthread_mutex_unlock(&guard);
}

int32_t rune_android_clipboard_init(void *java_vm, void *context) {
    if (!java_vm || !context) return 0;
    if (current().vm == java_vm) return 1;
    int attached = 0, ok = 0;
    ClipboardMethods next = { .vm = java_vm };
    JNIEnv *env = rune_java_enter(next.vm, &attached);
    if (!env) return 0;
    jclass cls = rune_java_class(env, context, "dev.rune.RuneClipboard");
    if (!cls) goto done;
    jmethodID install = (*env)->GetStaticMethodID(env, cls, "install", "(Ljava/lang/Object;)Z");
    if (rune_java_failed(env) || !install) goto done;
    next.revision = (*env)->GetStaticMethodID(env, cls, "revision", "()J");
    if (rune_java_failed(env) || !next.revision) goto done;
    next.clear = (*env)->GetStaticMethodID(env, cls, "clear", "(J)J");
    if (rune_java_failed(env) || !next.clear) goto done;
    next.write = (*env)->GetStaticMethodID(env, cls, "write", "([B[B[BZ)J");
    if (rune_java_failed(env) || !next.write) goto done;
    next.read = (*env)->GetStaticMethodID(env, cls, "read", "(I)[[B");
    if (rune_java_failed(env) || !next.read) goto done;
    JNINativeMethod callback = { "changed", "(J)V", (void *)changed };
    jint status = (*env)->RegisterNatives(env, cls, &callback, 1);
    if (rune_java_failed(env) || status != JNI_OK) goto done;
    jboolean installed = (*env)->CallStaticBooleanMethod(env, cls, install, (jobject)context);
    if (rune_java_failed(env) || !installed) goto done;
    next.type = (*env)->NewGlobalRef(env, cls);
    if (rune_java_failed(env) || !next.type) goto done;
    pthread_mutex_lock(&guard);
    if (!methods.vm) {
        methods = next;
        next.type = NULL;
    }
    ok = methods.vm == java_vm;
    pthread_mutex_unlock(&guard);
    if (next.type) (*env)->DeleteGlobalRef(env, next.type);
done:
    rune_java_exit(next.vm, env, attached);
    return ok;
}

int64_t rune_android_clipboard_revision(void) {
    ClipboardMethods m = current();
    int attached;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return -1;
    jlong result = (*env)->CallStaticLongMethod(env, m.type, m.revision);
    if (rune_java_failed(env)) result = -1;
    rune_java_exit(m.vm, env, attached);
    return result;
}

int64_t rune_android_clipboard_clear(int64_t expected) {
    ClipboardMethods m = current();
    int attached;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return -1;
    jlong result = (*env)->CallStaticLongMethod(env, m.type, m.clear, (jlong)expected);
    if (rune_java_failed(env)) result = -1;
    rune_java_exit(m.vm, env, attached);
    return result;
}

int64_t rune_android_clipboard_write(int32_t kind, const uint8_t *text, int32_t text_length,
                                     const uint8_t *payload, int32_t payload_length) {
    if (kind < RUNE_ANDROID_CLIP_TEXT || kind > RUNE_ANDROID_CLIP_IMAGE) return -1;
    ClipboardMethods m = current();
    int attached;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return -1;
    jlong result = -1;
    jbyteArray plain = NULL, rich = NULL;
    if (kind != RUNE_ANDROID_CLIP_IMAGE && !(plain = rune_java_bytes(env, text, text_length))) goto done;
    if (kind >= RUNE_ANDROID_CLIP_HTML && !(rich = rune_java_bytes(env, payload, payload_length))) goto done;
    result = (*env)->CallStaticLongMethod(env, m.type, m.write, plain,
        kind == RUNE_ANDROID_CLIP_HTML ? rich : NULL,
        kind == RUNE_ANDROID_CLIP_IMAGE ? rich : NULL,
        kind == RUNE_ANDROID_CLIP_SECRET ? JNI_TRUE : JNI_FALSE);
    if (rune_java_failed(env)) result = -1;
done:
    rune_java_exit(m.vm, env, attached);
    return result;
}

void rune_android_clipboard_release(RuneAndroidClipboardSnapshot *snapshot) {
    if (!snapshot) return;
    free(snapshot->text.bytes);
    free(snapshot->html.bytes);
    free(snapshot->png.bytes);
    *snapshot = (RuneAndroidClipboardSnapshot){0};
}

static int read_field(JNIEnv *env, jobjectArray values, int index, RuneAndroidClipboardBytes *field) {
    jbyteArray bytes = (*env)->GetObjectArrayElement(env, values, index);
    if (rune_java_failed(env)) return 0;
    if (!bytes) return 1;
    jsize count = (*env)->GetArrayLength(env, bytes);
    if (rune_java_failed(env) || count < 0) return 0;
    field->count = count;
    field->bytes = malloc(count ? (size_t)count : 1);
    if (!field->bytes) return 0;
    if (count) (*env)->GetByteArrayRegion(env, bytes, 0, count, (jbyte *)field->bytes);
    return !rune_java_failed(env);
}

int32_t rune_android_clipboard_read(int32_t mode, RuneAndroidClipboardSnapshot *out) {
    if (!out) return 0;
    *out = (RuneAndroidClipboardSnapshot){0};
    ClipboardMethods m = current();
    int attached, ok = 0;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return 0;
    jobjectArray values = (*env)->CallStaticObjectMethod(env, m.type, m.read, (jint)mode);
    if (rune_java_failed(env) || !values) goto done;
    jsize count = (*env)->GetArrayLength(env, values);
    if (rune_java_failed(env) || count != 4) goto done;
    if (!read_field(env, values, 0, &out->text) || !read_field(env, values, 1, &out->html) ||
        !read_field(env, values, 2, &out->png)) goto done;
    out->concealed = (*env)->GetObjectArrayElement(env, values, 3) != NULL;
    ok = !rune_java_failed(env);
done:
    if (!ok) rune_android_clipboard_release(out);
    rune_java_exit(m.vm, env, attached);
    return ok;
}
#endif
