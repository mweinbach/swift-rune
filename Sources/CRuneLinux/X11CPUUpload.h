#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <X11/Xlib.h>

typedef struct RuneX11Upload RuneX11Upload;

// SDL owns the Xlib Display and the window. Never drain their input queue.
RuneX11Upload *rune_x11_upload_create(Display *display, Window window, XWindowAttributes *attributes);
bool rune_x11_upload_owed(RuneX11Upload *upload, bool wait);
void rune_x11_upload_trim(RuneX11Upload *upload, bool retired);
void rune_x11_upload_destroy(RuneX11Upload *upload);
int32_t rune_x11_upload_present(RuneX11Upload *upload, const uint8_t *pixels, int width, int height,
                                int stride, const uint32_t *rects, uint32_t count);
