#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dwmapi.h>
#include "CRuneWin32.h"

// DWM provides the compositor's phase in QPC ticks. Capture a caller-side
// QPC origin as well to keep these values off of the wall clock.
int32_t rune_win_display_timing(RuneWinDisplayTiming *out) {
    if (!out) return 0;
    DWM_TIMING_INFO timing = {0};
    LARGE_INTEGER frequency, now;
    timing.cbSize = sizeof(timing);
    if (!QueryPerformanceFrequency(&frequency) ||
        !QueryPerformanceCounter(&now) ||
        FAILED(DwmGetCompositionTimingInfo(NULL, &timing))) return 0;
    out->now = now.QuadPart;
    out->frequency = frequency.QuadPart;
    out->vblank = timing.qpcVBlank;
    out->period = timing.qpcRefreshPeriod;
    out->numerator = timing.rateRefresh.uiNumerator;
    out->denominator = timing.rateRefresh.uiDenominator;
    return 1;
}
#endif
