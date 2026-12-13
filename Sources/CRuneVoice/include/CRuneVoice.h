#pragma once

#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* Independently published per-track controls. A UI update must never hold
 * a lock needed by the real-time mixer. Float values use their IEEE bits. */
typedef struct RuneMixerControls RuneMixerControls;
RuneMixerControls *rune_mixer_controls_new(uint32_t gain, uint32_t pan, int muted,
                                          int solo, uint64_t start_frame);
void rune_mixer_controls_dispose(RuneMixerControls *controls);
uint32_t rune_mixer_gain(const RuneMixerControls *controls);
uint32_t rune_mixer_pan(const RuneMixerControls *controls);
int rune_mixer_muted(const RuneMixerControls *controls);
int rune_mixer_solo(const RuneMixerControls *controls);
uint64_t rune_mixer_start(const RuneMixerControls *controls);
void rune_mixer_set_gain(RuneMixerControls *controls, uint32_t value);
void rune_mixer_set_pan(RuneMixerControls *controls, uint32_t value);
void rune_mixer_set_muted(RuneMixerControls *controls, int value);
void rune_mixer_set_solo(RuneMixerControls *controls, int value);
void rune_mixer_set_start(RuneMixerControls *controls, uint64_t value);

typedef struct RuneMixerTimeline RuneMixerTimeline;
RuneMixerTimeline *rune_mixer_timeline_new(void);
void rune_mixer_timeline_dispose(RuneMixerTimeline *timeline);
uint64_t rune_mixer_base(const RuneMixerTimeline *timeline);
void rune_mixer_seek(RuneMixerTimeline *timeline, uint64_t base);

/* The PCM prefetch cursor combines direction and position in a single
 * atomic word. A pending wake coalesces edits until the worker catches up. */
typedef struct RuneWindowCursor RuneWindowCursor;
RuneWindowCursor *rune_window_cursor_new(void);
void rune_window_cursor_dispose(RuneWindowCursor *cursor);
int rune_window_cursor_publish(RuneWindowCursor *cursor, uint64_t frame, int reverse);
void rune_window_cursor_acknowledge(RuneWindowCursor *cursor);
uint64_t rune_window_cursor_generation(const RuneWindowCursor *cursor);
uint64_t rune_window_cursor_position(const RuneWindowCursor *cursor);

/* Two interleaved f32 queues. Callback-facing functions allocate nothing and never wait.
 * Pass sample counts to read, push, capture and render. All results count whole frames. */
typedef struct RuneVoiceStreams RuneVoiceStreams;
RuneVoiceStreams *rune_voice_streams_new(size_t mic_frames, size_t speaker_frames,
                                         uint16_t channels, int muted, int echo);
void rune_voice_streams_dispose(RuneVoiceStreams *streams);
size_t rune_voice_capacity(const RuneVoiceStreams *streams, int speaker);
size_t rune_voice_queued(const RuneVoiceStreams *streams, int speaker);
uint64_t rune_voice_dropped(const RuneVoiceStreams *streams);
uint64_t rune_voice_played(const RuneVoiceStreams *streams);
size_t rune_voice_read(RuneVoiceStreams *streams, float *samples, size_t count);
size_t rune_voice_clear_mic(RuneVoiceStreams *streams);
size_t rune_voice_push(RuneVoiceStreams *streams, const float *samples, size_t count);
void rune_voice_clear_speaker(RuneVoiceStreams *streams);
size_t rune_voice_free_frames(const RuneVoiceStreams *streams);
size_t rune_voice_capture(RuneVoiceStreams *streams, const float *samples, size_t count);
size_t rune_voice_render(RuneVoiceStreams *streams, float *samples, size_t count);
int rune_voice_muted(const RuneVoiceStreams *streams);
void rune_voice_set_muted(RuneVoiceStreams *streams, int value);
int rune_voice_echo(const RuneVoiceStreams *streams);
void rune_voice_set_echo(RuneVoiceStreams *streams, int value);
int rune_voice_closed(const RuneVoiceStreams *streams);
void rune_voice_close(RuneVoiceStreams *streams);

#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_OSX || (TARGET_OS_IOS && !TARGET_OS_MACCATALYST)
typedef struct RuneVoiceUnit RuneVoiceUnit;
int rune_voice_unit_available(void);
RuneVoiceUnit *rune_voice_unit_start(RuneVoiceStreams *streams, uint32_t sample_rate,
                                     uint16_t channels, char *error, size_t error_capacity);
void rune_voice_unit_update(RuneVoiceUnit *unit);
void rune_voice_unit_dispose(RuneVoiceUnit *unit);
#endif
#endif

#ifdef __cplusplus
}
#endif
