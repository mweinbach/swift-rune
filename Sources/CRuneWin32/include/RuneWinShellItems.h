#ifndef RUNE_WIN_SHELL_ITEMS_H
#define RUNE_WIN_SHELL_ITEMS_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneWinTraySpec RuneWinTraySpec;
typedef struct RuneWinTray RuneWinTray;
typedef void (*RuneWinTrayEvent)(void *context, const uint16_t *item_id);
typedef void (*RuneWinTrayRelease)(void *context);
RuneWinTraySpec *rune_win_tray_spec(const uint16_t *tooltip, const uint8_t *rgba, uint32_t width, uint32_t height);
RuneWinTraySpec *rune_win_tray_spec_keeping_icon(const uint16_t *tooltip);
void rune_win_tray_item(RuneWinTraySpec *, const uint16_t *id, const uint16_t *label, int enabled);
void rune_win_tray_item_with_flags(RuneWinTraySpec *, const uint16_t *id, const uint16_t *label,
                                   int enabled, uint32_t flags);
typedef void (*RuneWinTrayStatus)(void *context, int32_t status);
void rune_win_tray_options(RuneWinTraySpec *, int menu_on_primary, RuneWinTrayStatus status);
void rune_win_tray_target_size(uint32_t *width, uint32_t *height);
void rune_win_tray_node(RuneWinTraySpec *, uint32_t depth, const uint16_t *id, const uint16_t *label,
                        int enabled, uint32_t flags);
int rune_win_tray_host_shown(RuneWinTray *);
int rune_win_tray_rect(RuneWinTray *, int32_t *xywh);
// Open consumes the spec and context on all paths. A null event id means primary activation.
RuneWinTray *rune_win_tray_open(RuneWinTraySpec *, void *context, RuneWinTrayEvent, RuneWinTrayRelease, uint32_t *error);
void rune_win_tray_update(RuneWinTray *, RuneWinTraySpec *);
void rune_win_tray_close(RuneWinTray *);
void rune_win_trays_remove_all(void);

// A draft stays on one worker thread. Begin and dispose balance its COM apartment.
typedef struct RuneWinJumpDraft RuneWinJumpDraft;
int32_t rune_win_jump_begin(RuneWinJumpDraft **draft, const uint16_t *lead);
int32_t rune_win_jump_item(RuneWinJumpDraft *, const uint16_t *title, const uint16_t *argument, const uint16_t *description);
int32_t rune_win_jump_category(RuneWinJumpDraft *, const uint16_t *name);
int32_t rune_win_jump_commit(RuneWinJumpDraft *);
/* After a successful commit, privacy-filtered and removed destinations are excluded. */
uint64_t rune_win_jump_count(const RuneWinJumpDraft *);
void rune_win_jump_dispose(RuneWinJumpDraft *);
#ifdef __cplusplus
}
#endif
#endif
