// Build with cc XkbText.c $(pkg-config --cflags --libs glib-2.0 xkbcommon)
#include "../../../Sources/CRuneLinux/LinuxXkbText.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static int fill(void *data, xkb_keycode_t key, char *out, size_t length) {
    (void)key;
    return data ? snprintf(out, length, "%s", (char *)data) : -1;
}

int main(void) {
    RuneXkbText out;
    assert(!rune_xkb_read_utf8(&out, fill, NULL, 0));
    assert(!rune_xkb_read_utf8(&out, fill, "", 0));
    assert(!rune_xkb_read_utf8(&out, fill, "\xff\xfe", 0));
    assert(!out.heap);
    for (size_t length = 63; length <= 256; ++length) {
        char source[257];
        memset(source, 'x', length);
        source[length] = 0;
        const char *value = rune_xkb_read_utf8(&out, fill, source, 0);
        assert(value && !strcmp(source, value));
        assert((length >= sizeof out.stack) == (out.heap != NULL));
        g_free(out.heap);
    }
    assert(xkb_keysym_to_utf32(XKB_KEY_q) == 'q');
    assert(!xkb_keysym_to_utf32(XKB_KEY_Shift_L));
    struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    assert(context);
    const char *keys =
        "xkb_keymap {"
        "xkb_keycodes \"test\" { minimum = 8; maximum = 255; <AD01> = 24; };"
        "xkb_types \"test\" { type \"ONE_LEVEL\" { modifiers = none; level_name[Level1] = \"Any\"; }; };"
        "xkb_compat \"test\" {};"
        "xkb_symbols \"test\" { key <AD01> { [ q ] }; };"
        "};";
    struct xkb_keymap *keymap = xkb_keymap_new_from_string(context, keys,
        XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
    assert(keymap);
    struct xkb_state *state = xkb_state_new(keymap);
    assert(state);
    assert(!strcmp(rune_xkb_read_utf8(&out, rune_xkb_key_fill, state, 24), "q"));
    assert(xkb_state_led_name_is_active(state, XKB_LED_NAME_SCROLL) <= 0);
    xkb_state_unref(state);
    xkb_keymap_unref(keymap);
    char composed[193];
    for (int i = 0; i < 96; ++i) memcpy(composed + 2 * i, "é", 2);
    composed[192] = 0;
    char spec[256];
    int bytes = snprintf(spec, sizeof spec, "<dead_acute> <a> : \"%s\"\n", composed);
    struct xkb_compose_table *table = xkb_compose_table_new_from_buffer(context, spec, bytes,
        "en_US.UTF-8", XKB_COMPOSE_FORMAT_TEXT_V1, XKB_COMPOSE_COMPILE_NO_FLAGS);
    assert(table);
    struct xkb_compose_state *compose = xkb_compose_state_new(table, XKB_COMPOSE_STATE_NO_FLAGS);
    assert(compose);
    assert(xkb_compose_state_feed(compose, XKB_KEY_dead_acute) == XKB_COMPOSE_FEED_ACCEPTED);
    assert(xkb_compose_state_feed(compose, XKB_KEY_a) == XKB_COMPOSE_FEED_ACCEPTED);
    assert(xkb_compose_state_get_status(compose) == XKB_COMPOSE_COMPOSED);
    const char *value = rune_xkb_read_utf8(&out, rune_xkb_compose_fill, compose, 0);
    assert(value && !strcmp(composed, value));
    g_free(out.heap);
    xkb_compose_state_unref(compose);
    xkb_compose_table_unref(table);
    xkb_context_unref(context);
    puts("XKB compose, UTF-8 boundaries, absent LED, and keymap tests passed");
}
