#include "CRuneVoice.h"
#include <stdatomic.h>
#include <stdlib.h>

struct RuneMixerControls {
    _Atomic(uint32_t) gain, pan;
    _Atomic(int) muted, solo;
    _Atomic(uint64_t) start_frame;
};

RuneMixerControls *rune_mixer_controls_new(uint32_t gain, uint32_t pan, int muted,
                                          int solo, uint64_t start_frame) {
    RuneMixerControls *controls = malloc(sizeof(*controls));
    if (!controls) return NULL;
    atomic_init(&controls->gain, gain);
    atomic_init(&controls->pan, pan);
    atomic_init(&controls->muted, muted);
    atomic_init(&controls->solo, solo);
    atomic_init(&controls->start_frame, start_frame);
    return controls;
}

void rune_mixer_controls_dispose(RuneMixerControls *controls) { free(controls); }

uint32_t rune_mixer_gain(const RuneMixerControls *controls) {
    return atomic_load_explicit(&controls->gain, memory_order_acquire);
}

uint32_t rune_mixer_pan(const RuneMixerControls *controls) {
    return atomic_load_explicit(&controls->pan, memory_order_acquire);
}

int rune_mixer_muted(const RuneMixerControls *controls) {
    return atomic_load_explicit(&controls->muted, memory_order_acquire);
}

int rune_mixer_solo(const RuneMixerControls *controls) {
    return atomic_load_explicit(&controls->solo, memory_order_acquire);
}

uint64_t rune_mixer_start(const RuneMixerControls *controls) {
    return atomic_load_explicit(&controls->start_frame, memory_order_acquire);
}

void rune_mixer_set_gain(RuneMixerControls *controls, uint32_t value) {
    atomic_store_explicit(&controls->gain, value, memory_order_release);
}

void rune_mixer_set_pan(RuneMixerControls *controls, uint32_t value) {
    atomic_store_explicit(&controls->pan, value, memory_order_release);
}

void rune_mixer_set_muted(RuneMixerControls *controls, int value) {
    atomic_store_explicit(&controls->muted, value, memory_order_release);
}

void rune_mixer_set_solo(RuneMixerControls *controls, int value) {
    atomic_store_explicit(&controls->solo, value, memory_order_release);
}

void rune_mixer_set_start(RuneMixerControls *controls, uint64_t value) {
    atomic_store_explicit(&controls->start_frame, value, memory_order_release);
}

struct RuneMixerTimeline {
    _Atomic(uint64_t) base;
};

RuneMixerTimeline *rune_mixer_timeline_new(void) {
    RuneMixerTimeline *timeline = malloc(sizeof(*timeline));
    if (timeline) atomic_init(&timeline->base, 0);
    return timeline;
}

void rune_mixer_timeline_dispose(RuneMixerTimeline *timeline) { free(timeline); }

uint64_t rune_mixer_base(const RuneMixerTimeline *timeline) {
    return atomic_load_explicit(&timeline->base, memory_order_acquire);
}

void rune_mixer_seek(RuneMixerTimeline *timeline, uint64_t base) {
    atomic_store_explicit(&timeline->base, base, memory_order_release);
}
