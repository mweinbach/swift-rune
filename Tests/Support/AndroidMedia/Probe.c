#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <jni.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <stdio.h>
#include <time.h>
#include <uchar.h>
#include "RuneAndroidMedia.h"

static _Atomic int wakes, closes;

static void event(uint64_t id) { assert(id == 99); ++wakes; }
static void finish(uint64_t id) { assert(id == 12 || id == 13); ++closes; }
static int64_t length(uint64_t id) { return id == 12 ? 5 : -1; }
static int32_t read_stream(uint64_t id, int64_t offset, uint8_t *bytes, int32_t count) {
    assert(id == 12);
    if (offset == 5) return -1;
    assert(offset == 1 && count == 6);
    for (int i = 0; i < 4; ++i) bytes[i] = (uint8_t)(4 - i);
    return 4;
}

static void assert_frame(RuneAndroidMediaFrame f, int64_t pts) {
    assert(f.width == 4 && f.height == 2 && f.rotation == 90 && f.pts == pts);
    assert(f.standard == 6 && f.transfer == 7 && f.range == 1);
    assert(f.y.count == 9 && f.y.row_stride == 5 && f.y.bytes[8] == 8);
    assert(f.u.pixel_stride == 2 && f.v.pixel_stride == 2 && f.u.row_stride == 5);
    free(f.y.bytes);
    free(f.u.bytes);
    free(f.v.bytes);
}

static void await_event(void *session, int64_t pts, int ended) {
    RuneAndroidMediaStatus status;
    RuneAndroidMediaError error = {0};
    RuneAndroidMediaFrame frame;
    for (int i = 0; i < 5000; ++i) {
        assert(rune_android_media_status(session, &status, &error));
        assert(!(status.flags & 16));
        if (ended) {
            if (status.flags & 2) {
                assert(status.position == status.duration);
                return;
            }
        } else {
            int result = rune_android_media_frame(session, &frame, &error);
            assert(result >= 0);
            if (result == 1) {
                assert_frame(frame, pts);
                return;
            }
        }
        nanosleep(&(struct timespec){0, 1000000}, NULL);
    }
    assert(!"decoder timed out");
}

JNIEXPORT void JNICALL Java_Probe_drive(JNIEnv *env, jclass cls, jobject context) {
    (void)cls;
    JavaVM *vm = NULL;
    assert((*env)->GetJavaVM(env, &vm) == JNI_OK);
    RuneAndroidMediaCallbacks callbacks = {event, length, read_stream, finish};
    assert(rune_android_media_init(vm, context, callbacks));
    assert(rune_android_media_init(vm, context, callbacks));
    RuneAndroidMediaError error = {0};
    RuneAndroidMediaStatus status;
    const char16_t strings[] = u"https://example.invalid/🌍X-Runeclé\0🦊";
    const int32_t sizes[] = {26, 6, 6};
    RuneAndroidMediaSource web = {1, 1, 0, strings, sizes, 38};
    assert(sizeof(strings) == (size_t)(web.units + 1) * 2);
    if (!rune_android_media_probe(web, 1, &status, &error)) {
        for (int i = 0; i < error.length; ++i) putc(error.message[i], stderr);
        abort();
    }
    assert(status.flags == 1 && status.duration == 200000 && status.rotation == 90);
    assert(status.fps_bits == 0x41200000 && status.width == 4 && status.height == 2);
    web.units--;
    assert(!rune_android_media_probe(web, 1, &status, &error));

    int32_t size = 0;
    RuneAndroidMediaSource stream = {2, 0, 12, NULL, &size, 0};
    assert(rune_android_media_probe(stream, 1, &status, &error));
    assert(closes == 1);
    RuneAndroidMediaFrame frame;
    assert(rune_android_media_still(stream, 75000, &frame, &error) == 1);
    assert_frame(frame, 100000);
    jclass image = (*env)->FindClass(env, "android/media/Image");
    assert(image);
    jfieldID stride = (*env)->GetStaticFieldID(env, image, "testStride", "I");
    assert(stride);
    (*env)->SetStaticIntField(env, image, stride, 3);
    assert(rune_android_media_still(stream, 0, &frame, &error) == -1);
    (*env)->SetStaticIntField(env, image, stride, 5);
    stream.stream = 13;
    assert(!rune_android_media_probe(stream, 1, &status, &error));
    assert(error.length > 3 && error.message[error.length - 1] == 0xdf0d);
    assert(!(*env)->ExceptionCheck(env) && closes == 4);
    stream.stream = 12;

    void *session = rune_android_media_open(stream, 1, 0, 1, 99, &error);
    assert(session);
    await_event(session, 0, 0);
    rune_android_media_pause(session);
    rune_android_media_muted(session, 1);
    rune_android_media_volume(session, 0.4f);
    rune_android_media_seek(session, 75000, 1);
    await_event(session, 100000, 0);
    rune_android_media_rate(session, 1);
    await_event(session, 0, 1);
    rune_android_media_restart(session, 2);
    await_event(session, 0, 1);
    rune_android_media_close(session);
    assert(!(*env)->ExceptionCheck(env) && closes == 5 && wakes >= 6);
}
