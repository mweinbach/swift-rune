#ifndef C_RUNE_LINUX_A11Y_H
#define C_RUNE_LINUX_A11Y_H

#include <stdint.h>

typedef struct RuneA11yWindow RuneA11yWindow;
typedef void (*RuneA11yWake)(void *);
/* Shared by the GTK and accessibility hosts to interrupt SDL's native wait. */
typedef struct RuneGLibWatch RuneGLibWatch;
RuneGLibWatch *rune_glib_watch_new(RuneA11yWake wake, void *context);
void rune_glib_watch_arm(RuneGLibWatch *);
void rune_glib_watch_free(RuneGLibWatch *);
typedef void (*RuneA11yAction)(void *, const char *target, int kind, const char *text, double number, int start, int end);

enum {
    RUNE_AX_PRESS = 1, RUNE_AX_FOCUS = 2, RUNE_AX_INCREMENT = 4, RUNE_AX_DECREMENT = 8,
    RUNE_AX_SET_TEXT = 16, RUNE_AX_SET_NUMBER = 32, RUNE_AX_SELECT_TEXT = 64, RUNE_AX_REPLACE_TEXT = 128,
    RUNE_AX_SCROLL_INTO_VIEW = 256, RUNE_AX_SHOW_CONTEXT_MENU = 512
};
enum {
    RUNE_AX_DISABLED = 1 << 0, RUNE_AX_FOCUSABLE = 1 << 1, RUNE_AX_FOCUSED = 1 << 2,
    RUNE_AX_CHECKABLE = 1 << 3, RUNE_AX_CHECKED = 1 << 4, RUNE_AX_MIXED = 1 << 5,
    RUNE_AX_SELECTABLE = 1 << 6, RUNE_AX_SELECTED = 1 << 7, RUNE_AX_EXPANDABLE = 1 << 8,
    RUNE_AX_EXPANDED = 1 << 9, RUNE_AX_READ_ONLY = 1 << 10, RUNE_AX_BUSY = 1 << 11,
    RUNE_AX_INVALID = 1 << 12, RUNE_AX_MODAL = 1 << 13, RUNE_AX_OFFSCREEN = 1 << 14,
    RUNE_AX_RANGE = 1 << 15
};

typedef struct {
    int x, y, width, height;
    /* Unicode scalar offsets, -1 for fields whose selection is unavailable. */
    int anchor, caret;
    uint32_t state, actions;
    double value, minimum, maximum, step;
    /* 0-based heading/outline level, -1 if unspecified. */
    int32_t level;
    /* 0-based table cell position (-1 if unspecified) and 1-based spans (<= 0 defaults to 1). */
    int32_t row_index, column_index, row_span, column_span;
} RuneA11yProperties;

/* Scalar indices refer to the original UTF-8 string. Coordinates are logical pixels in
   the Rune window. Fully clipped graphemes retain their logical ranges and visual line. */
typedef struct {
    int32_t start, end, line;
    double x, y, width, height;
} RuneA11yTextCell;

/* Calls run on the SDL host thread. Only wake is called on a background poll thread. */
/* Reserve the application root before SDL's Wayland decoration plugin loads GTK.
   Returns zero if the application already belongs to another toolkit. */
int rune_ax_prepare(const char *title);
RuneA11yWindow *rune_ax_open(const char *title, int visible, RuneA11yWake wake, void *context);
/* The desktop setting, an attached reader, or an AT-SPI event listener requires a tree.
   The optional projection callback runs on the host thread before answering the first
   reader request so a parked window can expose its current layout immediately. */
int rune_ax_is_active(RuneA11yWindow *);
void rune_ax_set_projection_callback(RuneA11yWindow *, RuneA11yWake callback, void *context);
void rune_ax_visible(RuneA11yWindow *, int visible);
/* Add/remove another toolkit's native AtkObject from the shared application root. */
void rune_ax_toolkit_window(void *accessible, int visible);
RuneA11yWindow *rune_ax_open_overlay(const char *title, int visible, RuneA11yWake wake, void *context);
void rune_ax_take_requests(RuneA11yWindow *, RuneA11yAction consume, void *context);
void rune_ax_pump(RuneA11yWindow *, RuneA11yAction consume, void *context);
void rune_ax_begin(RuneA11yWindow *, const char *title, int x, int y, int width, int height, int focused);
void rune_ax_node(RuneA11yWindow *, const char *key, const char *parent_key, int index,
                  const char *target, const char *role, const char *name, const char *help,
                  const char *value_text, const char *shortcut, RuneA11yProperties properties);
/* Window-relative extents and visibility for an existing node. Both sparse calls ignore missing keys. */
void rune_ax_geometry(RuneA11yWindow *, const char *key, int x, int y, int width, int height, int offscreen);
void rune_ax_remove(RuneA11yWindow *, const char *key);
/* Sorted pairs of Unicode scalar offsets, end exclusive. */
void rune_ax_text_spelling(RuneA11yWindow *, const char *key, const int32_t *pairs, int count);
void rune_ax_text_geometry(RuneA11yWindow *, const char *key, const RuneA11yTextCell *cells, int count);
void rune_ax_end(RuneA11yWindow *);
void rune_ax_announce(RuneA11yWindow *, const char *text, int assertive);
void rune_ax_close(RuneA11yWindow *);
#endif
