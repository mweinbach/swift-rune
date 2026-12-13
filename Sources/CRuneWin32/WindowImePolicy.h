#pragma once
#include <stdint.h>

// Message values are checked against the Win32 SDK in Win32.c. Keep this
// policy usable in a harness without loading a real input method.
enum {
    rune_ime_start = 0x010D,
    rune_ime_composition = 0x010F,
    rune_ime_notify_message = 0x0282,
    rune_ime_candidate_change = 3,
    rune_ime_candidate_open = 5
};
static inline int rune_ime_suppress(uint32_t message, uint32_t command, int text_focused) {
    if (text_focused) return 0;
    return message == rune_ime_start || message == rune_ime_composition ||
        (message == rune_ime_notify_message &&
            (command == rune_ime_candidate_open || command == rune_ime_candidate_change));
}

static inline uintptr_t rune_ime_context_mask(uintptr_t flags) {
    // Rune renders preedit. The IME owns candidate lists and the guideline.
    return flags & ~(uintptr_t)UINT32_C(0x80000000);
}
