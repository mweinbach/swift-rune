#pragma once

#include <glib.h>
#include <xkbcommon/xkbcommon.h>
#include <xkbcommon/xkbcommon-compose.h>

/* xkb_state_key_get_utf8 and the compose variant return the required byte
 * count, excluding the terminator. A compose sequence may expand beyond a
 * single scalar or a small fixed buffer. Normal keys need no heap scratch. */
typedef int (*RuneXkbFill)(void *, xkb_keycode_t, char *, size_t);
typedef struct {
    char stack[64];
    char *heap;
} RuneXkbText;

static inline int rune_xkb_compose_fill(void *state, xkb_keycode_t unused, char *text, size_t size) {
    (void)unused;
    return xkb_compose_state_get_utf8(state, text, size);
}
static inline int rune_xkb_key_fill(void *state, xkb_keycode_t key, char *text, size_t size) {
    return xkb_state_key_get_utf8(state, key, text, size);
}
static inline const char *rune_xkb_read_utf8(RuneXkbText *result, RuneXkbFill fill,
                                              void *data, xkb_keycode_t key) {
    result->heap = NULL;
    int count = fill(data, key, result->stack, sizeof result->stack);
    if (count <= 0) return NULL;
    char *text = result->stack;
    if ((size_t)count >= sizeof result->stack) {
        size_t size = (size_t)count + 1;
        result->heap = text = g_try_malloc(size);
        if (!text) return NULL;
        int written = fill(data, key, text, size);
        if (written <= 0 || written > count) {
            g_clear_pointer(&result->heap, g_free);
            return NULL;
        }
        count = written;
    }
    if (!g_utf8_validate(text, count, NULL)) {
        g_clear_pointer(&result->heap, g_free);
        return NULL;
    }
    text[count] = 0;
    return text;
}
