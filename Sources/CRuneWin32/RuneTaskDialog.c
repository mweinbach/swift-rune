#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <stdlib.h>
#include "RuneWinTaskDialog.h"

typedef HRESULT (WINAPI *RuneDialogProc)(const TASKDIALOGCONFIG *, int *, int *, BOOL *);
static INIT_ONCE dialog_once = INIT_ONCE_STATIC_INIT;
static RuneDialogProc task_dialog;

static BOOL CALLBACK load_task_dialog(PINIT_ONCE once, PVOID param, PVOID *context) {
    (void)once;
    (void)param;
    (void)context;
    HMODULE library = LoadLibraryExW(L"comctl32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (library) {
        task_dialog = (RuneDialogProc)GetProcAddress(library, "TaskDialogIndirect");
        if (!task_dialog) FreeLibrary(library);
    }
    return TRUE;
}

static PCWSTR next_string(const uint16_t *text, uint32_t length, uint32_t *position) {
    uint32_t start = *position;
    while (*position < length && text[*position]) ++(*position);
    if (*position == length) return NULL;
    ++(*position);
    return (PCWSTR)(text + start);
}

static int32_t show_dialog(RuneDialogProc show, HWND owner,
                           const uint16_t *text, uint32_t length, uint32_t fields,
                           const int32_t *ids, uint32_t count, int32_t default_button,
                           int32_t icon, int32_t cancel, int32_t *pressed) {
    if (!show || !text || !ids || !pressed || count == 0 || count > length || fields > 7)
        return 0;
    uint32_t position = 0;
    PCWSTR header[3] = {NULL};
    for (int i = 0; i < 3; ++i) {
        if (!(fields & (1u << i))) continue;
        header[i] = next_string(text, length, &position);
        if (!header[i]) return 0;
    }
    TASKDIALOG_BUTTON *buttons = calloc(count, sizeof(*buttons));
    if (!buttons) return 0;
    int32_t success = 0;
    for (uint32_t i = 0; i < count; ++i) {
        buttons[i].nButtonID = ids[i];
        buttons[i].pszButtonText = next_string(text, length, &position);
        if (!buttons[i].pszButtonText) goto done;
    }
    if (position != length) goto done;

    // TaskDialogIndirect retains these pointers only during the synchronous modal loop.
    TASKDIALOGCONFIG config = {0};
    config.cbSize = sizeof(config);
    config.hwndParent = owner;
    if (owner) config.dwFlags |= TDF_POSITION_RELATIVE_TO_WINDOW;
    if (cancel) config.dwFlags |= TDF_ALLOW_DIALOG_CANCELLATION;
    config.pszMainIcon = icon == 1 ? TD_WARNING_ICON : icon == 2 ? TD_ERROR_ICON : TD_INFORMATION_ICON;
    config.pszWindowTitle = header[0];
    config.pszMainInstruction = header[1];
    config.pszContent = header[2];
    config.cButtons = count;
    config.pButtons = buttons;
    config.nDefaultButton = default_button;
    int button = 0;
    if (SUCCEEDED(show(&config, &button, NULL, NULL))) {
        *pressed = button;
        success = 1;
    }
done:
    free(buttons);
    return success;
}

int32_t rune_win_task_dialog(const uint16_t *text, uint32_t length, uint32_t fields,
                             const int32_t *ids, uint32_t count, int32_t default_button,
                             int32_t icon, int32_t cancel, int32_t *pressed) {
    InitOnceExecuteOnce(&dialog_once, load_task_dialog, NULL, NULL);
    return show_dialog(task_dialog, GetActiveWindow(), text, length, fields, ids, count,
                       default_button, icon, cancel, pressed);
}
#endif
