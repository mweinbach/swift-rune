#include "services_internal.h"

#if defined(__linux__) && !defined(__ANDROID__)
#include <pthread.h>
#include <stdatomic.h>

/* A Wayland pipe may still be writing when the UI has discarded its offer. */
struct RuneMimeOutput {
    atomic_uint refs;
    pthread_mutex_t lock;
    RuneMimeProvide provide;
    RuneMimeDispose dispose;
    void *context;
    uint8_t *bytes;
    size_t length, limit;
};
RuneMimeOutput *rune_mime_retain_provider(RuneMimeOutput *output) {
    if (output) atomic_fetch_add_explicit(&output->refs, 1, memory_order_relaxed);
    return output;
}
void rune_mime_release_provider(RuneMimeOutput *output) {
    if (!output || atomic_fetch_sub_explicit(&output->refs, 1, memory_order_acq_rel) != 1) return;
    if (output->dispose) output->dispose(output->context);
    pthread_mutex_destroy(&output->lock);
    free(output->bytes);
    free(output);
}
int rune_mime_add_provider(RuneMimeData *list, const char *type, void *context,
                           RuneMimeProvide provide, RuneMimeDispose dispose) {
    if (!list || !provide || !dispose) return 0;
    RuneMimeOutput *output = calloc(1, sizeof(*output));
    if (!output) return 0;
    pthread_mutexattr_t attr;
    if (pthread_mutexattr_init(&attr)) { free(output); return 0; }
    /* A producer may itself probe its offer. Recursive reads see an
       unavailable value until supply, never a second provider invocation. */
    int failed = pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE) ||
                 pthread_mutex_init(&output->lock, &attr);
    pthread_mutexattr_destroy(&attr);
    if (failed) { free(output); return 0; }
    atomic_init(&output->refs, 1);
    if (!rune_mime_add(list, type, NULL, 0)) {
        rune_mime_release_provider(output);
        return 0;
    }
    output->provide = provide;
    output->dispose = dispose;
    output->context = context;
    output->limit = RUNE_CLIPBOARD_LIMIT - list->total;
    list->entries[list->count - 1].provider = output;
    return 1;
}
int rune_mime_supply(RuneMimeOutput *output, const uint8_t *bytes, size_t length) {
    if (!output || output->bytes || (!bytes && length) || length > output->limit) return 0;
    output->bytes = malloc(length + 1);
    if (!output->bytes) return 0;
    if (length) memcpy(output->bytes, bytes, length);
    output->bytes[length] = 0;
    output->length = length;
    return 1;
}
const uint8_t *rune_mime_resolve(RuneMimeOutput *output, size_t *length) {
    pthread_mutex_lock(&output->lock);
    if (output->provide) {
        RuneMimeProvide callback = output->provide;
        output->provide = NULL;
        callback(output->context, output);
        output->dispose(output->context);
        output->dispose = NULL;
        output->context = NULL;
    }
    *length = output->length;
    const uint8_t *bytes = output->bytes;
    pthread_mutex_unlock(&output->lock);
    return bytes;
}
int rune_mime_direct_save(RuneMimeData *list, const char *name, void *context,
                          RuneDirectSave save, RuneMimeDispose dispose) {
    if (!list || list->save || !name || !*name || !save || !dispose) return 0;
    size_t length = strlen(name);
    if (length > 1024 || !(list->save_name = malloc(length + 1))) return 0;
    memcpy(list->save_name, name, length + 1);
    list->save = save;
    list->context = context;
    list->dispose = dispose;
    return 1;
}
#endif

RuneMimeData *rune_mime_create(void) { return calloc(1, sizeof(RuneMimeData)); }
void rune_mime_free(RuneMimeData *list) {
    if (!list) return;
    for (size_t i = 0; i < list->count; ++i) {
        free(list->entries[i].type);
        free(list->entries[i].bytes);
#if defined(__linux__) && !defined(__ANDROID__)
        rune_mime_release_provider(list->entries[i].provider);
#endif
    }
#if defined(__linux__) && !defined(__ANDROID__)
    if (list->dispose) list->dispose(list->context);
    free(list->save_name);
#endif
    free(list->entries);
    free(list);
}

int rune_mime_add(RuneMimeData *list, const char *type, const uint8_t *bytes, size_t length) {
    if (!list || !type || !*type || (!bytes && length) || list->count >= RUNE_CLIPBOARD_TYPES) return 0;
    int bitmap = 0;
#ifdef _WIN32
    /* Win32 publishes PNG plus an uncompressed DIB. Bound the one internal
       bitmap separately so it cannot consume the budget for text and PNG. */
    bitmap = !strcmp(type, RUNE_RGBA);
    if (bitmap && (rune_mime_find(list, type) || length < 8 ||
                   length > (size_t)RUNE_BITMAP_PIXELS * 4 + 8)) return 0;
#endif
    if (!bitmap && length > RUNE_CLIPBOARD_LIMIT - list->total) return 0;
    size_t name_len = strlen(type);
    if (name_len > 1024) return 0;
    char *name = malloc(name_len + 1);
    uint8_t *value = malloc(length + 1);
    if (!name || !value) { free(name); free(value); return 0; }
    memcpy(name, type, name_len + 1);
    if (length) memcpy(value, bytes, length);
    value[length] = 0;
    struct RuneMimeEntry *entries = realloc(list->entries, (list->count + 1) * sizeof(*entries));
    if (!entries) { free(name); free(value); return 0; }
    list->entries = entries;
    struct RuneMimeEntry *entry = &entries[list->count++];
    memset(entry, 0, sizeof(*entry));
    entry->type = name;
    entry->bytes = value;
    entry->length = length;
    if (!bitmap) list->total += length;
    return 1;
}
const struct RuneMimeEntry *rune_mime_find(const RuneMimeData *list, const char *type) {
    for (size_t i = 0; list && i < list->count; ++i)
        if (!strcmp(list->entries[i].type, type)) return &list->entries[i];
    return NULL;
}
size_t rune_mime_count(const RuneMimeData *list) { return list ? list->count : 0; }
const char *rune_mime_type(const RuneMimeData *list, size_t i) {
    return list && i < list->count ? list->entries[i].type : NULL;
}
const uint8_t *rune_mime_bytes(const RuneMimeData *list, size_t i, size_t *length) {
    if (!list || i >= list->count || !length) return NULL;
#if defined(__linux__) && !defined(__ANDROID__)
    if (list->entries[i].provider) return rune_mime_resolve(list->entries[i].provider, length);
#endif
    *length = list->entries[i].length;
    return list->entries[i].bytes;
}
RuneDesktopPicker *rune_picker_create(void) {
    RuneDesktopPicker *picker = calloc(1, sizeof(*picker));
    if (picker && !(picker->filters = rune_mime_create())) { free(picker); return NULL; }
    return picker;
}
void rune_picker_free(RuneDesktopPicker *picker) {
    if (!picker) return;
    for (size_t i = 0; i < picker->count; ++i) free(picker->paths[i]);
    free(picker->paths);
    free(picker->confirm_label);
    free(picker->name_field_label);
    free(picker->default_extension);
    rune_mime_free(picker->filters);
    free(picker);
}
int rune_picker_filter(RuneDesktopPicker *picker, const char *name, const char *patterns) {
    return picker && patterns && rune_mime_add(picker->filters, name, (const uint8_t *)patterns, strlen(patterns));
}
void rune_picker_add_to_recent(RuneDesktopPicker *picker, int add) {
    if (picker) picker->dont_add_to_recent = !add;
}
static int picker_string(char **field, const char *value) {
    char *copy = NULL;
    if (value && *value) {
        size_t size = strlen(value) + 1;
        copy = malloc(size);
        if (!copy) return 0;
        memcpy(copy, value, size);
    }
    free(*field);
    *field = copy;
    return 1;
}
int rune_picker_labels(RuneDesktopPicker *picker, const char *confirm, const char *name_field) {
    return picker && picker_string(&picker->confirm_label, confirm) &&
        picker_string(&picker->name_field_label, name_field);
}
int rune_picker_default_extension(RuneDesktopPicker *picker, const char *extension) {
    return picker && picker_string(&picker->default_extension, extension);
}
int rune_picker_add_path(RuneDesktopPicker *picker, const char *path) {
    if (!picker || !path || picker->count >= 65536) return 0;
    char *copy = malloc(strlen(path) + 1);
    if (!copy) return 0;
    strcpy(copy, path);
    char **paths = realloc(picker->paths, (picker->count + 1) * sizeof(*paths));
    if (!paths) { free(copy); return 0; }
    picker->paths = paths;
    paths[picker->count++] = copy;
    return 1;
}
size_t rune_picker_selected_filter(const RuneDesktopPicker *picker) {
    return picker ? picker->selected_filter : 0;
}
size_t rune_picker_count(const RuneDesktopPicker *picker) { return picker ? picker->count : 0; }
const char *rune_picker_path(const RuneDesktopPicker *picker, size_t i) {
    return picker && i < picker->count ? picker->paths[i] : NULL;
}
