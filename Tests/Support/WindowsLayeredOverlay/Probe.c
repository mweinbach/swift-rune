// Build on Windows with CpuDib.c, user32 and gdi32.
#include "CpuDib.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    HWND hwnd = CreateWindowExW(WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                                L"STATIC", NULL, WS_POPUP, 0, 0, 3, 3,
                                NULL, NULL, GetModuleHandleW(NULL), NULL);
    assert(hwnd);
    RuneWinDib dib = {0};
    uint32_t pixels[] = {0x80000070, 0x00000000, 0x00000000, 0x00000000,
                         0xff00ff00, 0xff332211, 0xff0000ff, 0x00000000};
    uint8_t *bytes = (uint8_t *)pixels;
    assert(!rune_win_dib_layered(&dib, hwnd, NULL, 3, 2, 0, 0, 0, 99, NULL));
    assert(!rune_win_dib_layered(&dib, hwnd, bytes, 3, 2, 8, 0, 0, 255, NULL));
    assert(!rune_win_dib_layered(&dib, hwnd, bytes, 8192, 8192, 32768, 0, 0, 255, NULL));
    assert(!dib.dc);
    assert(rune_win_dib_layered(&dib, hwnd, bytes, 3, 2, 16, 50, 70, 255, NULL));
    RECT r;
    assert(GetWindowRect(hwnd, &r) && r.left == 50 && r.top == 70 && r.right == 53 && r.bottom == 72);
    assert(dib.pixels[0] == 0x80000070 && dib.pixels[1] == 0 && dib.pixels[4] == 0xff332211);
    HBITMAP section = dib.bitmap;
    pixels[0] = pixels[5] = 0x7f005050;
    int32_t dirty[] = {1, 1, 2, 2};
    assert(rune_win_dib_layered(&dib, hwnd, bytes, 3, 2, 16, 50, 70, 255, dirty));
    assert(section == dib.bitmap && dib.pixels[4] == pixels[5] && dib.pixels[0] == 0x80000070);
    assert(rune_win_dib_layered(&dib, hwnd, NULL, 3, 2, 0, 55, 71, 75, NULL));
    assert(GetWindowRect(hwnd, &r) && r.left == 55 && r.top == 71);
    assert(section == dib.bitmap && dib.pixels[4] == pixels[5] && dib.pixels[0] == 0x80000070);
    assert(rune_win_dib_layered(&dib, hwnd, bytes, 2, 2, 16, 60, 72, 255, dirty));
    assert(section == dib.bitmap && dib.pixels[0] == pixels[0]);
    assert(!rune_win_dib_layered(&dib, hwnd, NULL, 3, 2, 0, 60, 72, 255, NULL));
    rune_win_dib_dispose(&dib);
    assert(!dib.dc && !dib.bitmap);
    assert(DestroyWindow(hwnd));
    puts("CPU layered overlay alpha, stride, dirty region, movement and DIB lifetime passed");
    return 0;
}
