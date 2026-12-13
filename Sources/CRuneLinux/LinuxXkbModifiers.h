#pragma once
#include "CRuneLinux.h"
#include <xkbcommon/xkbcommon.h>

// Virtual names can share real modifier bits. Keep an undeclared name (-1)
// distinct from an explicitly unbound name (0), as in XkbModMasks.resolve.
typedef struct {
    unsigned alt, logo, hyper, meta, altGraph, scrollLock;
} RuneXkbMasks;

static inline RuneXkbMasks rune_xkb_fallback_masks(void) {
    return (RuneXkbMasks){ .alt = 1u << 3, .logo = 1u << 6, .altGraph = 1u << 7 };
}

static inline RuneXkbMasks rune_xkb_resolve_masks(int alt, int logo, int hyper, int meta,
                                                   int level3, int scroll, int m1, int m4, int m5) {
    if (alt < 0) alt = m1 >= 0 && meta != m1 ? m1 : 0;
    if (logo < 0) logo = m4 >= 0 && hyper != m4 && meta != m4 ? m4 : 0;
    if (level3 < 0) level3 = m5 >= 0 && hyper != m5 && meta != m5 ? m5 : 0;
    hyper = hyper < 0 ? 0 : hyper & ~logo & ~alt;
    meta = meta < 0 ? 0 : meta & ~alt & ~logo & ~hyper;
    return (RuneXkbMasks){ alt, logo, hyper, meta, level3, scroll < 0 ? 0 : scroll };
}

static inline bool rune_xkb_active(unsigned effective, unsigned mask) {
    return mask && (effective & mask) == mask;
}

static inline unsigned rune_xkb_virtual_bits(RuneXkbMasks masks, unsigned effective) {
    return (rune_xkb_active(effective, masks.alt) ? RuneLinuxAlt : 0) |
           (rune_xkb_active(effective, masks.logo) ? RuneLinuxSuper : 0) |
           (rune_xkb_active(effective, masks.hyper) ? RuneLinuxHyper : 0) |
           (rune_xkb_active(effective, masks.meta) ? RuneLinuxXkbMeta : 0) |
           (rune_xkb_active(effective, masks.altGraph) ? RuneLinuxAltGr : 0) |
           (rune_xkb_active(effective, masks.scrollLock) ? RuneLinuxScrollLock : 0);
}

static inline int rune_xkb_map_mask(struct xkb_state *probe, const char *name) {
    xkb_mod_index_t index = xkb_keymap_mod_get_index(xkb_state_get_keymap(probe), name);
    if (index == XKB_MOD_INVALID) return -1;
    if (index >= 32) return 0;
    if (index < 8) return 1u << index;
    // Older xkbcommon cannot answer inverse active queries for virtual bits.
    xkb_state_update_mask(probe, 1u << index, 0, 0, 0, 0, 0);
    return xkb_state_serialize_mods(probe, XKB_STATE_MODS_EFFECTIVE) & 0xff;
}

static inline RuneXkbMasks rune_xkb_keymap_masks(struct xkb_keymap *map) {
    struct xkb_state *probe = xkb_state_new(map);
    if (!probe) return rune_xkb_fallback_masks();
    RuneXkbMasks masks = rune_xkb_resolve_masks(
        rune_xkb_map_mask(probe, "Alt"), rune_xkb_map_mask(probe, "Super"),
        rune_xkb_map_mask(probe, "Hyper"), rune_xkb_map_mask(probe, "Meta"),
        rune_xkb_map_mask(probe, "LevelThree"), rune_xkb_map_mask(probe, "ScrollLock"),
        rune_xkb_map_mask(probe, "Mod1"), rune_xkb_map_mask(probe, "Mod4"),
        rune_xkb_map_mask(probe, "Mod5"));
    xkb_state_unref(probe);
    return masks;
}
