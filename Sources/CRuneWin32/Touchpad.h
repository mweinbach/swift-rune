#pragma once
#ifdef _WIN32
#include <windows.h>
#include "include/CRuneWin32.h"

#ifdef __cplusplus
extern "C" {
#endif
typedef struct RuneTouchpad RuneTouchpad;
RuneTouchpad *rune_touchpad_open(HWND hwnd, void *context, RuneWinTouchpadNotify notify);
void rune_touchpad_close(RuneTouchpad *pad);
void rune_touchpad_resize(RuneTouchpad *pad);
BOOL rune_touchpad_contact(RuneTouchpad *pad, UINT32 pointer_id);
void rune_touchpad_poll(RuneTouchpad *pad, BOOL cancel);
#ifdef __cplusplus
}
#endif
#endif
