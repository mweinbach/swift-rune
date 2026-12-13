#if defined(__ANDROID__)
#include "RuneAndroidMedia.h"
#include "AndroidJava.h"

#include <android/native_activity.h>
#include <limits.h>
#include <pthread.h>
#include <stdlib.h>

// A class-loader lookup is only valid from a host callback. Hold the class
// for the lifetime of the application, never the activity or surface.
typedef struct {
    JavaVM *vm;
    jclass type;
    jmethodID open, probe, still, status, error, frame;
    jmethodID rate, volume, muted, seek, restart, pause, close;
    RuneAndroidMediaCallbacks callbacks;
} Media;

static pthread_mutex_t media_lock = PTHREAD_MUTEX_INITIALIZER;
static Media media;

static Media current(void) {
    pthread_mutex_lock(&media_lock);
    Media copy = media;
    pthread_mutex_unlock(&media_lock);
    return copy;
}

static void JNICALL wake(JNIEnv *env, jclass type, jlong id) {
    (void)env;
    (void)type;
    RuneAndroidMediaCallbacks callbacks = current().callbacks;
    if (callbacks.wake && id) callbacks.wake((uint64_t)id);
}

static jlong JNICALL stream_size(JNIEnv *env, jclass type, jlong id) {
    (void)env;
    (void)type;
    RuneAndroidMediaCallbacks callbacks = current().callbacks;
    return callbacks.length && id ? callbacks.length((uint64_t)id) : -1;
}

static jint JNICALL stream_read(JNIEnv *env, jclass type, jlong id, jlong position,
                                jbyteArray dst, jint start, jint size) {
    (void)type;
    RuneAndroidMediaCallbacks callbacks = current().callbacks;
    if (!callbacks.read || !id || !dst || position < 0 || start < 0 || size < 0) return -2;
    jsize len = (*env)->GetArrayLength(env, dst);
    if (rune_java_failed(env) || start > len || size > len - start) return -2;
    if (!size) return 0;
    if (size > (1 << 20)) size = 1 << 20;
    // Do not pin a Java array across a potentially blocking Swift read.
    uint8_t *bytes = malloc((size_t)size);
    if (!bytes) return -2;
    int32_t count = callbacks.read((uint64_t)id, position, bytes, size);
    if (count > size) count = -2;
    if (count > 0) (*env)->SetByteArrayRegion(env, dst, start, count, (const jbyte *)bytes);
    free(bytes);
    return count;
}

static void JNICALL stream_close(JNIEnv *env, jclass type, jlong id) {
    (void)env;
    (void)type;
    RuneAndroidMediaCallbacks callbacks = current().callbacks;
    if (callbacks.close && id) callbacks.close((uint64_t)id);
}

int32_t rune_android_media_prepare(void *activity, RuneAndroidMediaCallbacks callbacks) {
    ANativeActivity *host = activity;
    return host ? rune_android_media_init(host->vm, host->clazz, callbacks) : 0;
}

#define SOURCE "(ILjava/lang/String;[Ljava/lang/String;[Ljava/lang/String;J"
int32_t rune_android_media_init(void *vm, void *context, RuneAndroidMediaCallbacks callbacks) {
    if (!vm || !context || !callbacks.wake || !callbacks.length || !callbacks.read || !callbacks.close) return 0;
    if (current().vm == vm) return 1;
    int attached = 0, ok = 0;
    Media next = { .vm = vm, .callbacks = callbacks };
    JNIEnv *env = rune_java_enter(next.vm, &attached);
    if (!env) return 0;
    jclass cls = rune_java_class(env, context, "dev.rune.RuneMediaPlayer");
    if (!cls) goto done;
    JNINativeMethod methods[] = {
        {"nativeOnEvent", "(J)V", (void *)wake},
        {"nativeStreamSize", "(J)J", (void *)stream_size},
        {"nativeStreamRead", "(JJ[BII)I", (void *)stream_read},
        {"nativeStreamClose", "(J)V", (void *)stream_close}
    };
    if ((*env)->RegisterNatives(env, cls, methods, 4) != JNI_OK) goto done;
    jmethodID install = (*env)->GetStaticMethodID(env, cls, "install", "(Landroid/content/Context;)V");
    if (rune_java_failed(env) || !install) goto done;
#define METHOD(lookup, name, selector, signature) \
    next.name = (*env)->lookup(env, cls, selector, signature); \
    if (rune_java_failed(env) || !next.name) goto done
    METHOD(GetStaticMethodID, open, "open", SOURCE "ZZFJ)Ldev/rune/RuneMediaPlayer;");
    METHOD(GetStaticMethodID, probe, "probeMetadata", SOURCE "Z)[J");
    METHOD(GetStaticMethodID, still, "decodeStill", SOURCE "J)[Ljava/lang/Object;");
    METHOD(GetMethodID, status, "getStatusLongs", "()[J");
    METHOD(GetMethodID, error, "getError", "()Ljava/lang/String;");
    METHOD(GetMethodID, frame, "takeFrame", "()[Ljava/lang/Object;");
    METHOD(GetMethodID, rate, "setRate", "(F)V");
    METHOD(GetMethodID, volume, "setVolume", "(F)V");
    METHOD(GetMethodID, muted, "setMuted", "(Z)V");
    METHOD(GetMethodID, seek, "seekTo", "(JZ)V");
    METHOD(GetMethodID, restart, "restart", "(F)V");
    METHOD(GetMethodID, pause, "pauseForBackground", "()V");
    METHOD(GetMethodID, close, "close", "()V");
#undef METHOD
    (*env)->CallStaticVoidMethod(env, cls, install, (jobject)context);
    if (rune_java_failed(env)) goto done;
    next.type = (*env)->NewGlobalRef(env, cls);
    if (rune_java_failed(env) || !next.type) goto done;
    pthread_mutex_lock(&media_lock);
    int already_loaded = media.vm != NULL;
    if (!already_loaded) media = next;
    ok = media.vm == vm;
    pthread_mutex_unlock(&media_lock);
    if (already_loaded) (*env)->DeleteGlobalRef(env, next.type);
done:
    rune_java_failed(env);
    rune_java_exit(next.vm, env, attached);
    return ok;
}
#undef SOURCE

static void message(JNIEnv *env, RuneAndroidMediaError *error, jstring text) {
    if (!error || !text) return;
    jsize length = (*env)->GetStringLength(env, text);
    if (rune_java_failed(env)) return;
    if (length > 512) length = 512;
    (*env)->GetStringRegion(env, text, 0, length, error->message);
    if (!rune_java_failed(env)) error->length = length;
}

static int failed(JNIEnv *env, RuneAndroidMediaError *error) {
    if (!(*env)->ExceptionCheck(env)) return 0;
    jthrowable exception = (*env)->ExceptionOccurred(env);
    (*env)->ExceptionClear(env);
    if (exception && error) {
        jclass cls = (*env)->GetObjectClass(env, exception);
        if (rune_java_failed(env) || !cls) return 1;
        jmethodID describe = (*env)->GetMethodID(env, cls, "toString", "()Ljava/lang/String;");
        if (rune_java_failed(env) || !describe) return 1;
        jstring text = (*env)->CallObjectMethod(env, exception, describe);
        if (!rune_java_failed(env)) message(env, error, text);
    }
    return 1;
}

static int source_args(JNIEnv *env, RuneAndroidMediaSource src, jvalue args[9]) {
    if (src.count < 0 || src.count > (INT32_MAX - 1) / 2 || src.units < 0 ||
        !src.lengths || (!src.strings && src.units)) return 0;
    jclass string = (*env)->FindClass(env, "java/lang/String");
    if (rune_java_failed(env) || !string) return 0;
    args[0].i = src.kind;
    args[2].l = (*env)->NewObjectArray(env, src.count, string, NULL);
    if (rune_java_failed(env) || !args[2].l) return 0;
    args[3].l = (*env)->NewObjectArray(env, src.count, string, NULL);
    if (rune_java_failed(env) || !args[3].l) return 0;
    args[4].j = (jlong)src.stream;
    int32_t offset = 0;
    for (int32_t i = 0; i < src.count * 2 + 1; i++) {
        int32_t n = src.lengths[i];
        if (n < 0 || n > src.units - offset) return 0;
        static const jchar empty = 0;
        jstring value = (*env)->NewString(env, n ? src.strings + offset : &empty, n);
        if (rune_java_failed(env) || !value) return 0;
        if (i == 0) args[1].l = value;
        else {
            (*env)->SetObjectArrayElement(env, args[2 + (i - 1) % 2].l, (i - 1) / 2, value);
            (*env)->DeleteLocalRef(env, value);
            if (rune_java_failed(env)) return 0;
        }
        offset += n;
    }
    return offset == src.units;
}

static int read_status(JNIEnv *env, jlongArray packet, RuneAndroidMediaStatus *out) {
    if (!packet || !out) return 0;
    jsize n = (*env)->GetArrayLength(env, packet);
    if (rune_java_failed(env) || n < 7) return 0;
    jlong values[7];
    (*env)->GetLongArrayRegion(env, packet, 0, 7, values);
    if (rune_java_failed(env)) return 0;
    *out = (RuneAndroidMediaStatus){values[0], values[1], values[2], values[3], values[4], values[5], values[6]};
    return 1;
}

static int read_frame(JNIEnv *env, jobjectArray packet, RuneAndroidMediaFrame *out) {
    if (!packet) return 0;
    if (!out) return -1;
    jsize n = (*env)->GetArrayLength(env, packet);
    if (rune_java_failed(env) || n < 4) return -1;
    jclass longs = (*env)->FindClass(env, "[J");
    if (rune_java_failed(env) || !longs) return -1;
    jclass bytes = (*env)->FindClass(env, "[B");
    if (rune_java_failed(env) || !bytes) return -1;
    jlongArray meta = (*env)->GetObjectArrayElement(env, packet, 0);
    if (rune_java_failed(env) || !meta || !(*env)->IsInstanceOf(env, meta, longs)) return -1;
    n = (*env)->GetArrayLength(env, meta);
    if (rune_java_failed(env) || n < 12) return -1;
    jlong m[12];
    (*env)->GetLongArrayRegion(env, meta, 0, 12, m);
    if (rune_java_failed(env) || m[0] <= 0 || m[1] <= 0 ||
        m[0] > 16384 || m[1] > 16384 || m[0] * m[1] > 33554432) return -1;
    for (int i = 2; i < 12; ++i) {
        if (i != 3 && (m[i] < INT32_MIN || m[i] > INT32_MAX)) return -1;
    }
    RuneAndroidMediaFrame frame = {
        .width = (uint32_t)m[0], .height = (uint32_t)m[1], .rotation = (int32_t)m[2], .pts = m[3],
        .standard = (int32_t)m[4], .range = (int32_t)m[5], .transfer = (int32_t)m[6]
    };
    RuneAndroidMediaPlane *planes[] = {&frame.y, &frame.u, &frame.v};
    jbyteArray refs[3];
    for (int i = 0; i < 3; i++) {
        refs[i] = (*env)->GetObjectArrayElement(env, packet, i + 1);
        if (rune_java_failed(env) || !refs[i] || !(*env)->IsInstanceOf(env, refs[i], bytes)) return -1;
        jsize len = (*env)->GetArrayLength(env, refs[i]);
        if (rune_java_failed(env) || len <= 0 || len > 67108864) return -1;
        int64_t x = i ? (m[0] + 1) / 2 : m[0], y = i ? (m[1] + 1) / 2 : m[1];
        int64_t sy = m[i ? i * 2 + 6 : 7], sx = i ? m[i * 2 + 7] : 1;
        if (sy <= 0 || sx <= 0) return -1;
        int64_t last = (x - 1) * sx + 1;
        if (last > sy || (y - 1) * sy + last > len) return -1;
        *planes[i] = (RuneAndroidMediaPlane){NULL, len, (int32_t)sy, (int32_t)sx};
    }
    for (int i = 0; i < 3; i++) {
        RuneAndroidMediaPlane *p = planes[i];
        p->bytes = malloc((size_t)p->count);
        if (!p->bytes) goto fail;
        (*env)->GetByteArrayRegion(env, refs[i], 0, p->count, (jbyte *)p->bytes);
        if (rune_java_failed(env)) goto fail;
    }
    *out = frame;
    return 1;
fail:
    for (int i = 0; i < 3; i++) free(planes[i]->bytes);
    return -1;
}

void *rune_android_media_open(RuneAndroidMediaSource source, int32_t video, int32_t muted,
                              float volume, uint64_t wake_id, RuneAndroidMediaError *error) {
    Media m = current();
    int attached = 0;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return NULL;
    jobject session = NULL;
    jvalue args[9] = {0};
    if (source_args(env, source, args)) {
        args[5].z = video != 0;
        args[6].z = muted != 0;
        args[7].f = volume;
        args[8].j = (jlong)wake_id;
        jobject local = (*env)->CallStaticObjectMethodA(env, m.type, m.open, args);
        if (!failed(env, error) && local) {
            session = (*env)->NewGlobalRef(env, local);
            if (failed(env, error) || !session) {
                (*env)->CallVoidMethod(env, local, m.close);
                rune_java_failed(env);
                session = NULL;
            }
        }
    }
    rune_java_exit(m.vm, env, attached);
    return session;
}

int32_t rune_android_media_probe(RuneAndroidMediaSource source, int32_t video,
                                 RuneAndroidMediaStatus *status, RuneAndroidMediaError *error) {
    Media m = current();
    int attached = 0, ok = 0;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return 0;
    jvalue args[9] = {0};
    if (source_args(env, source, args)) {
        args[5].z = video != 0;
        jlongArray packet = (*env)->CallStaticObjectMethodA(env, m.type, m.probe, args);
        if (!failed(env, error)) ok = read_status(env, packet, status);
    }
    rune_java_exit(m.vm, env, attached);
    return ok;
}

int32_t rune_android_media_still(RuneAndroidMediaSource source, int64_t at_us,
                                 RuneAndroidMediaFrame *frame, RuneAndroidMediaError *error) {
    Media m = current();
    int attached = 0, result = -1;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return -1;
    jvalue args[9] = {0};
    if (source_args(env, source, args)) {
        args[5].j = (jlong)at_us;
        jobjectArray packet = (*env)->CallStaticObjectMethodA(env, m.type, m.still, args);
        if (!failed(env, error)) result = read_frame(env, packet, frame);
    }
    rune_java_exit(m.vm, env, attached);
    return result;
}

int32_t rune_android_media_status(void *session, RuneAndroidMediaStatus *status, RuneAndroidMediaError *error) {
    if (!session) return 0;
    Media m = current();
    int attached = 0;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return 0;
    jlongArray packet = (*env)->CallObjectMethod(env, session, m.status);
    int ok = !failed(env, error) && read_status(env, packet, status);
    if (ok && (status->flags & 16)) {
        jstring text = (*env)->CallObjectMethod(env, session, m.error);
        if (!failed(env, error)) message(env, error, text);
    }
    rune_java_exit(m.vm, env, attached);
    return ok;
}

int32_t rune_android_media_frame(void *session, RuneAndroidMediaFrame *frame, RuneAndroidMediaError *error) {
    if (!session) return -1;
    Media m = current();
    int attached = 0;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return -1;
    jobjectArray packet = (*env)->CallObjectMethod(env, session, m.frame);
    int result = failed(env, error) ? -1 : read_frame(env, packet, frame);
    rune_java_exit(m.vm, env, attached);
    return result;
}

static void command(void *session, Media m, jmethodID method, jvalue *args) {
    if (!session) return;
    int attached = 0;
    JNIEnv *env = rune_java_enter(m.vm, &attached);
    if (!env) return;
    (*env)->CallVoidMethodA(env, session, method, args);
    rune_java_failed(env);
    if (method == m.close) (*env)->DeleteGlobalRef(env, session);
    rune_java_exit(m.vm, env, attached);
}

void rune_android_media_rate(void *session, float rate) {
    Media m = current();
    command(session, m, m.rate, &(jvalue){.f = rate});
}

void rune_android_media_volume(void *session, float volume) {
    Media m = current();
    command(session, m, m.volume, &(jvalue){.f = volume});
}

void rune_android_media_muted(void *session, int32_t muted) {
    Media m = current();
    command(session, m, m.muted, &(jvalue){.z = muted != 0});
}

void rune_android_media_seek(void *session, int64_t at_us, int32_t exact) {
    Media m = current();
    jvalue args[] = {{.j = (jlong)at_us}, {.z = exact != 0}};
    command(session, m, m.seek, args);
}

void rune_android_media_restart(void *session, float rate) {
    Media m = current();
    command(session, m, m.restart, &(jvalue){.f = rate});
}

void rune_android_media_pause(void *session) {
    Media m = current();
    command(session, m, m.pause, NULL);
}

void rune_android_media_close(void *session) {
    Media m = current();
    command(session, m, m.close, NULL);
}
#endif
