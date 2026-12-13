#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Blocking transport for the process-scoped keep-awake workers only.
typedef struct RuneLinuxSleepHold RuneLinuxSleepHold;
RuneLinuxSleepHold *rune_linux_sleep_hold_acquire(bool display, const char *app, const char *reason);
void rune_linux_sleep_hold_release(RuneLinuxSleepHold *hold);

#ifdef __cplusplus
}
#endif
