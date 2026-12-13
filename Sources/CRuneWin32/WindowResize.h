#pragma once
#ifdef _WIN32
#include <windows.h>

BOOL rune_win_preserve_client(HWND hwnd);

// Keep only pixels whose screen coordinates remain in both clients.
// DefWindowProc and the custom caption can both change the client rect.
static inline LRESULT rune_win_valid_rects(NCCALCSIZE_PARAMS *params, RECT previous) {
    RECT client = params->rgrc[0], overlap;
    if (!IntersectRect(&overlap, &client, &previous)) {
        overlap = (RECT){client.left, client.top, client.left, client.top};
    }
    params->rgrc[1] = overlap;
    params->rgrc[2] = overlap;
    return WVR_VALIDRECTS;
}
#endif
