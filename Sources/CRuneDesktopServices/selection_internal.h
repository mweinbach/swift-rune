#ifndef RUNE_SELECTION_INTERNAL_H
#define RUNE_SELECTION_INTERNAL_H
#include "services_internal.h"
#include <glib.h>
#define RUNE_TRANSFER_MAX (32u * 1024u * 1024u)
#define RUNE_TRANSFER_TIMEOUT (2 * G_TIME_SPAN_SECOND)
#define RUNE_PASSWORD_HINT "x-kde-passwordManagerHint"

/* Backends expose normalized offers. Wire-specific aliases are appended only
   to outbound TARGETS / offer messages, leaving the producer's order intact. */
struct RuneSelectionOps {
    int (*alive)(RuneSelection *);
    int (*pump)(RuneSelection *);
    void (*close)(RuneSelection *);
    int (*write)(RuneSelection *, int, const RuneMimeData *, int);
    int (*clear)(RuneSelection *, int);
    void (*targets)(RuneSelection *, int, RuneMimeData *);
    GBytes *(*read)(RuneSelection *, int, const char *, size_t, gint64);
};

struct RuneSelection {
    const struct RuneSelectionOps *ops;
    RuneMimeData *owned[2];
    int secret[2];
    int64_t revision;
    int data_control;
};

RuneSelection *rune_xcb_selection_open(void);
RuneSelection *rune_control_selection_open(void);
void rune_selection_changed(RuneSelection *, int);
void rune_selection_lost(RuneSelection *, int);
void rune_selection_targets(RuneMimeData *names, const RuneMimeData *formats, int secret);
const struct RuneMimeEntry *rune_selection_match(const RuneMimeData *, const char *);
GBytes *rune_selection_bytes(const RuneMimeData *, int, const char *);
#endif
