#include <jni.h>
#include <assert.h>
#include "CRuneAndroid.h"
#include "AndroidFirstFrame.h"

static void first_frame_policy(void) {
    RuneAndroidFirstFrame state = {0};
    const double expected[] = {0.05, 0.1, 0.2, 0.4, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5};
    for (size_t i = 0; i < sizeof(expected) / sizeof(expected[0]); ++i)
        assert(rune_android_first_retry(&state) == expected[i]);
    assert(rune_android_first_retry(&state) < 0);
    assert(rune_android_first_retry(&state) < 0);
    rune_android_first_success(&state);
    assert(state.presented && state.misses == 0);
    assert(rune_android_first_retry(&state) < 0);
    state.presented = 0;
    assert(rune_android_first_retry(&state) == 0.05);
}

int32_t rune_android_documents_open(const char *uri, const char *mode) {
    (void)uri; (void)mode;
    return -1;
}

JNIEXPORT void JNICALL Java_Probe_drive(JNIEnv *env, jclass klass, jobject view, jint generation) {
    (void)klass;
    first_frame_policy();
    assert(!rune_android_bound_view_generation());
    assert(rune_android_bind_view_bridge(env, view));
    assert(rune_android_bound_view_generation() == (uint64_t)generation);
    // Empty slot one preserves the action code of the last suggestion.
    const uint16_t labels[] = {0xD83C, 0xDF0D, 'f','o','o', 'A','j','o','u','t','e','r'};
    const int32_t lengths[] = {2, 0, 3, 7};
    for (int i = 0; i < 512; ++i) {
        rune_android_set_ime_editor_extended(1, 1, 11, 12, "emailAddress", 0, 2, 3, 4, 5, 1);
        rune_android_update_selection_ui_extended(1, 1, 2, 3, 0, 4, 5, 6, 1, 7, 8, 9,
            0, 10, 11, 18, 20, 21, 22, 23, labels, lengths, 3);
        if (generation == 1) {
            assert(rune_android_apply_view_options(1, 1002, 1) == (i != 0));
            assert(rune_android_open_document_fd("content://files/🌍", "r") == 7);
        }
        assert(rune_android_open_url("https://example.invalid/🌍") == 1);
        assert(rune_android_open_url("reject") == 0);
        assert(!(*env)->ExceptionCheck(env));
    }
    rune_android_unbind_view_bridge(env);
    assert(!rune_android_bound_view_generation());
    assert(rune_android_open_url("reject") == 0);
    assert(!(*env)->ExceptionCheck(env));
}
