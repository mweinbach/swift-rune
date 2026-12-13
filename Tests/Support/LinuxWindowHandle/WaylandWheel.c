#include "wayland_wheel.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    bool active = false;
    const int turns[] = { 15, 30, 60, 120, -120 };
    for (unsigned i = 0; i < sizeof turns / sizeof *turns; ++i) {
        int value = turns[i];
        struct WheelAxes axes = {
            .has_source = true, .source = WL_POINTER_AXIS_SOURCE_WHEEL,
            .raw = { value / 8.0 }, .value120 = { value }
        };
        struct WaylandWheelFrame f = rune_wheel_frame(axes, &active);
        assert(f.unit == 2 && f.phase == 0 && !active);
        assert(f.delta[0] == -value / 120.f && f.delta[1] == 0);
        assert(rune_wheel_matches(f, 0, -value / 120.f)); /* v8 */
        assert(rune_wheel_matches(f, 0, -value / 80.f));  /* SDL v7 */
        assert(!rune_wheel_matches(f, 0, value / 120.f));
    }
    struct WheelAxes split = { .raw = {10, 2}, .discrete = { 3, -1 } };
    for (int i = 0; i < 120; ++i) rune_wheel_add(&split.value120[0], 1);
    struct WaylandWheelFrame f = rune_wheel_frame(split, &active);
    assert(f.unit == 2 && f.delta[0] == -1 && f.delta[1] == 0);
    split.value120[0] = 0; /* discrete wins over both pixel axes */
    f = rune_wheel_frame(split, &active);
    assert(f.unit == 2 && f.delta[0] == -3 && f.delta[1] == 1);
    struct WheelAxes swipe = {
        .has_source = true, .source = WL_POINTER_AXIS_SOURCE_FINGER, .raw = {2}
    };
    f = rune_wheel_frame(swipe, &active);
    assert(f.unit == 1 && f.delta[0] == -24 && f.phase == 1 && active);
    swipe.raw[0] = 0;
    swipe.stopped[0] = true;
    swipe.raw[1] = -1;
    f = rune_wheel_frame(swipe, &active);
    assert(f.unit == 1 && f.delta[1] == 12 && f.phase == 0 && active);
    swipe.raw[1] = 0;
    swipe.stopped[1] = true;
    f = rune_wheel_frame(swipe, &active);
    assert(f.unit == 1 && f.delta[1] == 0 && f.delta[0] == 0 && f.phase == 2 && !active);
    assert(!rune_wheel_frame(swipe, &active).unit);
    struct WheelAxes between = {
        .has_source = true, .source = WL_POINTER_AXIS_SOURCE_WHEEL, .raw = {2}
    };
    f = rune_wheel_frame(between, &active);
    assert(f.unit == 1 && f.delta[0] == -2 && f.phase == 0 && !active);
    int32_t sum = -1;
    rune_wheel_add(&sum, INT32_MIN);
    assert(sum == INT32_MIN);
    puts("Wayland v8 value120, v7 discrete, finger phase and SDL matching passed.");
    return 0;
}
