#ifndef CRUNEANDROID_H
#define CRUNEANDROID_H
#include <stdint.h>
#include "RuneAndroidSemantics.h"
#include "RuneAndroidClipboard.h"
#include "RuneAndroidMedia.h"
#include "RuneAndroidPerfHint.h"
#include "RuneAndroidPrewarm.h"

int64_t rune_android_frame_lag_nanos(void);
// The native window is borrowed for the current frame callback only.
// An unchanged frame still schedules work but won't swap or call swapped.
void *rune_android_frame_window(void);
int32_t rune_android_frame_can_skip(void);
void rune_android_frame_unchanged(void);

typedef struct {
    int32_t action;
    int32_t id;
    int32_t mouse;
    int32_t buttons;
    int32_t meta;
    float x, y, hscroll, vscroll;
    int32_t flags, tool_type;
    float pressure, tilt, orientation, major, minor;
    int64_t time_ms;
    float hfactor, vfactor;
} RuneAndroidMotion;

void rune_android_scroll_factors(void *activity, RuneAndroidMotion *motion);

typedef struct {
    // Returns seconds until the next frame, zero for next vsync, negative to sleep.
    double (*frame)(void *, int32_t width, int32_t height, float density, int32_t dark);
    void (*presented)(void *);
    // Query (run == 0) or perform one idle turn. Returns whether more work is owed.
    int32_t (*text_idle)(void *, int32_t run);
    // Query (run == 0) or poll pending GLsyncs on the originating context.
    int32_t (*poll_gpu)(void *, int32_t run);
    void (*release_gpu)(void *, int32_t context_current);
    void (*focus)(void *, int32_t active);
    void (*visible)(void *, int32_t active);
    void (*suspend_input)(void *);
    void (*destroy)(void *);
    void (*motion)(void *, RuneAndroidMotion);
    int32_t (*key)(void *, int32_t action, int32_t keycode, int32_t meta, int32_t repeat, uint32_t character);
    void (*languages_changed)(void *);
} RuneAndroidCallbacks;

// Call on the NativeActivity main thread, from ANativeActivity_onCreate. On success,
// returns a duplicated eventfd owned by the caller for thread-safe wakeups.
#include "RuneAndroidRetention.h"
int32_t rune_android_attach(void *activity, void *state, RuneAndroidCallbacks callbacks);

// Separate entry points keep both callback records and first-presentation
// callbacks ABI-compatible. Swapped runs after each successful eglSwapBuffers
// while the drawing context remains current, never for an idle GPU poll.
typedef void (*RuneAndroidFrameSwapped)(void *state);
int32_t rune_android_attach_with_swap(
    void *activity, void *state, RuneAndroidCallbacks callbacks, RuneAndroidFrameSwapped swapped
);
void rune_android_wake(int32_t fd);
void rune_android_close_wake(int32_t fd);
void *rune_android_resolve(const char *name);
// Each optional output receives a UTF-8 path owned by the caller or NULL.
// Release a returned path with rune_android_free_string.
void rune_android_app_directories(void *activity, char **files, char **cache);
char *rune_android_cache_directory(void *activity);
char *rune_android_read_shader(void *activity, const char *name);
void rune_android_free_string(char *value);
void rune_android_log(const char *message);
void rune_android_finish(void *activity);
void rune_android_present_rgba(void *window, const uint8_t *pixels, int32_t width, int32_t height);
/// ViewConfiguration.getLongPressTimeout in milliseconds on the UI thread, or zero on error.
int32_t rune_android_long_press_timeout(void *activity);
float rune_android_read_font_scale(void *context);
// 12/24 per DateFormat.is24HourFormat or zero when no host is attached.
int32_t rune_android_read_hour_cycle(void *context);
// Synchronous language snapshot, valid for the duration of the callback.
typedef void (*RuneAndroidLanguagesReply)(void *result, const char *app_tags, const char *system_tags);
void rune_android_read_languages(void *context, void *result, RuneAndroidLanguagesReply reply);
float rune_android_activity_font_scale(void *activity);
// Unicode scalar without modifiers for the current key callback, or zero.
uint32_t rune_android_key_base(void);
uint32_t rune_android_compose_key(void *activity, uint32_t accent, uint32_t key);
void rune_android_keyboard(void *activity, int32_t show);
void rune_android_activity_translucent(void *activity, int32_t translucent);
int32_t rune_android_open_external_link(void *activity, const uint16_t *url, int32_t length);

// MARK: - Embeddable RuneSurfaceView Host

typedef struct RuneAndroidSurface RuneAndroidSurface;

typedef struct {
    // Returns seconds until the next frame, zero for next vsync, negative to sleep.
    double (*frame)(void *, int32_t width, int32_t height, float density, int32_t dark);
    void (*presented)(void *);
    // Query (run == 0) or perform one idle turn. Returns whether more work is owed.
    int32_t (*text_idle)(void *, int32_t run);
    // Query (run == 0) or poll pending GLsyncs on the originating context.
    int32_t (*poll_gpu)(void *, int32_t run);
    void (*release_gpu)(void *, int32_t context_current);
    void (*focus)(void *, int32_t active);
    void (*visible)(void *, int32_t active);
    void (*surface_changed)(void *, int32_t width, int32_t height);
    void (*surface_destroyed)(void *);
    void (*config_changed)(void *, int32_t density_dpi, float density, int32_t dark);
    void (*safe_area)(void *, float top, float right, float bottom, float left);
    void (*suspend_input)(void *);
    void (*destroy)(void *);
    void (*motion)(void *, RuneAndroidMotion);
    int32_t (*key)(void *, int32_t action, int32_t keycode, int32_t meta, int32_t repeat, uint32_t character);
} RuneAndroidSurfaceCallbacks;

// Factory callback invoked when dev.rune.RuneSurfaceView instantiates a named Swift view.
// Return non-zero once rune_android_surface_attach has bound callbacks to `surface`.
typedef int32_t (*RuneAndroidSurfaceFactoryResolver)(void *surface, const char *factory_name);

void rune_android_surface_set_factory_resolver(RuneAndroidSurfaceFactoryResolver resolver);

// Creates a RuneAndroidSurface directly from custom JNI (JNIEnv*, RuneSurfaceView, Context,
// AssetManager, optional android.view.Surface) and binds the handle onto the view.
void *rune_android_surface_create_from_jni(
    void *jni_env,
    void *surface_view,
    void *context,
    void *asset_manager,
    void *java_surface
);
void rune_android_surface_destroy(void *surface);

// Attaches Swift callbacks to a RuneAndroidSurface (and optional ANativeWindow*).
// Returns a duplicated eventfd owned by the caller for thread-safe wakeups (-1 on failure).
int32_t rune_android_surface_attach(
    void *surface,
    void *native_window,
    void *state,
    RuneAndroidSurfaceCallbacks callbacks
);
int32_t rune_android_surface_attach_with_swap(
    void *surface, void *native_window, void *state,
    RuneAndroidSurfaceCallbacks callbacks, RuneAndroidFrameSwapped swapped
);

// Schedule an EGL-current poll without requiring a visible frame.
void rune_android_request_gpu_poll(void *activity);
void rune_android_surface_request_gpu_poll(void *surface);
void rune_android_surface_request_frame(void *surface);
void rune_android_surface_request_close(void *surface);
void rune_android_surface_keyboard(void *surface, int32_t show);
void rune_android_surface_request_translucent(void *surface);

// ANativeActivity-compatible shims for RuneText/RuneImages (Context) and AndroidSemanticBridge (View).
void *rune_android_surface_context_shim(void *surface);
void *rune_android_surface_semantics_shim(void *surface);

char *rune_android_surface_read_shader(void *surface, const char *name);
uint32_t rune_android_surface_compose_key(void *surface, uint32_t accent, uint32_t key);

// MARK: - Wave 1B Android Platform Bridge Shims (haptics, URL opener, SAF picker, IME, selection, logcat)

// Binds or unbinds the active dev.rune.RuneView JNI bridge target (UI thread).
uint64_t rune_android_bound_view_generation(void);
int32_t rune_android_bind_view_bridge(void *jni_env, void *view_obj);
void rune_android_unbind_view_bridge(void *jni_env);

// Reads android.os.Build.VERSION.SDK_INT (returns 0 if unavailable).
int32_t rune_android_sdk_int(void);

// Triggers View.performHapticFeedback(constant) on the active RuneView.
void rune_android_perform_haptic(int32_t constant);

// Launches an external http:/https:/mailto: URL through RuneView.openUrl(String).
// Returns non-zero on success.
int32_t rune_android_open_url(const char *url);

// Synchronizes RuneView's InputConnection / EditorInfo and soft keyboard state.
void rune_android_set_ime_state(int32_t active, int32_t input_type, int32_t ime_options, int32_t restart);
// Extended EditorInfo including an optional Android autofill hint (ASCII) and view-local pixel bounds.
// Falls back to the four-argument host method when embedded in an older RuneView.
void rune_android_set_ime_editor(int32_t active, int32_t restart, int32_t input_type, int32_t ime_options,
    const char *autofill_hint, int32_t autofill_off, int32_t left, int32_t top, int32_t right, int32_t bottom);
void rune_android_set_ime_editor_extended(int32_t active, int32_t restart, int32_t input_type, int32_t ime_options,
    const char *autofill_hint, int32_t autofill_off, int32_t left, int32_t top, int32_t right, int32_t bottom,
    int32_t accepts_content);
void rune_android_update_ime_selection(int32_t sel_start, int32_t sel_end, int32_t comp_start, int32_t comp_end);

// Updates RuneView's native selection handles, floating ActionMode toolbar, and Magnifier.
void rune_android_update_selection_ui(
    int32_t has_start, float sx, float st, float sb,
    int32_t has_end, float ex, float et, float eb,
    int32_t has_caret, float cx, float ct, float cb,
    int32_t has_mag, float mx, float my,
    int32_t toolbar_actions,
    float tl, float tt, float tr, float tb
);
// For rich toolbars, labels contains UTF-16 code units for each suggestion and the optional
// dictionary command. lengths has slots+1 elements, ending with the dictionary title length.
void rune_android_update_selection_ui_extended(
    int32_t has_start, float sx, float st, float sb,
    int32_t has_end, float ex, float et, float eb,
    int32_t has_caret, float cx, float ct, float cb,
    int32_t has_mag, float mx, float my,
    int32_t toolbar_actions,
    float tl, float tt, float tr, float tb,
    const uint16_t *labels, const int32_t *lengths, int32_t slots);

int32_t rune_android_apply_view_options(int32_t exclude, int32_t cursor, int32_t intercept);

// Opens a Storage Access Framework document URI in mode ("r" or "wt") via RuneView.openDocumentFd.
// Returns an owned POSIX fd >= 0 on success, or -1 on failure.
int32_t rune_android_open_document_fd(const char *uri, const char *mode);

// Updates RuneView's SurfaceHolder pixel format between PixelFormat.TRANSLUCENT and PixelFormat.OPAQUE (#3036).
void rune_android_set_surface_translucent(int32_t translucent);

// Writes a sanitized log message directly to Android logcat.
int32_t rune_android_logcat_install(void);
void rune_android_logcat_write(int32_t priority, const char *tag, const char *message);
#endif
