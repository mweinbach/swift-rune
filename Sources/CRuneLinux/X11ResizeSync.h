#ifndef RUNE_X11_RESIZE_SYNC_H
#define RUNE_X11_RESIZE_SYNC_H
#include "CRuneLinux.h"
#include <SDL2/SDL.h>

typedef struct RuneX11ResizeSync RuneX11ResizeSync;

RuneX11ResizeSync *rune_x11_resize_open(SDL_Window *window);
void rune_x11_resize_close(RuneX11ResizeSync *state);
RuneLinuxEventKind rune_x11_resize_message(const SDL_SysWMmsg *msg, RuneLinuxEvent *out);
void rune_x11_resize_ack(RuneX11ResizeSync *state, int32_t hi, uint32_t lo);
#endif
