#pragma once

#include <SDL2/SDL.h>

// Run once per SDL video session on its event thread.
void rune_wayland_text_input_open(SDL_Window *window);
void rune_wayland_text_input_close(void);
