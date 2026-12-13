// Link with the native Win32 host. WM_GETICON inspects the actual window,
// including the pre-show state used by taskbars and Alt-Tab on first open.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include "CRuneWin32.h"

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "%d: %s\n", __LINE__, #test); return 1; } } while (0)
static uint8_t small[32 * 32 * 4];
static uint8_t big[256 * 256 * 4];

static int valid(HICON icon, int side) {
    ICONINFO info;
    if (!GetIconInfo(icon, &info)) return 0;
    BITMAP image;
    int ok = info.fIcon && GetObjectW(info.hbmColor, sizeof(image), &image) &&
        image.bmWidth == side && image.bmHeight == side && image.bmBitsPixel == 32;
    if (info.hbmColor) DeleteObject(info.hbmColor);
    if (info.hbmMask) DeleteObject(info.hbmMask);
    return ok;
}

static HICON current(HWND hwnd, int selector) {
    return (HICON)SendMessageW(hwnd, WM_GETICON, selector, 0);
}

int main(void) {
    for (size_t i = 0; i < sizeof(small); i += 4) {
        small[i] = 198;
        small[i + 3] = 130;
    }
    for (size_t i = 0; i < sizeof(big); i += 4) {
        big[i + 1] = 197;
        big[i + 3] = 255;
    }
    char error[256] = "";
    for (int n = 0; n < 2; ++n) {
        RuneWinWindow *w = rune_win_create_cpu((const uint16_t *)L"Rune app icon",
                                               300, 200, 100, 100, 0, error, sizeof(error));
        CHECK(w);
        HWND hwnd = rune_win_hwnd(w);
        rune_win_set_app_icon(w, 0, small, big);
        HICON before = current(hwnd, ICON_SMALL);
        HICON before_big = current(hwnd, ICON_BIG);
        CHECK(valid(before, 32) && valid(before_big, 256));
        rune_win_set_app_icon(w, 65534, NULL, NULL);
        CHECK(current(hwnd, ICON_SMALL) == before && current(hwnd, ICON_BIG) == before_big);
        rune_win_set_app_icon(w, 0, small, big);
        CHECK(current(hwnd, ICON_SMALL) != before && current(hwnd, ICON_BIG) != before_big);
        CHECK(valid(current(hwnd, ICON_SMALL), 32) && valid(current(hwnd, ICON_BIG), 256));
        rune_win_destroy(w);
    }
    puts("Verified application icons, replacement and missing resources on two windows");
    return 0;
}
