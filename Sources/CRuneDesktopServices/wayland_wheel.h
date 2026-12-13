#ifndef RUNE_WAYLAND_WHEEL_H
#define RUNE_WAYLAND_WHEEL_H
#include <wayland-client.h>
#include <stdbool.h>
#include <stdint.h>

/* The compositor reports the same turn in more than one unit. Accumulate in
   native units, then pick one unit for the entire frame. Splitting a detent
   into many axis_value120 callbacks must still produce an exact notch. */
struct WheelAxes {
    double raw[2];
    int32_t discrete[2], value120[2];
    uint32_t source;
    bool has_source, stopped[2];
};
struct WaylandWheelFrame {
    /* Wayland axes are ordered vertical, horizontal. */
    float delta[2], legacy[2], mixed[2];
    int unit; /* 1 = logical points, 2 = lines */
    int phase; /* 0 = moved, 1 = began, 2 = ended */
};

static inline void rune_wheel_add(int32_t *sum, int32_t increment) {
    int64_t total = (int64_t)*sum + increment;
    *sum = total < INT32_MIN ? INT32_MIN : total > INT32_MAX ? INT32_MAX : (int32_t)total;
}

static inline struct WaylandWheelFrame rune_wheel_frame(struct WheelAxes axes, bool *active) {
    struct WaylandWheelFrame out = {0};
    const bool high_res = axes.value120[0] || axes.value120[1];
    const bool discrete = axes.discrete[0] || axes.discrete[1];
    const bool finger = axes.has_source && (axes.source == WL_POINTER_AXIS_SOURCE_FINGER ||
                                            axes.source == WL_POINTER_AXIS_SOURCE_CONTINUOUS);
    const bool wheel = axes.has_source && (axes.source == WL_POINTER_AXIS_SOURCE_WHEEL ||
                                           axes.source == WL_POINTER_AXIS_SOURCE_WHEEL_TILT);
    bool stopped = axes.stopped[0] || axes.stopped[1];
    for (int a = 0; a < 2; ++a) {
        if ((axes.raw[a] || axes.value120[a] || axes.discrete[a]) && !axes.stopped[a]) stopped = false;
        const float lines = (float)(-(double)axes.value120[a] / 120.0);
        const float steps = -(float)axes.discrete[a];
        out.delta[a] = high_res ? lines : discrete ? steps : (float)(-axes.raw[a] * (finger ? 12 : 1));
        if (out.delta[a] == 0) out.delta[a] = 0; /* canonical +0 */
        /* SDL2 can be bound to v7 even on a v8+ seat. Match its representation
           to our v8 receipt, including an axis carrying a pixel fallback. */
        out.legacy[a] = axes.discrete[a] ? steps : (float)(-axes.raw[a] / 10.0);
        out.mixed[a] = axes.value120[a] ? lines : out.legacy[a];
    }
    const bool moved = out.delta[0] || out.delta[1];
    if (moved || (*active && stopped)) {
        out.unit = high_res || discrete ? 2 : 1;
        const bool phased = out.unit == 1 && !wheel && !stopped;
        out.phase = stopped ? 2 : phased && !*active ? 1 : 0;
        *active = phased;
    }
    return out;
}

static inline bool rune_wheel_matches(struct WaylandWheelFrame frame, float x, float y) {
    return (frame.mixed[1] == x && frame.mixed[0] == y) ||
           (frame.legacy[1] == x && frame.legacy[0] == y) ||
           (frame.unit == 2 && frame.delta[1] == x && frame.delta[0] == y);
}
#endif
