#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include "CpuDib.h"
#include <string.h>
#include <stdlib.h>
#include "CpuDibWorker.inc"

void rune_win_dib_dispose(RuneWinDib *dib) {
    if (!dib) return;
    rune_win_dib_drain(dib);
    release_worker(dib->worker);
    release_regions(&dib->clips);
    if (dib->previous && dib->previous != HGDI_ERROR) SelectObject(dib->dc, dib->previous);
    if (dib->dc) DeleteDC(dib->dc);
    if (dib->bitmap) DeleteObject(dib->bitmap);
    *dib = (RuneWinDib){0};
}

#define RUNE_MAX_LAYERED_DIM 8192

static BOOL allocate_dib(RuneWinDib *dib, HDC display, int32_t width, int32_t height) {
    if (width <= 0 || height <= 0 || width > RUNE_MAX_LAYERED_DIM || height > RUNE_MAX_LAYERED_DIM) return FALSE;
    if ((uint64_t)width * height > SIZE_MAX / sizeof(uint32_t)) return FALSE;
    BITMAPINFO info = {0};
    info.bmiHeader.biSize = sizeof(info.bmiHeader);
    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = -height;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    RuneWinDib next = {0};
    next.dc = CreateCompatibleDC(display);
    if (!next.dc) return FALSE;
    void *bits = NULL;
    next.bitmap = CreateDIBSection(next.dc, &info, DIB_RGB_COLORS, &bits, NULL, 0);
    if (next.bitmap && bits) next.previous = SelectObject(next.dc, next.bitmap);
    if (!next.previous || next.previous == HGDI_ERROR) {
        rune_win_dib_dispose(&next);
        return FALSE;
    }
    next.pixels = bits;
    next.capacity_width = width;
    next.capacity_height = height;
    next.generation = dib->generation;
    rune_win_dib_dispose(dib);
    *dib = next;
    return TRUE;
}

static BOOL fit_dib(RuneWinDib *dib, HWND window, int32_t width, int32_t height) {
    if (width <= dib->capacity_width && height <= dib->capacity_height) return TRUE;
    int32_t capacity_width = max(width, dib->capacity_width);
    int32_t capacity_height = max(height, dib->capacity_height);
    MONITORINFO info = {.cbSize = sizeof(info)};
    if (GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &info)) {
        capacity_width = max(capacity_width, min(RUNE_MAX_LAYERED_DIM, info.rcMonitor.right - info.rcMonitor.left));
        capacity_height = max(capacity_height, min(RUNE_MAX_LAYERED_DIM, info.rcMonitor.bottom - info.rcMonitor.top));
    }
    // Reserve for ordinary resizes. A smaller allocation can still serve the current window.
    HDC display = GetDC(window);
    if (!display) return FALSE;
    BOOL allocated = allocate_dib(dib, display, capacity_width, capacity_height);
    if (!allocated && (capacity_width != width || capacity_height != height)) {
        allocated = allocate_dib(dib, display, width, height);
    }
    ReleaseDC(window, display);
    return allocated;
}

static void copy_rect(RuneWinDib *dib, const uint8_t *pixels, int32_t stride_bytes, RECT rect) {
    size_t bytes = (size_t)(rect.right - rect.left) * sizeof(*dib->pixels);
    for (LONG y = rect.top; y < rect.bottom; ++y) {
        uint32_t *row = dib->pixels + (size_t)y * dib->capacity_width;
        const uint8_t *source = pixels + (size_t)y * stride_bytes + (size_t)rect.left * sizeof(*dib->pixels);
        memcpy(row + rect.left, source, bytes);
    }
}

// Ordinary windows grow their DIB to the size of the monitor. A transparent
// overlay allocates only the requested extent, and gives a large section back
// once the new image would use less than a quarter of it.
int32_t rune_win_dib_layered(RuneWinDib *dib, HWND window, const uint8_t *pixels,
                             int32_t width, int32_t height, int32_t stride_bytes,
                             int32_t x, int32_t y, uint8_t alpha, const int32_t *dirty) {
    if (!dib || !window || width <= 0 || height <= 0 ||
        width > RUNE_MAX_LAYERED_DIM || height > RUNE_MAX_LAYERED_DIM ||
        (uint64_t)width * height * 4 > 128u * 1024 * 1024) return 0;
    RECT frame = {0, 0, width, height}, damage;
    if (pixels) {
        if (stride_bytes / 4 < width || (uint64_t)height * stride_bytes > SIZE_MAX) return 0;
        size_t capacity = (size_t)dib->capacity_width * dib->capacity_height;
        if (width > dib->capacity_width || height > dib->capacity_height ||
            (capacity > 1024 * 1024 / sizeof(uint32_t) && capacity > (size_t)width * height * 4)) {
            if (!allocate_dib(dib, NULL, width, height)) return 0;
        }
        if (dib->retry_full || dib->width != width || dib->height != height) dirty = NULL;
        if (dirty) {
            RECT requested = {dirty[0], dirty[1], dirty[2], dirty[3]};
            if (!IntersectRect(&damage, &frame, &requested)) return 1;
        }
        copy_rect(dib, pixels, stride_bytes, dirty ? damage : frame);
        dib->width = width;
        dib->height = height;
    } else {
        if (!dib->dc || dib->retry_full || width != dib->width || height != dib->height) return 0;
        dirty = NULL;
    }
    POINT dst = {x, y}, src = {0, 0};
    SIZE size = {width, height};
    BLENDFUNCTION blend = {AC_SRC_OVER, 0, alpha, AC_SRC_ALPHA};
    UPDATELAYEREDWINDOWINFO update = {
        .cbSize = sizeof(update), .pptDst = &dst, .psize = &size, .hdcSrc = dib->dc,
        .pptSrc = &src, .pblend = &blend, .dwFlags = ULW_ALPHA, .prcDirty = dirty ? &damage : NULL
    };
    BOOL copied = UpdateLayeredWindowIndirect(window, &update);
    dib->retry_full = !copied;
    return copied;
}

int32_t rune_win_dib_paint(RuneWinDib *dib, HDC destination, const RECT *exposed) {
    if (!dib || !dib->dc || !destination || !rune_win_dib_drain(dib)) return 0;
    RECT frame = {0, 0, dib->width, dib->height}, copy = frame;
    if (exposed && !IntersectRect(&copy, &frame, exposed)) return 1;
    BOOL copied = BitBlt(destination, copy.left, copy.top, copy.right - copy.left,
                         copy.bottom - copy.top, dib->dc, copy.left, copy.top, SRCCOPY);
    // GDI may batch the blit. Finish reading the section before the next direct
    // pixel write, and before the caller lifts the cloak on the first frame.
    BOOL finished = GdiFlush();
    return copied && finished;
}

int32_t rune_win_dib_replay(RuneWinDib *dib, HDC destination) {
    // A failed BitBlt does not destroy the front pixels. Wait for ownership
    // before re-reading the pixels even if the previous presentation failed.
    if (!dib || !dib->dc || !dib->bitmap || !destination || !dib->generation) return 0;
    (void)rune_win_dib_drain(dib);
    if (GetCurrentObject(dib->dc, OBJ_BITMAP) != dib->bitmap) return 0;
    dib->retry_full = FALSE;
    BOOL copied = rune_win_dib_paint(dib, destination, NULL);
    dib->retry_full = !copied;
    return copied;
}

int32_t rune_win_dib_submit(RuneWinDib *dib, HWND window, const uint8_t *pixels, size_t length,
                            int32_t width, int32_t height, int32_t stride_bytes,
                            const int32_t *damage, int32_t count, int32_t full,
                            const int32_t *scroll, const int32_t *uploads, int32_t upload_count,
                            int32_t allow_async) {
    if (!dib) return 0;
    if (!window || !pixels || !rune_dib_valid_bytes(length, stride_bytes, width, height) ||
        width > RUNE_MAX_LAYERED_DIM || height > RUNE_MAX_LAYERED_DIM ||
        count < 0 || (count && !damage) || (uint64_t)count > SIZE_MAX / 16) {
        dib->retry_full = TRUE;
        return 0;
    }

    rune_win_dib_collect(dib);
    const int32_t all[] = {0, 0, width, height};
    RuneDibPlan plan = rune_dib_plan(damage, count, width, height);
    full |= dib->retry_full || width != dib->width || height != dib->height;
    if (!full && !plan.count) return 1;

    /* A Swift painter can update its private back buffer concurrently. Only
       the visible bytes have to be transferred before returning to Swift. */
    if (!rune_win_dib_drain(dib)) full = 1;
    if (!fit_dib(dib, window, width, height)) {
        dib->retry_full = TRUE;
        return 0;
    }
    if (full) plan = rune_dib_plan(all, 1, width, height);
    const int32_t stride = dib->capacity_width * 4;
    size_t front_size = (size_t)stride * dib->capacity_height;
    RuneDibSync frame = {++dib->generation, width, height, stride_bytes};
    int effects = rune_dib_step(&dib->ownership, RuneDibSubmit, frame, 0);
    if (full || (effects & RuneDibSyncFull) ||
        !rune_dib_sync((uint8_t *)dib->pixels, front_size, stride, pixels, length, stride_bytes,
                        width, height, scroll, uploads, upload_count)) {
        copy_rect(dib, pixels, stride_bytes, (RECT){0, 0, width, height});
    }
    dib->width = width;
    dib->height = height;
    dib->retry_full = FALSE;
    if (allow_async && !full && dispatch_plan(dib, window, plan)) return 2;

    BOOL copied = present_plan(window, dib->dc, &dib->clips, &plan);
    rune_dib_step(&dib->ownership, RuneDibCompleted, frame, !copied);
    dib->retry_full = !copied;
    return copied ? 1 : -1;
}

int32_t rune_win_dib_present(RuneWinDib *dib, HWND window, const uint8_t *pixels,
                             int32_t width, int32_t height, int32_t stride_bytes,
                             const int32_t *rects, int32_t count, int32_t full) {
    size_t length = height > 0 && stride_bytes > 0 && (uint64_t)height * stride_bytes <= SIZE_MAX ?
        (size_t)height * stride_bytes : 0;
    return rune_win_dib_submit(dib, window, pixels, length, width, height, stride_bytes, rects, count,
                               full, NULL, rects, count, 0) > 0;
}
#endif
