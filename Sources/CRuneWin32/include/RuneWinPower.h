#ifndef RUNE_WIN_POWER_H
#define RUNE_WIN_POWER_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
typedef struct RuneWinPower RuneWinPower;
typedef void (*RuneWinPowerSignal)(void *context, int32_t session, uintptr_t code, int32_t automatic);
typedef void (*RuneWinPowerDrop)(void *context);
/* Successful registration owns context until drop. Start on the GUI thread. */
RuneWinPower *rune_win_power_start(void *context, RuneWinPowerSignal signal, RuneWinPowerDrop drop);
void rune_win_power_stop(RuneWinPower *watch);
/* Read current time after LASTINPUTINFO. Both ticks use the same 32-bit clock. */
int32_t rune_win_idle_ticks(uint32_t *now_ms, uint32_t *last_input_ms);
#ifdef __cplusplus
}
#endif
#endif
