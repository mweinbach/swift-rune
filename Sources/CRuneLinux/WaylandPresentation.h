#pragma once
#include "RuneLinuxPresentation.h"
struct wl_display;
struct wl_surface;
RuneLinuxPresentation *rune_presentation_for_surface(struct wl_display *display, struct wl_surface *surface);
