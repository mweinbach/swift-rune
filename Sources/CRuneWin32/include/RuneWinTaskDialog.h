#ifndef RUNE_WIN_TASK_DIALOG_H
#define RUNE_WIN_TASK_DIALOG_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// UTF-16 strings, each terminated by one NUL, in title/instruction/detail/button order.
// Bits 0..2 indicate which optional strings are encoded. Button IDs follow in parallel.
int32_t rune_win_task_dialog(const uint16_t *text, uint32_t length, uint32_t fields,
                             const int32_t *ids, uint32_t count, int32_t default_button,
                             int32_t icon, int32_t cancel, int32_t *pressed);

#ifdef __cplusplus
}
#endif

#endif
