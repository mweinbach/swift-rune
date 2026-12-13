#pragma once
#ifdef _WIN32
#include <windows.h>
#include <stdint.h>
#include <stdlib.h>

/* CreateIconIndirect copies both bitmaps. The caller owns the returned icon.
   The AND mask marks transparent pixels on hosts without per-pixel alpha. */
static inline HICON rune_win_icon_rgba(const uint8_t *rgba, uint32_t w, uint32_t h) {
    if (!rgba || !w || !h || w > 8192 || h > 8192) return NULL;
    BITMAPINFO info;
    ZeroMemory(&info, sizeof(info));
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = (LONG)w;
    info.bmiHeader.biHeight = -(LONG)h;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void *bits = NULL;
    HBITMAP color = CreateDIBSection(NULL, &info, DIB_RGB_COLORS, &bits, NULL, 0);
    if (!color) return NULL;
    size_t stride = ((w + 15) / 16) * 2;
    uint8_t *mask_bits = (uint8_t *)calloc(stride, h);
    if (!mask_bits) { DeleteObject(color); return NULL; }
    uint8_t *dst = (uint8_t *)bits;
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x, dst += 4, rgba += 4) {
            uint32_t a = rgba[3];
            dst[0] = (uint8_t)((rgba[2] * a + 127) / 255);
            dst[1] = (uint8_t)((rgba[1] * a + 127) / 255);
            dst[2] = (uint8_t)((rgba[0] * a + 127) / 255);
            dst[3] = (uint8_t)a;
            if (!a) mask_bits[y * stride + x / 8] |= (uint8_t)(0x80 >> (x % 8));
        }
    }
    HBITMAP mask = CreateBitmap(w, h, 1, 1, mask_bits);
    free(mask_bits);
    ICONINFO ii;
    ZeroMemory(&ii, sizeof(ii));
    ii.fIcon = TRUE;
    ii.hbmMask = mask;
    ii.hbmColor = color;
    HICON icon = mask ? CreateIconIndirect(&ii) : NULL;
    DeleteObject(color);
    if (mask) DeleteObject(mask);
    return icon;
}
#endif
