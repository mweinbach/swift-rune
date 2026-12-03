// One-entry cache of the last compiled XKB keymap payload for Wayland layer-shell overlays
// (`platform/layer_shell_machine/keymap_cache.rs` + `platform/layer_shell/keymap.rs`, upstream
// `a48b98368`). Kept platform-neutral so cache-hit, layout-change invalidation and
// compile-failure preservation are tested headless on every host.

import RuneRef

/// One-entry cache of the last successfully compiled keymap value (`KeymapCache<T>`).
///
/// Keyed by `(byte length, BLAKE3 digest)` rather than retaining the raw keymap text, bounding
/// overhead to the 40-byte key plus the single compiled handle. Upstream wraps it in a
/// thread-local (libxkbcommon refcounts are not atomic); as a value type each owner (one per UI
/// thread / host) keeps its own copy, so the same isolation holds.
public struct WaylandKeymapCache<T> {
    /// `KeymapKey { len, hash }`.
    public struct Key: Hashable, Sendable {
        public let len: Int
        public let hash: [UInt8]

        /// `KeymapKey::of(text)`.
        public static func of(_ text: String) -> Key {
            let bytes = Array(text.utf8)
            return Key(len: bytes.count, hash: Blake3.hash(bytes))
        }
    }

    private var entry: (key: Key, value: T)?

    public init() {}

    /// The cached key, if any (for diagnostics/tests).
    public var cachedKey: Key? { entry?.key }

    /// Returns the cached value when `text`'s length and BLAKE3 digest match the cached entry;
    /// otherwise calls `compile(text)`. On a value, replaces the cached entry and returns it; on
    /// `nil`, returns `nil` and leaves any existing cached entry intact (`get_or_compile`).
    public mutating func getOrCompile(_ text: String, compile: (String) throws -> T?) rethrows -> T? {
        let key = Key.of(text)
        if let entry, entry.key == key {
            return entry.value
        }
        guard let compiled = try compile(text) else { return nil }
        entry = (key, compiled)
        return compiled
    }

    /// Drops the cached entry so the next request compiles again (`clear`).
    public mutating func clear() {
        entry = nil
    }
}

extension WaylandKeymapCache: Sendable where T: Sendable {}

/// A compiled XKB keymap handle paired with its resolved virtual-modifier bitmasks
/// (`layer_shell/keymap.rs::CompiledKeymap`). `Keymap` is whatever handle the host's XKB binding
/// produces (the GTK overlay host lets GDK own its keymap, so Swift only uses this in tests and
/// future direct-`wl_keyboard` hosts); `masks` is the per-keymap `Super`/`Hyper`/`Meta`/`Alt`
/// resolution from `bcd0aec10` (`input/xkb_mods.rs::ResolvedModMasks`, owned by the input layer,
/// so it stays a type parameter here).
public struct WaylandCompiledKeymap<Keymap, Masks> {
    public var keymap: Keymap
    public var masks: Masks

    public init(keymap: Keymap, masks: Masks) {
        self.keymap = keymap
        self.masks = masks
    }
}

extension WaylandCompiledKeymap: Sendable where Keymap: Sendable, Masks: Sendable {}

/// Per-owner compile front end (`layer_shell/keymap.rs::compile_keymap`): reuses the cached
/// `WaylandCompiledKeymap` when the `wl_keyboard.keymap` payload is unchanged, otherwise compiles
/// with `compile` and resolves the modifier masks once per keymap. Counts compilations so hosts
/// and tests can assert reuse (upstream's `#[cfg(test)] compiles`).
public struct WaylandKeymapCompiler<Keymap, Masks> {
    private var cache = WaylandKeymapCache<WaylandCompiledKeymap<Keymap, Masks>>()
    public private(set) var compilations = 0

    public init() {}

    public mutating func compileKeymap(
        _ text: String,
        compile: (String) -> Keymap?,
        resolveMasks: (Keymap) -> Masks
    ) -> WaylandCompiledKeymap<Keymap, Masks>? {
        var count = compilations
        defer { compilations = count }
        return cache.getOrCompile(text) { map in
            count += 1
            guard let keymap = compile(map) else { return nil }
            return WaylandCompiledKeymap(keymap: keymap, masks: resolveMasks(keymap))
        }
    }

    /// `clear_cache_for_test`: drops the entry and resets the counter.
    public mutating func clear() {
        cache.clear()
        compilations = 0
    }
}

extension WaylandKeymapCompiler: Sendable where Keymap: Sendable, Masks: Sendable {}
