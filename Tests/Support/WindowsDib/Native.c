/* Windows desktop probe. Link with Sources/CRuneWin32/CpuDib.c, User32 and Gdi32. */
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include "CpuDib.h"
#include <assert.h>
#include <stdio.h>

enum { W = 128, H = 80 };
static uint32_t buffer[W * H];
static int submit(RuneWinDib *dib, HWND window, const int32_t *damage, int count,
                  const int32_t *scroll, const int32_t *uploads, int n, int asynchronous) {
    return rune_win_dib_submit(dib, window, (const uint8_t *)buffer, sizeof buffer,
        W, H, W * 4, damage, count, 0, scroll, uploads, n, asynchronous);
}
static void compare_source(const RuneWinDib *dib) {
    for (int y = 0; y < H; ++y)
        assert(!memcmp(buffer + y*W, dib->pixels + (size_t)y*dib->capacity_width, W * sizeof(uint32_t)));
}

int main(void) {
    HWND window = CreateWindowExW(0, L"STATIC", L"DIB test", WS_POPUP | WS_VISIBLE,
                                  20, 20, W, H, NULL, NULL, NULL, NULL);
    assert(window);
    UpdateWindow(window);
    RuneWinDib dib = {0};
    uint8_t *raw = (uint8_t *)buffer;
    assert(!rune_win_dib_present(&dib, window, raw, 8193, 1, 8193*4, NULL, 0, 1));
    assert(!rune_win_dib_submit(&dib, window, raw, sizeof buffer - 1, W, H, W * 4, NULL, 0, 1, NULL, NULL, 0, 1));
    assert(submit(&dib, window, NULL, 0, NULL, NULL, 0, 1) == 1);
    assert(!dib.worker && dib.dc && dib.bitmap && dib.width == W && dib.height == H);
    assert(!dib.retry_full);
    compare_source(&dib);
    const int32_t corners[] = {0,0,4,6, W-4,H-6,W,H};
    HDC destination = GetDC(window);
    assert(destination);
    COLORREF gap = RGB(40, 50, 60);
    assert(SetPixel(destination, W/2, H/2, gap) != CLR_INVALID);
    ReleaseDC(window, destination);
    buffer[0] = 0x00ff0000;
    buffer[W*H-1] = 0x000000ff;
    for (int i = 0; i < 3; ++i) {
        HRGN first = dib.clips.combined, second = dib.clips.scratch;
        assert(submit(&dib, window, corners, 2, NULL, corners, 2, 0) == 1);
        assert(dib.clips.combined && dib.clips.scratch);
        if (i) assert(dib.clips.combined == first && dib.clips.scratch == second);
    }
    destination = GetDC(window);
    assert(GetPixel(destination, 0, 0) == RGB(255,0,0));
    assert(GetPixel(destination, W/2, H/2) == gap);
    assert(GetPixel(destination, W-1, H-1) == RGB(0,0,255));
    HRGN existing = CreateRectRgn(0,0,1,1);
    assert(GetClipRgn(destination, existing) == 0);
    DeleteObject(existing);
    ReleaseDC(window, destination);

    const int32_t all[] = {0,0,W,H}, top[] = {0,0,W,1}, move[] = {0,0,0,1,W,H-1};
    for (int i = 0; i < 100; i++) {
        memmove(buffer + W, buffer, (H-1)*W*4);
        for (int x = 0; x < W; x++) buffer[x] = (uint32_t)i * 257 + x;
        assert(submit(&dib, window, all, 1, move, top, 1, 1) == 2);
        if (i % 9 == 0) {
            assert(rune_win_dib_drain(&dib));
            compare_source(&dib);
        }
    }
    assert(rune_win_dib_drain(&dib));
    compare_source(&dib);
    assert(submit(&dib, window, NULL, 0, NULL, NULL, 0, 1) == 1);
    /* Use a handle we owned and destroyed, so a failed GetDC must trigger
       synchronous recovery without dispatching to another application. */
    HWND dead = CreateWindowExW(0, L"STATIC", L"Dead", WS_POPUP, 0, 0, W, H, NULL, NULL, NULL, NULL);
    assert(dead && DestroyWindow(dead));
    assert(submit(&dib, dead, all, 1, NULL, all, 1, 1) == 2);
    assert(!rune_win_dib_drain(&dib) && dib.retry_full);
    HDC repair = GetDC(window);
    assert(repair && rune_win_dib_replay(&dib, repair) && !dib.retry_full);
    ReleaseDC(window, repair);
    assert(submit(&dib, dead, all, 1, NULL, all, 1, 1) == 2);
    assert(!rune_win_dib_drain(&dib) && dib.retry_full);
    buffer[6] = 0x0000ffff;
    assert(submit(&dib, window, NULL, 0, NULL, NULL, 0, 1) == 1);
    compare_source(&dib);
    /* Disposal includes a drain while the front is still reader-owned. */
    assert(submit(&dib, window, all, 1, NULL, all, 1, 1) == 2);
    rune_win_dib_dispose(&dib);
    assert(!dib.worker && !dib.bitmap && !dib.dc && !dib.clips.combined && !dib.clips.scratch);
    DestroyWindow(window);
    puts("GDI clip, region cache, 100 asynchronous scrolls, failure recovery and teardown passed");
    return 0;
}
#endif
