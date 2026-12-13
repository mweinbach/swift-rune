#include "CRuneVoice.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

/* The producer owns write and the consumer reserves read while copying samples. The mic
 * producer may advance read only by comparing an unreserved position. Thus normal float
 * storage is safe, even on overflow. Release/acquire publishes a whole frame span at once. */
#define IN_READ (UINT64_C(1) << 63)
#define POSITION (~IN_READ)
#define MAX_FRAMES (1u << 24)

typedef struct {
    size_t capacity, channels;
    float *samples;
    _Atomic(uint64_t) read;
    char separate_cursors[64];
    _Atomic(uint64_t) write, clear_to;
} VoiceRing;

struct RuneVoiceStreams {
    VoiceRing mic, speaker;
    _Atomic(uint64_t) dropped, played;
    _Atomic(int) muted, echo, closed;
};

static int ring_init(VoiceRing *ring, size_t frames, size_t channels) {
    if (frames > MAX_FRAMES) frames = MAX_FRAMES;
    size_t capacity = 1;
    while (capacity < frames) capacity <<= 1;
    ring->capacity = capacity;
    ring->channels = channels;
    ring->samples = calloc(capacity * channels, sizeof(float));
    atomic_init(&ring->read, 0);
    atomic_init(&ring->write, 0);
    atomic_init(&ring->clear_to, 0);
    return ring->samples != NULL;
}

RuneVoiceStreams *rune_voice_streams_new(size_t mic_frames, size_t speaker_frames,
                                         uint16_t channels, int muted, int echo) {
    if (!channels || channels > 2) return NULL;
    RuneVoiceStreams *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    if (!ring_init(&s->mic, mic_frames, channels) || !ring_init(&s->speaker, speaker_frames, channels)) {
        rune_voice_streams_dispose(s);
        return NULL;
    }
    atomic_init(&s->dropped, 0);
    atomic_init(&s->played, 0);
    atomic_init(&s->muted, !!muted);
    atomic_init(&s->echo, !!echo);
    atomic_init(&s->closed, 0);
    return s;
}

void rune_voice_streams_dispose(RuneVoiceStreams *s) {
    if (!s) return;
    free(s->mic.samples);
    free(s->speaker.samples);
    free(s);
}

size_t rune_voice_capacity(const RuneVoiceStreams *s, int speaker) {
    return speaker ? s->speaker.capacity : s->mic.capacity;
}

size_t rune_voice_queued(const RuneVoiceStreams *s, int speaker) {
    const VoiceRing *q = speaker ? &s->speaker : &s->mic;
    uint64_t w = atomic_load_explicit(&q->write, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&q->read, memory_order_acquire) & POSITION;
    uint64_t cleared = atomic_load_explicit(&q->clear_to, memory_order_acquire);
    if (cleared > r) r = cleared;
    return w > r ? (size_t)(w - r) : 0;
}

static size_t free_frames(const VoiceRing *q, uint64_t w, uint64_t r) {
    uint64_t count = w > r ? w - r : 0;
    return count < q->capacity ? q->capacity - (size_t)count : 0;
}

size_t rune_voice_free_frames(const RuneVoiceStreams *s) {
    const VoiceRing *q = &s->speaker;
    uint64_t w = atomic_load_explicit(&q->write, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&q->read, memory_order_acquire) & POSITION;
    return free_frames(q, w, r);
}

/* The wrap always occurs between frames. A null source writes silence when muted. */
static void ring_write(VoiceRing *q, uint64_t w, const float *src, size_t n) {
    size_t start = (size_t)w & (q->capacity - 1);
    size_t first = n < q->capacity - start ? n : q->capacity - start;
    size_t stride = q->channels * sizeof(float);
    float *tail = q->samples + start * q->channels;
    if (src) {
        memcpy(tail, src, first * stride);
        if (first < n) memcpy(q->samples, src + first * q->channels, (n - first) * stride);
    } else {
        memset(tail, 0, first * stride);
        if (first < n) memset(q->samples, 0, (n - first) * stride);
    }
    atomic_store_explicit(&q->write, w + n, memory_order_release);
}

size_t rune_voice_push(RuneVoiceStreams *s, const float *samples, size_t count) {
    VoiceRing *q = &s->speaker;
    if (!samples || count % q->channels) return 0;
    uint64_t w = atomic_load_explicit(&q->write, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&q->read, memory_order_acquire) & POSITION;
    size_t free = free_frames(q, w, r);
    size_t n = count / q->channels;
    if (n > free) n = free;
    if (n) ring_write(q, w, samples, n);
    return n;
}

size_t rune_voice_capture(RuneVoiceStreams *s, const float *samples, size_t count) {
    VoiceRing *q = &s->mic;
    if (!samples) return 0;
    size_t total = count / q->channels;
    if (!total) return 0;
    size_t n = total < q->capacity ? total : q->capacity;
    uint64_t w = atomic_load_explicit(&q->write, memory_order_relaxed);
    uint64_t raw = atomic_load_explicit(&q->read, memory_order_acquire);
    size_t available = free_frames(q, w, raw & POSITION);
    size_t evicted = 0;
    if (n > available) {
        size_t extra = n - available;
        if (!(raw & IN_READ) && atomic_compare_exchange_strong_explicit(
                &q->read, &raw, raw + extra, memory_order_acq_rel, memory_order_relaxed)) {
            evicted = extra;
        } else {
            /* A read is in progress or the cursor moved. Keep its slots intact. */
            n = available;
        }
    }
    if (n) {
        const float *src = rune_voice_muted(s) ? NULL : samples + (total - n) * q->channels;
        ring_write(q, w, src, n);
    }
    if (evicted || total > n) {
        atomic_fetch_add_explicit(&s->dropped, evicted + total - n, memory_order_relaxed);
    }
    return n;
}

static size_t ring_read(VoiceRing *q, float *dst, size_t count) {
    uint64_t raw = atomic_fetch_or_explicit(&q->read, IN_READ, memory_order_acquire);
    if (raw & IN_READ) return 0;
    uint64_t r = raw;
    uint64_t w = atomic_load_explicit(&q->write, memory_order_acquire);
    uint64_t cleared = atomic_load_explicit(&q->clear_to, memory_order_acquire);
    if (cleared > r) r = cleared < w ? cleared : w;
    size_t n = count / q->channels;
    if (n > w - r) n = (size_t)(w - r);
    if (n) {
        size_t start = (size_t)r & (q->capacity - 1);
        size_t first = n < q->capacity - start ? n : q->capacity - start;
        size_t stride = q->channels * sizeof(float);
        memcpy(dst, q->samples + start * q->channels, first * stride);
        if (first < n) memcpy(dst + first * q->channels, q->samples, (n - first) * stride);
    }
    atomic_store_explicit(&q->read, r + n, memory_order_release);
    return n;
}

size_t rune_voice_read(RuneVoiceStreams *s, float *samples, size_t count) {
    return samples ? ring_read(&s->mic, samples, count) : 0;
}

size_t rune_voice_render(RuneVoiceStreams *s, float *samples, size_t count) {
    if (!samples || count > SIZE_MAX / sizeof(float)) return 0;
    size_t n = ring_read(&s->speaker, samples, count);
    size_t copied = n * s->speaker.channels;
    if (copied < count) memset(samples + copied, 0, (count - copied) * sizeof(float));
    if (n) atomic_fetch_add_explicit(&s->played, n, memory_order_relaxed);
    return n;
}

size_t rune_voice_clear_mic(RuneVoiceStreams *s) {
    VoiceRing *q = &s->mic;
    uint64_t raw = atomic_fetch_or_explicit(&q->read, IN_READ, memory_order_acquire);
    if (raw & IN_READ) return 0;
    uint64_t w = atomic_load_explicit(&q->write, memory_order_acquire);
    atomic_store_explicit(&q->read, w, memory_order_release);
    return (size_t)(w - raw);
}

void rune_voice_clear_speaker(RuneVoiceStreams *s) {
    VoiceRing *q = &s->speaker;
    uint64_t w = atomic_load_explicit(&q->write, memory_order_relaxed);
    atomic_store_explicit(&q->clear_to, w, memory_order_release);
    uint64_t r = atomic_load_explicit(&q->read, memory_order_acquire);
    if (!(r & IN_READ) && r < w) {
        atomic_compare_exchange_strong_explicit(&q->read, &r, w, memory_order_acq_rel, memory_order_relaxed);
    }
}

uint64_t rune_voice_dropped(const RuneVoiceStreams *s) {
    return atomic_load_explicit(&s->dropped, memory_order_relaxed);
}
uint64_t rune_voice_played(const RuneVoiceStreams *s) {
    return atomic_load_explicit(&s->played, memory_order_relaxed);
}
int rune_voice_muted(const RuneVoiceStreams *s) {
    return atomic_load_explicit(&s->muted, memory_order_relaxed);
}
void rune_voice_set_muted(RuneVoiceStreams *s, int value) {
    atomic_store_explicit(&s->muted, !!value, memory_order_relaxed);
}
int rune_voice_echo(const RuneVoiceStreams *s) {
    return atomic_load_explicit(&s->echo, memory_order_relaxed);
}
void rune_voice_set_echo(RuneVoiceStreams *s, int value) {
    atomic_store_explicit(&s->echo, !!value, memory_order_relaxed);
}
int rune_voice_closed(const RuneVoiceStreams *s) {
    return atomic_load_explicit(&s->closed, memory_order_acquire);
}
void rune_voice_close(RuneVoiceStreams *s) {
    atomic_store_explicit(&s->closed, 1, memory_order_release);
}
