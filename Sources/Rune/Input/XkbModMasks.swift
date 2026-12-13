import Foundation

// Linux XKB virtual modifier mappings (`crates/rune/src/input/xkb_mods.rs`).
//
// XKB carries only eight real modifier bits (`Shift`, `Lock`, `Control`, `Mod1`–`Mod5`) over the
// wire, while layouts bind virtual modifiers (`Super`, `Hyper`, `Meta`, `Alt`) onto those bits.
// Resolving the keymap's real-bit masks into disjoint buckets ensures:
// - `caps:hyper` / modern `xkeyboard-config` (`Super` on `Mod4`, `Hyper` on `Mod3`) reports
//   `Hyper` without setting `Mods.logo`;
// - `altwin:hyper_win` / `altwin:meta_win` (`Super` unmapped, `Hyper` or `Meta` on `Mod4`)
//   reports `Hyper` or `Meta` without falsely setting `Mods.logo`;
// - legacy layouts that alias `Hyper` onto `Super`'s `Mod4` or `Meta` onto `Alt`'s `Mod1` keep
//   `Super` and `Alt` working without fabricating false `Hyper` or `Meta` flags;
// - minimal keymaps without virtual modifier declarations fall back to `Mod1` for `Alt` and
//   `Mod4` for `Super`.
//
// Native hosts resolve once per keymap. A declared modifier whose mask is zero
// is intentionally unmapped. Only absent names can use the legacy fallback.

/// Raw real-modifier bitmasks (bits `0..<8`) probed once from an XKB keymap (`RawModMasks`).
public struct XkbRawModMasks: Sendable, Hashable {
    /// Virtual `"Alt"` real-modifier bitmask (`nil` if undeclared, `0` if unmapped).
    public var alt: UInt32?
    /// Virtual `"Super"` real-modifier bitmask (`nil` if undeclared, `0` if unmapped).
    public var superMod: UInt32?
    /// Virtual `"Hyper"` real-modifier bitmask (`nil` if undeclared, `0` if unmapped).
    public var hyper: UInt32?
    /// Virtual `"Meta"` real-modifier bitmask (`nil` if undeclared, `0` if unmapped).
    public var meta: UInt32?
    /// Virtual `"LevelThree"` (AltGraph) and `"ScrollLock"` mappings.
    public var levelThree: UInt32?
    public var scrollLock: UInt32?
    /// Real `"Mod1"` bitmask (typically `1 << 3`), used only when `"Alt"` is undeclared.
    public var mod1: UInt32
    /// Real `"Mod4"` bitmask (typically `1 << 6`), used only when `"Super"` is undeclared.
    public var mod4: UInt32

    /// Real `"Mod5"` bitmask, used only when `"LevelThree"` is undeclared.
    public var mod5: UInt32

    public init(alt: UInt32? = nil, superMod: UInt32? = nil, hyper: UInt32? = nil, meta: UInt32? = nil,
                levelThree: UInt32? = nil, scrollLock: UInt32? = nil,
                mod1: UInt32 = 0, mod4: UInt32 = 0, mod5: UInt32 = 0) {
        self.alt = alt
        self.superMod = superMod
        self.hyper = hyper
        self.meta = meta
        self.levelThree = levelThree
        self.scrollLock = scrollLock
        self.mod1 = mod1
        self.mod4 = mod4
        self.mod5 = mod5
    }
}

/// Resolved, disjoint real-modifier bitmasks for evaluating `xkb_state_serialize_mods(EFFECTIVE)`
/// (`ResolvedModMasks`).
public struct XkbResolvedModMasks: Sendable, Hashable {
    public var alt: UInt32
    public var superMod: UInt32
    public var hyper: UInt32
    public var meta: UInt32
    public var altGraph: UInt32
    public var scrollLock: UInt32

    public init(alt: UInt32 = 0, superMod: UInt32 = 0, hyper: UInt32 = 0, meta: UInt32 = 0,
                altGraph: UInt32 = 0, scrollLock: UInt32 = 0) {
        self.alt = alt
        self.superMod = superMod
        self.hyper = hyper
        self.meta = meta
        self.altGraph = altGraph
        self.scrollLock = scrollLock
    }

    /// The usual Mod1, Mod4 and Mod5 assignments before a keymap is available.
    public static let fallback = XkbResolvedModMasks(alt: 1 << 3, superMod: 1 << 6, altGraph: 1 << 7)

    @inline(__always)
    private static func active(_ mask: UInt32, _ effective: UInt32) -> Bool {
        mask != 0 && (effective & mask) == mask
    }

    public func altActive(_ effective: UInt32) -> Bool { Self.active(alt, effective) }
    public func superActive(_ effective: UInt32) -> Bool { Self.active(superMod, effective) }
    public func hyperActive(_ effective: UInt32) -> Bool { Self.active(hyper, effective) }
    public func metaActive(_ effective: UInt32) -> Bool { Self.active(meta, effective) }
    public func altGraphActive(_ effective: UInt32) -> Bool { Self.active(altGraph, effective) }
    public func scrollLockActive(_ effective: UInt32) -> Bool { Self.active(scrollLock, effective) }
}

public enum XkbModMasks {
    /// Resolves raw XKB virtual-modifier bitmasks into disjoint effective bitmasks (`resolve_mod_masks`).
    public static func resolve(_ raw: XkbRawModMasks) -> XkbResolvedModMasks {
        let alt: UInt32
        if let m = raw.alt {
            alt = m
        } else if raw.mod1 != 0, raw.meta == raw.mod1 {
            alt = 0
        } else {
            alt = raw.mod1
        }
        let superMod: UInt32
        if let m = raw.superMod {
            superMod = m
        } else if raw.mod4 != 0, raw.hyper == raw.mod4 || raw.meta == raw.mod4 {
            superMod = 0
        } else {
            superMod = raw.mod4
        }
        let hyper = raw.hyper.map { $0 & ~superMod & ~alt } ?? 0
        let meta = raw.meta.map { $0 & ~alt & ~superMod & ~hyper } ?? 0
        let mod5Claimed = raw.hyper == raw.mod5 || raw.meta == raw.mod5
        let altGraph = raw.levelThree ?? (mod5Claimed ? 0 : raw.mod5)
        return XkbResolvedModMasks(alt: alt, superMod: superMod, hyper: hyper, meta: meta,
                                   altGraph: altGraph, scrollLock: raw.scrollLock ?? 0)
    }

    /// Depress the virtual bit on a scratch state and read back its real bits.
    /// libxkbcommon before 1.8 only answers active queries for real modifiers.
    public static func probeVirtualModifier(index: UInt32, effectiveFor: (UInt32) -> UInt32) -> UInt32 {
        guard index < UInt32.bitWidth else { return 0 }
        return effectiveFor(1 << index) & 0xff
    }

    /// Resolve once when loading a keymap. Supply nil for an undeclared name.
    public static func resolve(modIndex: (String) -> UInt32?,
                               effectiveFor: (UInt32) -> UInt32) -> XkbResolvedModMasks {
        func mask(_ name: String) -> UInt32? {
            guard let index = modIndex(name) else { return nil }
            return index < 8 ? 1 << index : probeVirtualModifier(index: index, effectiveFor: effectiveFor)
        }
        return resolve(XkbRawModMasks(
            alt: mask("Alt"), superMod: mask("Super"), hyper: mask("Hyper"), meta: mask("Meta"),
            levelThree: mask("LevelThree"), scrollLock: mask("ScrollLock"),
            mod1: mask("Mod1") ?? 0, mod4: mask("Mod4") ?? 0, mod5: mask("Mod5") ?? 0
        ))
    }

    /// Compatibility probe for hosts supplying an inverse active query.
    /// Probes a virtual modifier's real-modifier bitmask with `isActive`, which reports whether the
    /// virtual modifier is active when `depressed` is the sole depressed real-modifier mask
    /// (`probe_vmod_mask`). Handles unmapped (0), single-bit and multi-bit mappings.
    public static func probeVirtualModifier(_ isActive: (UInt32) -> Bool) -> UInt32 {
        var mask: UInt32 = 0
        for bit in 0..<8 as Range<UInt32> where isActive(1 << bit) {
            mask |= 1 << bit
        }
        if mask == 0 && isActive(0xff) {
            for bit in 0..<8 as Range<UInt32> where !isActive(0xff & ~(1 << bit)) {
                mask |= 1 << bit
            }
        }
        return mask
    }
}
