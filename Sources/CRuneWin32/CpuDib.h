#ifndef RUNE_WIN_CPU_DIB_H
#define RUNE_WIN_CPU_DIB_H

#ifdef _WIN32
#include <stdint.h>
#include <windows.h>
#include "CpuDibPlan.h"

enum { RUNE_WIN_DIB_RETRY_MESSAGE = WM_APP + 0x7bc };
typedef struct { HRGN combined, scratch; } RuneWinClipRegions;
struct RuneWinDibWorker;

// Zero-initialize and use on the window's owner thread, including WM_PAINT.
typedef struct {
    HDC dc;
    HBITMAP bitmap;
    HGDIOBJ previous;
    uint32_t *pixels;
    int32_t capacity_width, capacity_height;
    int32_t width, height;
    BOOL retry_full;
    RuneWinClipRegions clips;
    struct RuneWinDibWorker *worker;
    RuneDibOwnership ownership;
    uint64_t generation;
} RuneWinDib;

// pixels is the entire retained, top-down BGRA8 frame. Rectangles are left, top,
// right, bottom with exclusive ends. First frame and size changes always copy all.
// Returns 1 for a successful present or an unchanged frame.
int32_t rune_win_dib_present(RuneWinDib *dib, HWND window, const uint8_t *pixels,
                             int32_t width, int32_t height, int32_t stride_bytes,
                             const int32_t *rects, int32_t count, int32_t full);
// Dispatch only steady-state dirty frames. Return 2 queued, 1 synchronous
// success or unchanged, -1 recoverable GDI failure, 0 invalid/unavailable target.
int32_t rune_win_dib_submit(RuneWinDib *dib, HWND window, const uint8_t *pixels, size_t length,
                            int32_t width, int32_t height, int32_t stride_bytes,
                            const int32_t *damage, int32_t count, int32_t full,
                            const int32_t *scroll, const int32_t *uploads, int32_t upload_count,
                            int32_t allow_async);
int32_t rune_win_dib_collect(RuneWinDib *dib);
int32_t rune_win_dib_drain(RuneWinDib *dib);
// Replays the displayed frame into a paint DC. A null exposed rectangle replays all.
int32_t rune_win_dib_paint(RuneWinDib *dib, HDC destination, const RECT *exposed);
int32_t rune_win_dib_replay(RuneWinDib *dib, HDC destination);
// Commit the retained transparent image to a WS_EX_LAYERED window. Null pixels
// change just the alpha and destination of a previously submitted image.
int32_t rune_win_dib_layered(RuneWinDib *dib, HWND window, const uint8_t *pixels,
                             int32_t width, int32_t height, int32_t stride_bytes,
                             int32_t x, int32_t y, uint8_t alpha, const int32_t *dirty);
void rune_win_dib_dispose(RuneWinDib *dib);
#endif

#endif
