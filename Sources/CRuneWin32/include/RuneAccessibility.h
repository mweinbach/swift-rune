#ifndef RUNE_WINDOWS_ACCESSIBILITY_H
#define RUNE_WINDOWS_ACCESSIBILITY_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneUiaHost RuneUiaHost;
enum RuneUiaAction {
    RUNE_UIA_PRESS = 1, RUNE_UIA_FOCUS, RUNE_UIA_SET_TEXT, RUNE_UIA_SET_NUMBER,
    RUNE_UIA_EXPAND, RUNE_UIA_COLLAPSE, RUNE_UIA_SELECT, RUNE_UIA_SCROLL_INTO_VIEW,
    RUNE_UIA_SHOW_CONTEXT_MENU
};
typedef struct RuneUiaScrollAxis {
    double offset, minimum, maximum, viewport; /* document points, including subpixels */
    uint8_t decrement, increment, settable;
} RuneUiaScrollAxis;
typedef struct RuneUiaScrollRequest {
    int32_t id;
    int8_t x_steps, y_steps; /* ±1 line, ±2 page, 0 unchanged */
    uint8_t set_x, set_y;    /* explicit offsets from SetScrollPercent */
    double x, y;
} RuneUiaScrollRequest;
typedef struct RuneUiaTextCell {
    int32_t start, end, line;    /* UTF-16 offsets and zero-based visual line */
    double x, y, width, height; /* client pixels, clipped to the field */
    uint8_t rtl;
    double hit_midpoint;        /* midpoint of the full glyph advance before clipping */
    uint8_t has_hit_midpoint;
} RuneUiaTextCell;
typedef struct RuneUiaNode {
    int32_t id, parent;
    double x, y, width, height;
    double minimum, maximum, number, step;
    uint8_t focused, focusable, disabled, secure, read_only, pressable, settable, has_range;
    int8_t toggle; /* -1 if unavailable, otherwise UIA ToggleState */
    int8_t selected, expanded; /* -1 if unspecified */
    int32_t level, position, size_of_set; /* one-based, zero if unspecified */
    int32_t row_count, column_count; /* -1 if unspecified */
    int32_t row_index, column_index; /* zero-based, -1 if unspecified */
    int32_t row_span, column_span;   /* one-based, <= 0 defaults to 1 */
    int8_t live;   /* 0 = off, 1 = polite, 2 = assertive */
    uint8_t scroll_item;
    uint8_t modal;
    uint8_t context_menu;
} RuneUiaNode;

RuneUiaHost *rune_uia_attach(void *hwnd);
/* First UIA request on the window thread. Publish the current tree before returning the provider. */
void rune_uia_on_demand(RuneUiaHost *host, void *context, void (*activate)(void *));
void rune_uia_detach(RuneUiaHost *host);
int rune_uia_active(const RuneUiaHost *host);
/* Window-thread probe. A newer WM_GETOBJECT, UIA client or retained COM
   provider keeps the active tree alive. */
uint64_t rune_uia_request_generation(const RuneUiaHost *host);
int rune_uia_try_deactivate_idle(RuneUiaHost *host, uint64_t generation);
void rune_uia_begin(RuneUiaHost *host, const char *title);
void rune_uia_add(RuneUiaHost *host, RuneUiaNode node, const char *key, const char *role,
                  const char *name, const char *help, const char *value, const char *shortcut);
/* Shaped text supplies grapheme insertion points. Without runs pass NULL/0 to use Unicode scalars. */
void rune_uia_set_scroll(RuneUiaHost *host, int32_t id, RuneUiaScrollAxis horizontal, RuneUiaScrollAxis vertical);
int rune_uia_pop_scroll(RuneUiaHost *host, RuneUiaScrollRequest *request);
void rune_uia_text_model(RuneUiaHost *host, int32_t id, int32_t anchor, int32_t focus,
                         const uint16_t *text, int32_t length, const int32_t *graphemes, int32_t count);
/* Fills UTF-16 word-boundary flags on demand from a UI Automation client thread. */
typedef void (*RuneUiaWordBreaks)(const uint16_t *text, int32_t length, uint8_t *flags);
// Sorted pairs of UTF-16 insertion offsets in the exposed document.
void rune_uia_text_spelling(RuneUiaHost *host, int32_t id, const int32_t *pairs, int32_t count);
void rune_uia_text_geometry(RuneUiaHost *host, int32_t id, const RuneUiaTextCell *cells, int32_t count,
                            RuneUiaWordBreaks word_breaks);
int rune_uia_pop_text_selection(RuneUiaHost *host, int32_t *id, int32_t *start, int32_t *end, char **expected, int32_t *byteCount);
// Without a staged tree, reconcile HWND focus and flush a deferred WM_GETOBJECT publication.
void rune_uia_commit(RuneUiaHost *host);
/* The paced host sends targeted UIA events immediately, retaining these root
   changes for a settled turn. Existing native embedders can still use commit. */
enum RuneUiaRootEvent { RUNE_UIA_ROOT_REORDER = 1, RUNE_UIA_ROOT_MOVED = 2 };
uint32_t rune_uia_commit_changes(RuneUiaHost *host);
void rune_uia_notify_root_changes(RuneUiaHost *host, uint32_t events);
int rune_uia_pop(RuneUiaHost *host, int32_t *id, int32_t *action, char **text, double *number);
void rune_uia_free_text(char *text);

#ifdef __cplusplus
}
#endif
#endif
