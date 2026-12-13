#pragma once

// The direct path still hands the first GPU frame to a child HWND above
// the retained DIB. Alpha clients must keep an alpha-capable composition
// target. A visual override takes precedence over a software-only probe.
enum RuneHandoverOverride {
    RUNE_HANDOVER_DEFAULT, RUNE_HANDOVER_VISUAL, RUNE_HANDOVER_HWND
};

static inline int rune_handover_prefers_hwnd(int cpu_first, int transparent, int pinned,
                                            enum RuneHandoverOverride requested,
                                            int direct_warp, int prepared_warp) {
    if (transparent || requested == RUNE_HANDOVER_VISUAL) return 0;
    if (requested == RUNE_HANDOVER_HWND) return 1;
    return cpu_first && !pinned && (direct_warp || prepared_warp);
}

static inline int rune_handover_can_retry_hwnd(int cpu_first, int transparent, int pinned,
                                              enum RuneHandoverOverride requested) {
    return cpu_first && !transparent && !pinned && requested != RUNE_HANDOVER_VISUAL;
}
