#if defined(__linux__) && !defined(__ANDROID__)
#include "selection_internal.h"
#include <stdatomic.h>

static const char *aliases[] = {RUNE_PLAIN, "UTF8_STRING", "text/plain", "STRING", "TEXT"};
static _Atomic uint64_t revisions = UINT64_C(1) << 48;

void rune_selection_changed(RuneSelection *board, int primary) {
    if (!primary) board->revision = (int64_t)atomic_fetch_add_explicit(&revisions, 1, memory_order_relaxed);
}

static int is_text(const char *name) {
    for (size_t i = 0; i < G_N_ELEMENTS(aliases); ++i)
        if (!g_ascii_strcasecmp(aliases[i], name)) return 1;
    return !g_ascii_strncasecmp(name, "text/plain;", 11);
}

static int same_mime(const char *name, const char *requested) {
    if (is_text(name) && is_text(requested)) return 1;
    size_t a = strcspn(name, ";"), b = strcspn(requested, ";");
    return a == b && !g_ascii_strncasecmp(name, requested, a);
}

const struct RuneMimeEntry *rune_selection_match(const RuneMimeData *list, const char *target) {
    if (!list || !target) return NULL;
    const struct RuneMimeEntry *exact = rune_mime_find(list, target);
    if (exact) return exact;
    const struct RuneMimeEntry *fallback = NULL;
    for (size_t i = 0; i < list->count; ++i) {
        const struct RuneMimeEntry *entry = &list->entries[i];
        if (!g_ascii_strcasecmp(entry->type, target)) return entry;
        if (!fallback && same_mime(entry->type, target)) fallback = entry;
    }
    return fallback;
}

static void add_name(RuneMimeData *names, const char *type) {
    if (!rune_mime_find(names, type)) rune_mime_add(names, type, NULL, 0);
}

void rune_selection_targets(RuneMimeData *names, const RuneMimeData *formats, int secret) {
    if (!formats) return;
    int plain = 0;
    for (size_t i = 0; i < formats->count; ++i) {
        const char *type = formats->entries[i].type;
        if (is_text(type)) plain = 1;
        add_name(names, type);
    }
    if (plain) for (size_t i = 0; i < G_N_ELEMENTS(aliases); ++i) add_name(names, aliases[i]);
    if (secret) add_name(names, RUNE_PASSWORD_HINT);
}

GBytes *rune_selection_bytes(const RuneMimeData *list, int secret, const char *target) {
    if (!strcmp(target, RUNE_PASSWORD_HINT)) return secret ? g_bytes_new_static("secret", 6) : NULL;
    const struct RuneMimeEntry *entry = rune_selection_match(list, target);
    if (!entry) return NULL;
    size_t length = entry->length;
    /* A lazy producer can synchronously inspect or replace the clipboard. */
    RuneMimeOutput *provider = rune_mime_retain_provider(entry->provider);
    const uint8_t *bytes = provider ? rune_mime_resolve(provider, &length) : entry->bytes;
    GBytes *value = bytes && length <= RUNE_TRANSFER_MAX ? g_bytes_new(bytes, length) : NULL;
    rune_mime_release_provider(provider);
    return value;
}

static RuneMimeData *clone_offer(const RuneMimeData *source) {
    if (!source || !source->count) return NULL;
    RuneMimeData *copy = rune_mime_create();
    if (!copy) return NULL;
    for (size_t i = 0; i < source->count; ++i) {
        const struct RuneMimeEntry *entry = &source->entries[i];
        if (entry->length > RUNE_TRANSFER_MAX ||
            !rune_mime_add(copy, entry->type, entry->bytes, entry->length)) {
            rune_mime_free(copy);
            return NULL;
        }
        if (entry->provider) copy->entries[i].provider = rune_mime_retain_provider(entry->provider);
    }
    return copy;
}

void rune_selection_lost(RuneSelection *board, int primary) {
    RuneMimeData *held = board->owned[primary];
    if (!held) return;
    board->owned[primary] = NULL;
    if (board->secret[primary]) {
        for (size_t i = 0; i < held->count; ++i) {
            volatile uint8_t *bytes = held->entries[i].bytes;
            for (size_t p = 0; p < held->entries[i].length; ++p) bytes[p] = 0;
        }
    }
    board->secret[primary] = 0;
    rune_selection_changed(board, primary);
    rune_mime_free(held);
}

RuneSelection *rune_selection_open(void) {
    return rune_selection_open_preferred(0);
}

RuneSelection *rune_selection_open_preferred(int window_device_ready) {
    const char *wayland = g_getenv("WAYLAND_DISPLAY"), *display = g_getenv("DISPLAY");
    RuneSelection *board = NULL;
    if ((wayland && *wayland) || g_getenv("WAYLAND_SOCKET")) board = rune_control_selection_open();
    if (board) board->data_control = 1;
    else if (!window_device_ready && display && *display) board = rune_xcb_selection_open();
    if (board) rune_selection_changed(board, 0);
    return board;
}

int rune_selection_data_control(const RuneSelection *board) {
    return board && board->data_control;
}

int rune_selection_owns(RuneSelection *board, int primary) {
    rune_selection_pump(board);
    return rune_selection_alive(board) && board->owned[!!primary] != NULL;
}

RuneMimeData *rune_selection_read_x11_primary(const char *mime) {
    const char *display = g_getenv("DISPLAY");
    if (!mime || !*mime || !display || !*display) return NULL;
    RuneSelection *reader = rune_xcb_selection_open();
    if (!reader) return NULL;
    RuneMimeData *list = rune_selection_read(reader, 1, mime, 0);
    rune_selection_close(reader);
    return list;
}

int rune_selection_alive(RuneSelection *board) {
    return board && board->ops->alive(board);
}

int rune_selection_pump(RuneSelection *board) {
    if (!rune_selection_alive(board)) return 0;
    int busy = board->ops->pump(board);
    return busy || board->owned[0] || board->owned[1];
}

void rune_selection_close(RuneSelection *board) {
    if (!board) return;
    board->ops->close(board);
    rune_selection_lost(board, 0);
    rune_selection_lost(board, 1);
    g_free(board);
}

int64_t rune_selection_revision(RuneSelection *board) {
    rune_selection_pump(board);
    return rune_selection_alive(board) ? board->revision : -1;
}

int64_t rune_selection_write(RuneSelection *board, int primary, const RuneMimeData *list, int secret) {
    if (!rune_selection_alive(board)) return -1;
    primary = !!primary;
    rune_selection_pump(board);
    RuneMimeData *copy = clone_offer(list);
    if (!copy) return -1;
    if (!board->ops->write(board, primary, copy, secret)) {
        rune_mime_free(copy);
        return -1;
    }
    rune_selection_lost(board, primary);
    board->owned[primary] = copy;
    board->secret[primary] = secret;
    rune_selection_changed(board, primary);
    return board->revision;
}

int rune_selection_clear(RuneSelection *board, int primary, int64_t expected) {
    if (!rune_selection_alive(board)) return 0;
    primary = !!primary;
    rune_selection_pump(board);
    if (expected >= 0 && (board->revision != expected || !board->owned[primary])) return 0;
    if (!board->ops->clear(board, primary)) return 0;
    rune_selection_lost(board, primary);
    return 1;
}

static void receive_one(RuneSelection *board, int primary, const char *name, RuneMimeData *result, gint64 until) {
    const RuneMimeData *local = board->owned[primary];
    size_t remaining = MIN(RUNE_CLIPBOARD_LIMIT - result->total, RUNE_TRANSFER_MAX);
    GBytes *value = local ? rune_selection_bytes(local, board->secret[primary], name)
                          : board->ops->read(board, primary, name, remaining, until);
    if (!value) return;
    gsize size = 0;
    const uint8_t *bytes = g_bytes_get_data(value, &size);
    if (size <= remaining) rune_mime_add(result, name, bytes, size);
    g_bytes_unref(value);
}

RuneMimeData *rune_selection_read(RuneSelection *board, int primary, const char *only, int names_only) {
    if (!rune_selection_alive(board)) return NULL;
    primary = !!primary;
    rune_selection_pump(board);
    RuneMimeData *names = rune_mime_create();
    if (!names) return NULL;
    if (board->owned[primary]) {
        const RuneMimeData *list = board->owned[primary];
        for (size_t i = 0; i < list->count; ++i) add_name(names, list->entries[i].type);
    } else {
        board->ops->targets(board, primary, names);
    }
    if (names_only) return names;
    RuneMimeData *result = rune_mime_create();
    gint64 until = g_get_monotonic_time() + RUNE_TRANSFER_TIMEOUT;
    if (result && only) {
        const struct RuneMimeEntry *entry = rune_selection_match(names, only);
        receive_one(board, primary, entry ? entry->type : only, result, until);
    } else if (result && names->count) {
        int has_text = 0;
        for (size_t i = 0; i < names->count && g_get_monotonic_time() < until; ++i) {
            const char *name = names->entries[i].type;
            if (has_text && is_text(name)) continue;
            size_t before = result->count;
            receive_one(board, primary, name, result, until);
            if (result->count > before && is_text(name)) has_text = 1;
        }
    } else if (result) {
        for (size_t i = 0; !result->count && i < G_N_ELEMENTS(aliases) && g_get_monotonic_time() < until; ++i)
            receive_one(board, primary, aliases[i], result, until);
    }
    rune_mime_free(names);
    return result;
}
#endif
