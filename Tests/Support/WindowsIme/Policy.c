// clang -std=c11 -Wall -Wextra -O2 Tests/Support/WindowsIme/Policy.c -o /tmp/ime-policy
#include "../../../Sources/CRuneWin32/WindowImePolicy.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    for (uint32_t msg = 0; msg < 0x400; ++msg) {
        for (uint32_t cmd = 0; cmd < 32; ++cmd) {
            assert(!rune_ime_suppress(msg, cmd, 1));
            int suppressed = msg == 0x10d || msg == 0x10f || (msg == 0x282 && (cmd == 3 || cmd == 5));
            assert(rune_ime_suppress(msg, cmd, 0) == suppressed);
        }
    }
    for (uint32_t bits = 0; bits < 16; ++bits) {
        uintptr_t flags = bits | 0x40000000u; // Four candidate bits and ISC_SHOWUIGUIDELINE
        assert(rune_ime_context_mask(flags) == flags);
        assert(rune_ime_context_mask(flags | 0x80000000u) == flags);
    }
    puts("IME composition, candidate and context policy passed");
}
