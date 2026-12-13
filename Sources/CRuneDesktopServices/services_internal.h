#ifndef RUNE_DESKTOP_SERVICES_INTERNAL_H
#define RUNE_DESKTOP_SERVICES_INTERNAL_H
#include "RuneDesktopServices.h"
#include <stdlib.h>
#include <string.h>

#define RUNE_CLIPBOARD_LIMIT (64u * 1024u * 1024u)
#define RUNE_CLIPBOARD_TYPES 256u
#define RUNE_RGBA "application/x-rune-windows-rgba8"
#define RUNE_PLAIN "text/plain;charset=utf-8"
#define RUNE_CONCEALED "org.nspasteboard.ConcealedType"
struct RuneMimeEntry {
    char *type;
    uint8_t *bytes;
    size_t length;
#if defined(__linux__) && !defined(__ANDROID__)
    RuneMimeOutput *provider;
#endif
};
struct RuneMimeData {
    struct RuneMimeEntry *entries;
    size_t count, total;
#if defined(__linux__) && !defined(__ANDROID__)
    char *save_name;
    RuneDirectSave save;
    RuneMimeDispose dispose;
    void *context;
#endif
};
#if defined(__linux__) && !defined(__ANDROID__)
RuneMimeOutput *rune_mime_retain_provider(RuneMimeOutput *);
void rune_mime_release_provider(RuneMimeOutput *);
const uint8_t *rune_mime_resolve(RuneMimeOutput *, size_t *length);
#endif
#if defined(__linux__) && !defined(__ANDROID__)
struct RunePortalPicker {
    char *parent, *app_id, *error;
    struct _GCancellable *cancel;
};
#endif
struct RuneDesktopPicker {
    RuneMimeData *filters;
    char **paths;
    size_t selected_filter;
    uintptr_t parent;
    int standalone;
    size_t count;
    // Set when the dialog must not record its choice in Recent files (bf6dd2573).
    int dont_add_to_recent;
    char *confirm_label;
    char *name_field_label;
    // UTF-8 extension a Save dialog appends when the user types none (bf6dd2573), or NULL.
    char *default_extension;
};
int rune_picker_add_path(RuneDesktopPicker *, const char *);
const struct RuneMimeEntry *rune_mime_find(const RuneMimeData *, const char *);
#endif
