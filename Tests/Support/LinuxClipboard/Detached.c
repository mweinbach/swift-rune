/* Two real connections and no SDL/GTK host. Exercise transfers while an
   owner remains alive, as it would between calls to clipboardReadFormat. */
#include "RuneDesktopServices.h"
#include <glib.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static gint requests, releases, done;
static const char *text_mime = "text/plain;charset=utf-8";
static const char *lazy_mime = "application/x-rune-lazy";
static const char *large_mime = "application/x-rune-incr";
static const char *hint_mime = "x-kde-passwordManagerHint";
static const gsize large_size = 2 * 1024 * 1024 + 17;
static guint8 *large;

static void provide(void *context, RuneMimeOutput *output) {
    g_assert_nonnull(context);
    g_atomic_int_inc(&requests);
    g_assert_true(rune_mime_supply(output, (uint8_t *)"deferred", 8));
}

static void dispose(void *context) {
    g_assert_nonnull(context);
    g_atomic_int_inc(&releases);
}

static RuneMimeData *payload(const char *text) {
    RuneMimeData *list = rune_mime_create();
    g_assert_true(rune_mime_add(list, text_mime, (const uint8_t *)text, strlen(text)));
    return list;
}

static void match(RuneSelection *board, int primary, const char *mime, const void *expected, size_t expected_len) {
    RuneMimeData *list = rune_selection_read(board, primary, mime, 0);
    g_assert_cmpuint(rune_mime_count(list), ==, 1);
    size_t len = 0;
    const uint8_t *bytes = rune_mime_bytes(list, 0, &len);
    g_assert_cmpmem(bytes, len, expected, expected_len);
    rune_mime_free(list);
}

static gpointer read_on_other_connection(gpointer unused) {
    (void)unused;
    RuneSelection *reader = rune_selection_open();
    g_assert_nonnull(reader);
    RuneMimeData *names = rune_selection_read(reader, 0, NULL, 1);
    gboolean saw_large = FALSE, saw_lazy = FALSE;
    for (size_t i = 0; i < rune_mime_count(names); ++i) {
        const char *name = rune_mime_type(names, i);
        if (!strcmp(name, large_mime)) saw_large = TRUE;
        if (!strcmp(name, lazy_mime)) saw_lazy = TRUE;
    }
    g_assert_true(saw_large && saw_lazy);
    rune_mime_free(names);
    g_assert_cmpint(g_atomic_int_get(&requests), ==, 0);
    match(reader, 0, "text/plain", "hello", 5);
    match(reader, 1, text_mime, "primary", 7);
#ifndef RUNE_PRIVATE_WAYLAND_TEST
    RuneMimeData *one = rune_selection_read_x11_primary(text_mime);
    size_t length = 0;
    const uint8_t *primary = rune_mime_bytes(one, 0, &length);
    g_assert_cmpmem(primary, length, "primary", 7);
    rune_mime_free(one);
#endif
    match(reader, 0, hint_mime, "secret", 6);
    match(reader, 0, large_mime, large, large_size);
    g_assert_cmpint(g_atomic_int_get(&requests), ==, 0);
    match(reader, 0, lazy_mime, "deferred", 8);
    match(reader, 0, lazy_mime, "deferred", 8);
    g_assert_cmpint(g_atomic_int_get(&requests), ==, 1);
    g_assert_cmpint(g_atomic_int_get(&releases), ==, 1);
    RuneMimeData *next = payload("replacement");
    gint64 generation = rune_selection_write(reader, 0, next, 0);
    rune_mime_free(next);
    g_assert_cmpint(generation, >=, 0);
    g_atomic_int_set(&done, 1);
    while (g_atomic_int_get(&done) != 2) {
        rune_selection_pump(reader);
        g_usleep(500);
    }
    match(reader, 0, text_mime, "replacement", 11);
    g_assert_true(rune_selection_clear(reader, 0, generation));
    rune_selection_close(reader);
    return NULL;
}

int rune_detached_selection_test(void) {
#ifdef RUNE_PRIVATE_WAYLAND_TEST
    RuneSelection *owner = rune_selection_open_preferred(1);
    g_assert_true(rune_selection_data_control(owner));
#else
    /* A live window device outranks DISPLAY on a mixed backend. */
    g_assert_null(rune_selection_open_preferred(1));
    RuneSelection *owner = rune_selection_open();
    g_assert_false(rune_selection_data_control(owner));
#endif
    g_assert_nonnull(owner);
    RuneMimeData *list = payload("hello");
    large = g_malloc(large_size);
    for (gsize i = 0; i < large_size; ++i) large[i] = (uint8_t)(i ^ (i >> 7));
    g_assert_true(rune_mime_add(list, large_mime, large, large_size));
    g_assert_true(rune_mime_add_provider(list, lazy_mime, &requests, provide, dispose));
    gint64 generation = rune_selection_write(owner, 0, list, 1);
    g_assert_cmpint(generation, >=, 0);
    rune_mime_free(list);
    list = payload("primary");
    g_assert_true(rune_selection_owns(owner, 0));
    g_assert_false(rune_selection_clear(owner, 0, generation + 1));
    g_assert_true(rune_selection_owns(owner, 0));
    g_assert_cmpint(rune_selection_write(owner, 1, list, 0), >=, 0);
    rune_mime_free(list);
    GThread *client = g_thread_new("rune-other", read_on_other_connection, NULL);
    gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
    while (!g_atomic_int_get(&done) || rune_selection_revision(owner) == generation) {
        rune_selection_pump(owner);
        g_usleep(500);
        g_assert_cmpint(g_get_monotonic_time(), <, deadline);
    }
    g_assert_false(rune_selection_owns(owner, 0));
    g_assert_true(rune_selection_owns(owner, 1));
    g_assert_false(rune_selection_clear(owner, 0, generation));
    match(owner, 0, text_mime, "replacement", 11);
    match(owner, 1, "text/plain", "primary", 7);
    g_assert_true(rune_selection_clear(owner, 1, -1));
    g_atomic_int_set(&done, 2);
    g_thread_join(client);
    rune_selection_close(owner);
    g_free(large);
    puts("Detached native clipboard transfer passed");
    return 0;
}

#ifndef RUNE_PRIVATE_WAYLAND_TEST
int main(void) { return rune_detached_selection_test(); }
#endif
