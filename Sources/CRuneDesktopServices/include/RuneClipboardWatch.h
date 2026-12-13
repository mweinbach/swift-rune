#ifndef RUNE_CLIPBOARD_WATCH_H
#define RUNE_CLIPBOARD_WATCH_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* Metadata only. A session number guards late callbacks after unsubscription.
   The callback may unsubscribe itself, and never runs with a watcher lock held. */
typedef struct RuneClipboardWatch RuneClipboardWatch;
typedef void (*RuneClipboardChanged)(uint64_t session, uint64_t revision);
RuneClipboardWatch *rune_clipboard_watch_start(uint64_t session, RuneClipboardChanged changed,
                                                uint64_t *initial_revision);
void rune_clipboard_watch_stop(RuneClipboardWatch *watch);

#if defined(__linux__) && !defined(__ANDROID__)
/* Unlike ownership checks for conceal/wipe, this public revision is present
   only while a native listener is active and survives stop/start cycles. */
int rune_clipboard_watch_revision(uint64_t *revision);
void rune_clipboard_watch_focused_selection(uint32_t seat_id, int has_offer);
#endif

#ifdef __cplusplus
}
#endif
#endif
