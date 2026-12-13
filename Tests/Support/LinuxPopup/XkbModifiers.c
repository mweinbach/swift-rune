/* Exercise the same forward probe as a Wayland popup, including on xkbcommon 1.7. */
#include "LinuxXkbModifiers.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    assert(context);
    struct xkb_rule_names layout = { .layout = "de" };
    struct xkb_keymap *map = xkb_keymap_new_from_names(context, &layout, XKB_KEYMAP_COMPILE_NO_FLAGS);
    assert(map);
    struct xkb_state *state = xkb_state_new(map);
    assert(state);
    RuneXkbMasks mapped = rune_xkb_keymap_masks(map);
    xkb_keycode_t rightAlt = xkb_keymap_key_by_name(map, "RALT");
    assert(rightAlt != XKB_KEYCODE_INVALID);
    xkb_state_update_key(state, rightAlt, XKB_KEY_DOWN);
    unsigned effective = xkb_state_serialize_mods(state, XKB_STATE_MODS_EFFECTIVE);
    assert(rune_xkb_virtual_bits(mapped, effective) == RuneLinuxAltGr);
    assert(rune_xkb_virtual_bits(mapped, 0) == 0);
    xkb_state_unref(state);
    xkb_keymap_unref(map);
    xkb_context_unref(context);

    const int m1 = 8, m3 = 32, m4 = 64, m5 = 128;
    RuneXkbMasks minimal = rune_xkb_resolve_masks(-1, -1, -1, -1, -1, -1, m1, m4, m5);
    assert(rune_xkb_virtual_bits(minimal, 255) == (RuneLinuxAlt | RuneLinuxSuper | RuneLinuxAltGr));
    RuneXkbMasks shared = rune_xkb_resolve_masks(m1, m4, m4, m1, m5, m1 | m3, m1, m4, m5);
    assert(rune_xkb_virtual_bits(shared, m1 | m4) == (RuneLinuxAlt | RuneLinuxSuper));
    assert(rune_xkb_virtual_bits(shared, m1 | m3) == (RuneLinuxAlt | RuneLinuxScrollLock));
    RuneXkbMasks alternate = rune_xkb_resolve_masks(0, -1, m4, m5, -1, 0, m1, m4, m5);
    assert(rune_xkb_virtual_bits(alternate, 255) == (RuneLinuxHyper | RuneLinuxXkbMeta));
    RuneXkbMasks remapped = rune_xkb_resolve_masks(-1, m4, m5, m1, m3, -1, m1, m4, m5);
    assert(rune_xkb_virtual_bits(remapped, m3) == RuneLinuxAltGr);
    assert(rune_xkb_virtual_bits(remapped, m1 | m5) == (RuneLinuxXkbMeta | RuneLinuxHyper));
    puts("XKB forward probes, LevelThree, ScrollLock and shared virtual masks passed");
}
