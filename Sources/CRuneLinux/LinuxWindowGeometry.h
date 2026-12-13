#pragma once
#include <SDL2/SDL_video.h>
#include <stdbool.h>
struct RuneLinuxWindow;

void rune_linux_sync_aspect_hint(SDL_Window *window, int numerator, int denominator);
void rune_linux_sync_utf8_title(SDL_Window *window, const char *title);
void rune_linux_release_input_region(void);
int rune_linux_set_input_region(struct RuneLinuxWindow *host, int pass_through);
void rune_linux_refresh_frame_input(SDL_Window *window, bool closing);
