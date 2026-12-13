// Portable admission decisions used by the Win32 presentation worker.
// clang -std=c11 Tests/Support/WindowsHandoverPolicy/Probe.c -o /tmp/rune-handoff
#include "../../../Sources/CRuneWin32/HandoverPolicy.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    int cases = 0;
    for (int mask = 0; mask < 32; ++mask) {
        const int cpu = !!(mask & 1), transparent = !!(mask & 2);
        const int pinned = !!(mask & 4), direct = !!(mask & 8), warp = !!(mask & 16);
        for (enum RuneHandoverOverride request = RUNE_HANDOVER_DEFAULT;
             request <= RUNE_HANDOVER_HWND; ++request) {
            const int plain = rune_handover_prefers_hwnd(cpu, transparent, pinned, request, direct, warp);
            const int retry = rune_handover_can_retry_hwnd(cpu, transparent, pinned, request);
            if (transparent || request == RUNE_HANDOVER_VISUAL) {
                assert(!plain && !retry);
            } else if (request == RUNE_HANDOVER_HWND) {
                assert(plain);
            } else if (pinned || !cpu) {
                assert(!plain && !retry);
            } else {
                // A failed visual may fall back on hardware as well as WARP.
                assert(plain == (direct || warp));
                assert(retry);
            }
            ++cases;
        }
    }
    printf("%d Windows handover projection cases passed\n", cases);
}
