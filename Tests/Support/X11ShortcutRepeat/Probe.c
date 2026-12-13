// Exercise the production repeat reducer directly. No keyboard grab or X client is needed.
#include "../../../Sources/CRuneDesktopServices/LinuxHotkeys.c"
#include <assert.h>
#include <stdio.h>

static void press(Effects effects, xcb_keycode_t key, xcb_timestamp_t when) {
    assert(effects.count == 1 && effects.press[0]);
    assert(effects.code[0] == key && effects.time[0] == when);
}

static void release_then_press(Effects effects, xcb_keycode_t from, xcb_timestamp_t released_at,
                               xcb_keycode_t to, xcb_timestamp_t pressed_at) {
    assert(effects.count == 2 && !effects.press[0] && effects.press[1]);
    assert(effects.code[0] == from && effects.time[0] == released_at);
    assert(effects.code[1] == to && effects.time[1] == pressed_at);
}

static void repeats(void) {
    Held h = {0};
    press(step_press(&h, 38, 10), 38, 10);
    for (int i = 40; i < 90; i += 30) {
        assert(step_release(&h, 38, i).count == 0 && h.awaiting);
        assert(step_press(&h, 38, i).count == 0 && !h.awaiting);
    }
    assert(step_release(&h, 38, 90).count == 0);
    Effects settled = step_flush(&h);
    assert(settled.count == 1 && !settled.press[0] && settled.code[0] == 38);
    assert(!h.awaiting && step_flush(&h).count == 0);

    press(step_press(&h, 38, 300), 38, 300);
    assert(step_press(&h, 38, 330).count == 0);
    assert(step_press(&h, 38, 360).count == 0);
    assert(step_release(&h, 38, 400).count == 0);
    release_then_press(step_press(&h, 39, 410), 38, 400, 39, 410);
    press(step_press(&h, 38, 420), 38, 420);
}

static void rapid_repress(void) {
    Held h = {0};
    press(step_press(&h, 65, 10), 65, 10);
    assert(step_release(&h, 65, 50).count == 0);
    release_then_press(step_press(&h, 65, 55), 65, 50, 65, 55);
}

static void released_grab(void) {
    Held h = {0};
    press(step_press(&h, 65, 10), 65, 10);
    press(step_press(&h, 38, 20), 38, 20);
    assert(step_release(&h, 65, 30).count == 0);
    Effects settled = step_flush(&h);
    assert(settled.count == 1 && !settled.press[0] && settled.code[0] == 65);
    press(step_press(&h, 38, 400), 38, 400);
    press(step_press(&h, 65, 410), 65, 410);
}

int main(void) {
    repeats();
    rapid_repress();
    released_grab();
    puts("X11 shortcut repeat, rapid re-press and secondary key release passed");
    return 0;
}
