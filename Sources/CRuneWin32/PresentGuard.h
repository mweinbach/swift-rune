#pragma once
#include <stdint.h>

/* Applied to Rune's native DXGI presenter before WGL starts a UI frame.
   These are driver, PCI and swap-chain checks, independent of how the
   renderer imported the adapter's shared D3D surface. */
enum RuneDXGIWholeFrames {
    RUNE_DXGI_PARTIAL = 0,
    RUNE_DXGI_WARP = 1,
    RUNE_DXGI_LEGACY_INTEL = 2
};

static inline int rune_dxgi_haswell(uint32_t device) {
    switch (device >> 8) {
        case 0x04: case 0x0a: case 0x0c: case 0x0d: break;
        default: return 0;
    }
    if ((device & 0xf0) > 0x20) return 0;
    switch (device & 0xf) {
        case 2: case 6: case 0xa: case 0xb: case 0xe: return 1;
        default: return 0;
    }
}

static inline enum RuneDXGIWholeFrames rune_dxgi_guard(uint32_t vendor, uint32_t device,
                                                      uint16_t major, int software) {
    if (software || (vendor == 0x1414 && device == 0x008c)) return RUNE_DXGI_WARP;
    if (vendor == 0x8086 && (rune_dxgi_haswell(device) || (major && major < 21))) return RUNE_DXGI_LEGACY_INTEL;
    return RUNE_DXGI_PARTIAL;
}
