#pragma once
#include "../CSDL2/shim.h"
#include <linux/input-event-codes.h>

// X11 and Wayland both use the evdev+8 keycode convention. For non-US layouts
// the logical key comes from XKB and the physical key remains layout-independent.
static inline SDL_Scancode rune_evdev_scancode(uint32_t key) {
    static const uint16_t codes[] = {
         0, 41, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 45, 46, 42, 43,
        20, 26,  8, 21, 23, 28, 24, 12, 18, 19, 47, 48, 40,224,  4, 22,
         7,  9, 10, 11, 13, 14, 15, 51, 52, 53,225, 49, 29, 27,  6, 25,
         5, 17, 16, 54, 55, 56,229, 85,226, 44, 57, 58, 59, 60, 61, 62,
        63, 64, 65, 66, 67, 83, 71, 95, 96, 97, 86, 92, 93, 94, 87, 89,
        90, 91, 98, 99,  0,148,100, 68, 69,135,146,147,138,136,139,140,
        88,228, 84, 70,230,  0, 74, 82, 75, 80, 79, 77, 81, 78, 73, 76,
         0,127,129,128,102,103,  0, 72,  0,133,144,145,137,227,231,101,
        [KEY_STOP] = SDL_SCANCODE_STOP, [KEY_AGAIN] = SDL_SCANCODE_AGAIN,
        [KEY_UNDO] = SDL_SCANCODE_UNDO, [KEY_COPY] = SDL_SCANCODE_COPY,
        [KEY_PASTE] = SDL_SCANCODE_PASTE, [KEY_CUT] = SDL_SCANCODE_CUT,
        [KEY_FIND] = SDL_SCANCODE_FIND, [KEY_HELP] = SDL_SCANCODE_HELP,
        [KEY_CALC] = SDL_SCANCODE_CALCULATOR, [KEY_COMPUTER] = SDL_SCANCODE_COMPUTER,
        [KEY_MAIL] = SDL_SCANCODE_MAIL, [KEY_WWW] = SDL_SCANCODE_WWW,
        [KEY_BACK] = SDL_SCANCODE_AC_BACK, [KEY_FORWARD] = SDL_SCANCODE_AC_FORWARD,
        [KEY_BOOKMARKS] = SDL_SCANCODE_AC_BOOKMARKS, [KEY_HOMEPAGE] = SDL_SCANCODE_AC_HOME,
        [KEY_REFRESH] = SDL_SCANCODE_AC_REFRESH, [KEY_SEARCH] = SDL_SCANCODE_AC_SEARCH,
        [KEY_NEXTSONG] = SDL_SCANCODE_AUDIONEXT, [KEY_PREVIOUSSONG] = SDL_SCANCODE_AUDIOPREV,
        [KEY_PLAYPAUSE] = SDL_SCANCODE_AUDIOPLAY, [KEY_PLAY] = SDL_SCANCODE_AUDIOPLAY,
        [KEY_STOPCD] = SDL_SCANCODE_AUDIOSTOP, [KEY_REWIND] = SDL_SCANCODE_AUDIOREWIND,
        [KEY_FASTFORWARD] = SDL_SCANCODE_AUDIOFASTFORWARD, [KEY_EJECTCD] = SDL_SCANCODE_EJECT,
        [KEY_BRIGHTNESSUP] = SDL_SCANCODE_BRIGHTNESSUP, [KEY_BRIGHTNESSDOWN] = SDL_SCANCODE_BRIGHTNESSDOWN
    };
    if (key >= KEY_F13 && key <= KEY_F24) return (SDL_Scancode)(SDL_SCANCODE_F13 + key - KEY_F13);
    return key < sizeof codes / sizeof codes[0] ? (SDL_Scancode)codes[key] : SDL_SCANCODE_UNKNOWN;
}
