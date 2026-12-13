#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Own one listener per HWND, on its STA. The host unregisters before teardown.
typedef struct RuneWinInputPane RuneWinInputPane;
RuneWinInputPane *rune_win_input_pane_open(void *hwnd);
void rune_win_input_pane_close(RuneWinInputPane *pane);
float rune_win_input_pane_inset(RuneWinInputPane *pane, float fallback_scale);
// Returns -1 when no synchronous inset change occurred.
float rune_win_input_pane_focus(RuneWinInputPane *pane, int32_t focused, int32_t editable,
                                int32_t tap, float fallback_scale);
void rune_win_input_pane_hardware_key(RuneWinInputPane *pane);
void rune_win_input_pane_tablet_mode(RuneWinInputPane *pane);
int32_t rune_win_input_pane_take_wake(RuneWinInputPane *pane);

#ifdef __cplusplus
}
#endif
