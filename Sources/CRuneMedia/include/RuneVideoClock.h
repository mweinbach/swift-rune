#ifndef RUNE_VIDEO_CLOCK_H
#define RUNE_VIDEO_CLOCK_H

#include <stdint.h>

/* Monotonic nanoseconds. A zero period represents the fallback, which has
 * a refresh cadence but no reliable vblank phase. */
typedef struct RuneMediaGrid {
    uint64_t read_ns;
    uint64_t vblank_ns;
    uint64_t period_ns;
} RuneMediaGrid;

static inline int rune_media_grid_due(RuneMediaGrid last, uint64_t now) {
    return now >= last.read_ns && now - last.read_ns >= 1000000000;
}

/* QPC frequency is validated by the caller. Two division steps keep the
 * subsecond conversion exact without requiring a 128-bit C integer. */
static inline uint64_t rune_media_ticks_ns(uint64_t ticks, uint64_t frequency) {
    if (!frequency || frequency > 100000000000ull) return UINT64_MAX;
    const uint64_t whole = ticks / frequency;
    const uint64_t billion = 1000000000;
    if (whole > UINT64_MAX / billion) return UINT64_MAX;
    const uint64_t micros = (ticks % frequency) * 1000000;
    const uint64_t sub = micros / frequency * 1000 + (micros % frequency) * 1000 / frequency;
    return whole * billion > UINT64_MAX - sub ? UINT64_MAX : whole * billion + sub;
}

static inline RuneMediaGrid rune_media_grid_from_raw(uint64_t now, int64_t qpc_now, int64_t qpc_frequency,
                                                      uint64_t vblank, uint64_t refresh_ticks,
                                                      uint32_t numerator, uint32_t denominator) {
    const RuneMediaGrid fallback = {now, 0, 0};
    if (qpc_now <= 0 || qpc_frequency < 1000 || qpc_frequency > 100000000000ll ||
        !vblank || vblank > INT64_MAX || refresh_ticks > INT64_MAX) return fallback;
    const uint64_t frequency = (uint64_t)qpc_frequency;
    const uint64_t period_rate = numerator && denominator
        ? rune_media_ticks_ns(denominator, numerator) : 0;
    const uint64_t period_qpc = rune_media_ticks_ns(refresh_ticks, frequency);
    const uint64_t period = period_qpc < 1000000 || period_qpc < period_rate / 2
        ? period_rate : period_qpc;
    if (period < 1000000 || period > 100000000) return fallback;

    const uint64_t ticks = (uint64_t)qpc_now;
    uint64_t blank;
    if (vblank > ticks) {
        const uint64_t delta = rune_media_ticks_ns(vblank - ticks, frequency);
        if (delta > period || delta > UINT64_MAX - now) return fallback;
        blank = now + delta;
    } else {
        const uint64_t delta = rune_media_ticks_ns(ticks - vblank, frequency);
        if (delta > 1000000000 || delta > now) return fallback;
        blank = now - delta;
    }
    const RuneMediaGrid valid = {now, blank, period};
    return valid;
}

static inline uint64_t rune_media_grid_period(RuneMediaGrid grid) {
    return grid.period_ns ? grid.period_ns : 16666667;
}

static inline uint64_t rune_media_grid_snap(RuneMediaGrid grid, uint64_t now) {
    const uint64_t build = 2000000;
    if (!grid.period_ns || now > UINT64_MAX - build) return now;
    const uint64_t target = now + build;
    uint64_t add;
    if (target >= grid.vblank_ns) {
        uint64_t phase = (target - grid.vblank_ns) % grid.period_ns;
        add = phase ? grid.period_ns - phase : 0;
    } else {
        add = (grid.vblank_ns - target) % grid.period_ns;
    }
    return add > UINT64_MAX - target ? target : target + add;
}

#ifdef _WIN32
#ifdef __cplusplus
extern "C" {
#endif

struct RuneMedia;

/* Seconds until the refresh that a picture selected now can present on.
 * Returns zero when DWM has no fresh, valid composition grid. */
double rune_media_present_lead(void);
/* Seconds per refresh. Without a fresh DWM reading, assume 60 Hz. */
double rune_media_refresh_period(void);
/* Schedule work for the refresh containing a media deadline relative to now. */
double rune_media_refresh_wake(double seconds_until_picture);
/* Delay until the next decoded sample will be due on a playing video's clock. */
double rune_media_next_video_delay(struct RuneMedia *media);

#ifdef __cplusplus
}
#endif
#endif
#endif
