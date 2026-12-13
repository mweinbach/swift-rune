#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include "RuneWinPopup.h"
#include "CRuneProcwatch.h"

typedef int (WINAPI *SetPreferredAppMode)(int);
typedef void (WINAPI *FlushMenuThemes)(void);

static INIT_ONCE menu_theme_once = INIT_ONCE_STATIC_INIT;
static SetPreferredAppMode set_app_mode;
static FlushMenuThemes flush_menus;
static void (WINAPI *refresh_policy)(void);
static LONG applied_mode;

static BOOL CALLBACK load_menu_theme(PINIT_ONCE once, PVOID argument, PVOID *context) {
    (void)once; (void)argument; (void)context;
    uint32_t build = 0;
    // Earlier builds export functions with different signatures at these ordinals.
    if (!rune_procwatch_windows_version(NULL, NULL, &build) || build < 17763) return TRUE;
    HMODULE theme = LoadLibraryExW(L"uxtheme.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (theme) {
        refresh_policy = (void (WINAPI *)(void))GetProcAddress(theme, MAKEINTRESOURCEA(104));
        if (build >= 18362) {
            SetPreferredAppMode set = (SetPreferredAppMode)GetProcAddress(theme, MAKEINTRESOURCEA(135));
            FlushMenuThemes flush = (FlushMenuThemes)GetProcAddress(theme, MAKEINTRESOURCEA(136));
            if (set && flush) {
                set_app_mode = set;
                flush_menus = flush;
            }
        }
        if (!refresh_policy && !set_app_mode) FreeLibrary(theme);
    }
    return TRUE;
}

void rune_win_menu_effects(int32_t mode, int32_t refresh, int32_t flush) {
    InitOnceExecuteOnce(&menu_theme_once, load_menu_theme, NULL, NULL);
    if (mode >= RuneWinMenuFollowSystem && mode <= RuneWinMenuLight && set_app_mode) {
        InterlockedExchange(&applied_mode, mode);
        set_app_mode(mode);
    }
    if (refresh && refresh_policy) refresh_policy();
    if (flush && flush_menus) flush_menus();
}

void rune_win_menu_scheme(RuneWinMenuScheme scheme) {
    if (InterlockedCompareExchange(&applied_mode, 0, 0) == (LONG)scheme) return;
    InitOnceExecuteOnce(&menu_theme_once, load_menu_theme, NULL, NULL);
    if (InterlockedExchange(&applied_mode, (LONG)scheme) == (LONG)scheme || !set_app_mode || !flush_menus) return;
    set_app_mode((int)scheme);
    flush_menus();
}
#endif
