// Build as a standalone executable with CRuneWin32/include on the include path and user32.
// A local callback inspects every live pointer. No window or visual interaction is needed.
#include "../../../Sources/CRuneWin32/RuneTaskDialog.c"
#include <assert.h>

static unsigned calls;
static HRESULT WINAPI inspect(const TASKDIALOGCONFIG *config, int *button, int *radio, BOOL *checked) {
    ++calls;
    assert(!radio && !checked);
    assert(config->cbSize == sizeof(*config));
    assert(config->pszWindowTitle[0] == L'T' && config->pszWindowTitle[1] == 0);
    assert(config->pszMainInstruction == NULL);
    assert(config->pszContent[0] == L'D' && config->pszContent[1] == 0);
    assert(config->dwCommonButtons == 0 && config->cButtons == 2);
    assert(config->pButtons[0].nButtonID == 1000 && config->pButtons[1].nButtonID == 1001);
    assert(config->pButtons[0].pszButtonText[0] == 0xd83e && config->pButtons[0].pszButtonText[1] == 0xdd8a);
    assert(config->pButtons[1].pszButtonText[0] == L'N' && config->pButtons[1].pszButtonText[1] == 0);
    assert(config->nDefaultButton == 1001);
    assert(config->pszMainIcon == TD_WARNING_ICON);
    if (!config->hwndParent) {
        assert(config->dwFlags == 0);
        return E_FAIL;
    }
    assert(config->dwFlags == (TDF_POSITION_RELATIVE_TO_WINDOW | TDF_ALLOW_DIALOG_CANCELLATION));
    *button = config->pButtons[1].nButtonID;
    return S_OK;
}

int main(void) {
    const uint16_t text[] = {'T', 0, 'D', 0, 0xd83e, 0xdd8a, 0, 'N', 0, 0};
    const int32_t ids[] = {1000, 1001};
    int32_t button = -1;
    HWND owner = (HWND)(uintptr_t)0x1234;
    assert(show_dialog(inspect, owner, text, 9, 5, ids, 2, 1001, 1, 1, &button));
    assert(calls == 1 && button == 1001);
    button = -1;
    assert(!show_dialog(inspect, NULL, text, 9, 5, ids, 2, 1001, 1, 0, &button));
    assert(calls == 2 && button == -1);
    // Missing API, bad optional field tag, missing terminator or trailing string.
    assert(!show_dialog(NULL, owner, text, 9, 5, ids, 2, 1001, 1, 1, &button));
    assert(!show_dialog(inspect, owner, text, 9, 8, ids, 2, 1001, 1, 1, &button));
    assert(!show_dialog(inspect, owner, text, 8, 5, ids, 2, 1001, 1, 1, &button));
    assert(!show_dialog(inspect, owner, text, 10, 5, ids, 2, 1001, 1, 1, &button));
    assert(calls == 2 && button == -1);
    return 0;
}
