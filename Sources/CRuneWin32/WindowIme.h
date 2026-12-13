#pragma once
#ifdef _WIN32
#include <windows.h>
#include "include/CRuneWin32.h"

typedef struct {
    uint64_t owner;
    HWND source;
    BOOL enabled, associated, ended, composing, changing, positioning;
    HKL layout;
    BOOL usesIme, detached;
    BOOL hasArea, placed;
    float area[4];
    double scale;
    RECT last;
    DWORD lists;
    uint16_t *text;
    uint32_t length, feed, word, count;
    BOOL confirmed;
    DWORD offsetBytes, lengthUnits;
} RuneWinIme;

typedef int (*RuneImeEmit)(RuneWinWindow *, RuneWinEvent);

void rune_ime_reset(RuneWinIme *ime);
void rune_ime_document(RuneWinIme *ime, const uint16_t *text, uint32_t length,
                       uint32_t feed, uint32_t word, uint32_t count);
void rune_ime_area(RuneWinIme *ime, HWND hwnd, HWND source, const float *area, double scale);
void rune_ime_notify(RuneWinIme *ime, HWND hwnd, WPARAM command, LPARAM data);
BOOL rune_ime_request(RuneWinIme *ime, HWND hwnd, WPARAM request, LPARAM data, LRESULT *result);
BOOL rune_ime_compose(RuneWinIme *ime, HWND hwnd, RuneWinWindow *window, RuneImeEmit emit, LPARAM flags);
#endif
