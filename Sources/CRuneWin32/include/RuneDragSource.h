#ifndef RUNE_WINDOWS_DRAG_SOURCE_H
#define RUNE_WINDOWS_DRAG_SOURCE_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

/* The descriptor callback is metadata-only. The writer runs only on FileContents
 * and may be invoked by Explorer after the drag source's HWND callback returns. */
typedef struct {
    void *context;
    void (*retain)(void *);
    void (*release)(void *);
    int32_t (*custom)(void *, void *object);
    uint32_t count;
    int32_t (*descriptor)(void *, uint32_t index, uint16_t *name, uint32_t capacity, uint64_t *size);
    int32_t (*materialize)(void *, uint32_t index, uint16_t *path, uint32_t capacity);
    void (*cleanup)(void *);
} RuneWinDragProvider;

typedef struct {
    const uint16_t *text;
    const uint16_t *files;    /* Native absolute paths, each NUL-terminated, plus a final NUL. */
    size_t file_units;
    const uint8_t *png;
    size_t png_size;
    const uint8_t *rgba;      /* Optional top-down, straight RGBA drag image. */
    int32_t width, height, hotspot_x, hotspot_y;
    uint32_t operations;      /* OLE COPY = 1, MOVE = 2, LINK = 4. */
    int32_t within_app;
    size_t rgba_size;
    RuneWinDragProvider provider;
} RuneWinDragPayload;
int32_t rune_win_drag_offer_custom(void *object, const uint16_t *mime, const uint8_t *bytes, size_t count);
/* Successful transfers return OLE effect bits. Other outcomes distinguish an
 * unaccepted release (0x100), Escape (0x200) and an ambiguous abort (zero). */
typedef void (*RuneWinDragDone)(void *context, uint32_t effect);
/* On the HWND's thread. A successful call copies the payload, posts the session and owns
 * exactly one completion. Failure is synchronous and does not call done. */
int rune_win_drag_begin(void *hwnd, const RuneWinDragPayload *payload, RuneWinDragDone done, void *context);
void rune_win_drag_cancel(void *hwnd);
#ifdef __cplusplus
}
#endif
#endif
