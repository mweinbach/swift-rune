#pragma once
#ifdef _WIN32
#include <windows.h>

// Keep the target inactive even when Win32 has no nonactivating
// ShowWindow mode for the requested placement.
void rune_show_maximized(HWND hwnd, BOOL activate);
BOOL rune_restore_minimized(HWND hwnd, BOOL activate);
void rune_restore_placement(HWND hwnd, const WINDOWPLACEMENT *saved);
#endif
