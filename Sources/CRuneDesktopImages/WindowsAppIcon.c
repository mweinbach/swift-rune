#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdlib.h>
#include <string.h>
#include "CRuneDesktopImages.h"

int rune_image_app_icon(const uint16_t *path, size_t length, uint32_t size,
                        RuneImageEmit emit, void *context) {
    if (!path || length == 0 || length >= MAX_PATH || !size || size > 1024 || !emit)
        return 0;
    WCHAR wide[MAX_PATH] = {0};
    memcpy(wide, path, length * sizeof(*path));
    HICON icon = NULL;
    int side = size > 256 ? 256 : (int)size;
    UINT count = PrivateExtractIconsW(wide, 0, side, side, &icon, NULL, 1, 0);
    if (!count || count == UINT_MAX || !icon) return -1;

    int result = 0;
    ICONINFO info = {0};
    BITMAP bitmap = {0};
    HDC dc = NULL;
    uint8_t *pixels = NULL;
    if (!GetIconInfo(icon, &info) || !info.hbmColor ||
        !GetObjectW(info.hbmColor, sizeof(bitmap), &bitmap)) goto cleanup;
    LONG w = bitmap.bmWidth, h = bitmap.bmHeight;
    if (w <= 0 || h <= 0 || w > 1024 || h > 1024) goto cleanup;
    BITMAPINFO format = {0};
    format.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    format.bmiHeader.biWidth = w;
    format.bmiHeader.biHeight = -h;
    format.bmiHeader.biPlanes = 1;
    format.bmiHeader.biBitCount = 32;
    format.bmiHeader.biCompression = BI_RGB;
    dc = CreateCompatibleDC(NULL);
    size_t bytes = (size_t)w * (size_t)h * 4;
    pixels = (uint8_t *)malloc(bytes);
    if (!dc || !pixels ||
        GetDIBits(dc, info.hbmColor, 0, (UINT)h, pixels, &format, DIB_RGB_COLORS) != h) goto cleanup;
    // 24-bit icons expanded to a BGRA DIB have an unused, zero-filled alpha byte.
    int opaque = 1;
    for (size_t i = 3; i < bytes && opaque; i += 4) opaque = pixels[i] == 0;
    for (size_t i = 0; i < bytes; i += 4) {
        uint8_t blue = pixels[i];
        pixels[i] = pixels[i + 2];
        pixels[i + 2] = blue;
        if (opaque) pixels[i + 3] = 255;
    }
    result = emit(context, (uint32_t)w, (uint32_t)h, pixels, (size_t)w * 4, 0);
cleanup:
    free(pixels);
    if (dc) DeleteDC(dc);
    if (info.hbmColor) DeleteObject(info.hbmColor);
    if (info.hbmMask) DeleteObject(info.hbmMask);
    DestroyIcon(icon);
    return result;
}
#endif
