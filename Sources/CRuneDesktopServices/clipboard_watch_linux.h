#ifndef RUNE_CLIPBOARD_WATCH_LINUX_H
#define RUNE_CLIPBOARD_WATCH_LINUX_H
#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneClipboardWatch.h"
#include <glib.h>

struct RuneClipboardWatch {
    int stop_fd;
    uint64_t session;
    RuneClipboardChanged changed;
    gint stopped, references;
    GMutex lock;
    GCond ready;
    enum { STARTING, LISTENING, FOCUSED, FAILED } state;
    uint64_t initial_revision;
    GHashTable *selections;
};

gboolean rune_clipboard_watch_listening(RuneClipboardWatch *watch, gboolean focused);
void rune_clipboard_watch_changed(RuneClipboardWatch *watch);
gboolean rune_clipboard_watch_wayland(RuneClipboardWatch *watch);
#endif
#endif
