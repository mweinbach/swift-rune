import Foundation

// =============================================================================
// Linux transient-parent and modal dialog windows
// (`window/spec/transient.rs`, `platform/wayland/transient.rs`, `platform/x11/transient.rs`,
//  `window/host/create/plan.rs::x11_defers_initial_show`, upstream 5c98fb07e)
// =============================================================================

/// The parent window a transient window (such as an XDG portal file chooser or an in-process
/// dialog) attaches to before mapping (`rune::TransientParent`).
///
/// Pass to `WindowOptions.transientFor`, `ConfiguredWindowOptions.transientFor`, `App.transientFor`,
/// or `AppWindowSpec.transientFor`. Pair with `.modal(true)` to mark the window modal to its parent
/// (`xdg_wm_dialog_v1` on Wayland, `_NET_WM_STATE_MODAL` on X11).
///
/// Applied on Linux desktop backends (Wayland and X11) before the window maps on every native
/// creation, including recreations. Ignored on other platforms (reporting `.unsupported`).
public enum TransientParent: Sendable, CustomDebugStringConvertible {
    /// A foreign Wayland toplevel handle exported by another client via `zxdg_exporter_v2`
    /// (the raw handle string without a `"wayland:"` prefix; use `parseForeign` for XDG Desktop
    /// Portal `"wayland:<handle>"` strings).
    case waylandXdgForeign(String)
    /// A foreign X11 window identifier (XID).
    case x11Window(UInt32)
    /// Another Rune window in the same process.
    case window(WindowHandle)

    /// Parses an XDG Desktop Portal `parent_window` identifier string (`parse_foreign`):
    ///
    /// - `"wayland:<handle>"` -> `.waylandXdgForeign` (non-empty handle with no embedded NUL).
    /// - `"x11:<hex-xid>"` (optional `0x`/`0X` prefix) -> `.x11Window` for non-zero XIDs.
    ///
    /// Returns `nil` for empty strings, unknown prefixes, malformed values, embedded NULs, or XID 0.
    public static func parseForeign(_ identifier: String) -> TransientParent? {
        if identifier.hasPrefix("wayland:") {
            let handle = String(identifier.dropFirst("wayland:".count))
            return TransientSpec.isValidWaylandHandle(handle) ? .waylandXdgForeign(handle) : nil
        }
        if identifier.hasPrefix("x11:") {
            var hex = Substring(identifier.dropFirst("x11:".count))
            if hex.hasPrefix("0x") || hex.hasPrefix("0X") { hex = hex.dropFirst(2) }
            guard !hex.isEmpty, hex.utf8.allSatisfy({ Self.isASCIIHexDigit($0) }),
                  let xid = UInt32(hex, radix: 16) else { return nil }
            return xid != 0 ? .x11Window(xid) : nil
        }
        return nil
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
    }

    public var debugDescription: String {
        switch self {
        case .waylandXdgForeign(let handle): return "WaylandXdgForeign(\(String(reflecting: handle)))"
        case .x11Window(let xid): return "X11Window(0x\(String(xid, radix: 16)))"
        case .window(let handle): return "Window(\(String(reflecting: handle.key)))"
        }
    }
}

extension TransientParent: Equatable {
    public static func == (lhs: TransientParent, rhs: TransientParent) -> Bool {
        switch (lhs, rhs) {
        case let (.waylandXdgForeign(a), .waylandXdgForeign(b)): return a == b
        case let (.x11Window(a), .x11Window(b)): return a == b
        case let (.window(a), .window(b)): return a === b
        default: return false
        }
    }
}

/// Outcome of attaching a window to its configured `TransientParent` before it mapped
/// (`rune::TransientOutcome`). Read from `WindowHandle.transientOutcome()` inside `onWindow`,
/// `onCreated`, or `onReady`.
public enum TransientOutcome: Sendable, Equatable, Hashable {
    /// The compositor or X server accepted the transient parent before the window mapped.
    case applied
    /// The requested parent no longer exists, was rejected, or was invalid (a revoked
    /// `xdg_foreign_v2` handle, a closed `WindowHandle`, self-parenting, a nonexistent XID).
    case parentGone
    /// Unsupported on this platform, backend, or compositor, or the parent targets a different
    /// windowing backend (an X11 XID on Wayland, no `zxdg_importer_v2`, a non-Linux platform).
    case unsupported

    /// Whether the windowing system accepted the parent relationship.
    public var isApplied: Bool { self == .applied }

    /// `to_raw`: 0 for none, 1 applied, 2 parent gone, 3 unsupported.
    public static func toRaw(_ outcome: TransientOutcome?) -> UInt8 {
        switch outcome {
        case nil: return 0
        case .applied?: return 1
        case .parentGone?: return 2
        case .unsupported?: return 3
        }
    }

    /// `from_raw`: `nil` for 0 and unknown values.
    public static func fromRaw(_ raw: UInt8) -> TransientOutcome? {
        switch raw {
        case 1: return .applied
        case 2: return .parentGone
        case 3: return .unsupported
        default: return nil
        }
    }
}

/// Per-window transient-parent and modal configuration carried across creation and recreation
/// (`TransientSpec`).
public struct TransientSpec: Sendable, Equatable {
    public var parent: TransientParent?
    public var modal: Bool?

    public init(parent: TransientParent? = nil, modal: Bool? = nil) {
        self.parent = parent
        self.modal = modal
    }

    public var isModal: Bool { modal ?? false }
    public var hasParent: Bool { parent != nil }

    /// Takes `other`'s parent and modal flag where set, keeping this spec's otherwise.
    public mutating func merge(from other: TransientSpec) {
        if let parent = other.parent { self.parent = parent }
        if let modal = other.modal { self.modal = modal }
    }

    /// `is_valid_wayland_handle`: non-empty with no embedded NUL.
    public static func isValidWaylandHandle(_ handle: String) -> Bool {
        !handle.isEmpty && !handle.utf8.contains(0)
    }
}

/// Wayland `zxdg_importer_v2` / `xdg_wm_dialog_v1` attachment decisions
/// (`platform/wayland/transient.rs`); the wire itself lives in CRuneLinux.
public enum WaylandTransient {
    /// Result of the bounded `wl_display.sync` roundtrip after `import_toplevel` + `set_parent_of`.
    public enum SyncResult: Sendable, Equatable {
        case done
        case timedOut
        case failed
    }

    /// `validate_foreign_handle`.
    public static func validateForeignHandle(_ handle: String) -> Result<String, TransientOutcomeError> {
        TransientSpec.isValidWaylandHandle(handle) ? .success(handle) : .failure(TransientOutcomeError(.parentGone))
    }

    /// `classify_foreign_import`.
    public static func classifyForeignImport(destroyed: Bool, sync: SyncResult) -> TransientOutcome {
        if destroyed { return .parentGone }
        switch sync {
        case .done, .timedOut: return .applied
        case .failed: return .unsupported
        }
    }
}

/// X11 `WM_TRANSIENT_FOR` / `_NET_WM_STATE_MODAL` helpers (`platform/x11/transient.rs`).
public enum X11Transient {
    /// `validate_parent_xid`: rejects XID 0 (`None`) and self-parenting.
    public static func validateParentXid(child: UInt32, parent: UInt32) -> Result<UInt32, TransientOutcomeError> {
        parent == 0 || parent == child ? .failure(TransientOutcomeError(.parentGone)) : .success(parent)
    }

    /// `merge_atom_property`: appends `atom` to an existing `_NET_WM_STATE` list without
    /// duplicating it (dropping zeros and repeats, preserving order); `nil` for atom 0.
    public static func mergeAtomProperty(_ existing: [UInt32], atom: UInt32) -> [UInt32]? {
        guard atom != 0 else { return nil }
        var out: [UInt32] = []
        out.reserveCapacity(existing.count + 1)
        var seen = false
        for item in existing where item != 0 && !out.contains(item) {
            if item == atom { seen = true }
            out.append(item)
        }
        if !seen { out.append(atom) }
        return out
    }

    /// `x11_defers_initial_show`: X11 creates a window with a transient parent hidden, so the hints
    /// are committed and synced before `MapWindow` (every creation, including recreations).
    public static func defersInitialShow(wayland: Bool, hasTransientParent: Bool) -> Bool {
        !wayland && hasTransientParent
    }
}

/// A `TransientOutcome` carried as an `Error` (the `Err` side of upstream `Result<_, TransientOutcome>`).
public struct TransientOutcomeError: Error, Equatable, Sendable {
    public let outcome: TransientOutcome
    public init(_ outcome: TransientOutcome) { self.outcome = outcome }
}

// MARK: - Builders

extension WindowOptions {
    /// Makes this window transient for `parent` (`WindowOptions::transient_for`).
    public func transientFor(_ parent: TransientParent) -> ConfiguredWindowOptions {
        ConfiguredWindowOptions(options: self).transientFor(parent)
    }

    /// Makes this window transient for another Rune window (`From<WindowHandle>`).
    public func transientFor(_ parent: WindowHandle) -> ConfiguredWindowOptions {
        transientFor(.window(parent))
    }

    /// Marks this window as modal to its transient parent (`WindowOptions::modal`).
    public func modal(_ modal: Bool) -> ConfiguredWindowOptions {
        ConfiguredWindowOptions(options: self).modal(modal)
    }
}

extension ConfiguredWindowOptions {
    /// Sets this window's transient parent, preserving other configured settings.
    public func transientFor(_ parent: TransientParent) -> ConfiguredWindowOptions {
        var copy = self
        copy.transient.parent = parent
        return copy
    }

    public func transientFor(_ parent: WindowHandle) -> ConfiguredWindowOptions {
        transientFor(.window(parent))
    }

    /// Marks this window as modal to its transient parent.
    public func modal(_ modal: Bool) -> ConfiguredWindowOptions {
        var copy = self
        copy.transient.modal = modal
        return copy
    }
}

extension App {
    /// Makes this window transient for `parent` (a foreign Wayland/X11 portal handle or another Rune
    /// window), applied before the window maps on every native creation (`App::transient_for`).
    /// Read the result from `WindowHandle.transientOutcome()`. Ignored off Linux.
    public func transientFor(_ parent: TransientParent) -> App<State> {
        var copy = self
        copy.transientSpec.parent = parent
        return copy
    }

    public func transientFor(_ parent: WindowHandle) -> App<State> {
        transientFor(.window(parent))
    }

    /// Marks this window as modal to its transient parent (`App::modal`). Ignored off Linux.
    public func modal(_ modal: Bool) -> App<State> {
        var copy = self
        copy.transientSpec.modal = modal
        return copy
    }
}

extension AppWindowSpec {
    /// Makes this window transient for `parent`, like `App.transientFor` (`WindowSpec::transient_for`).
    public func transientFor(_ parent: TransientParent) -> AppWindowSpec<State> {
        var copy = self
        copy.transient.parent = parent
        #if os(Windows) || os(Linux) || os(macOS)
        if var builder = copy.desktopBuilder {
            builder.transientSpec.parent = parent
            copy.desktopBuilder = builder
        }
        #endif
        return copy
    }

    public func transientFor(_ parent: WindowHandle) -> AppWindowSpec<State> {
        transientFor(.window(parent))
    }

    /// Marks this window as modal to its transient parent, like `App.modal` (`WindowSpec::modal`).
    public func modal(_ modal: Bool) -> AppWindowSpec<State> {
        var copy = self
        copy.transient.modal = modal
        #if os(Windows) || os(Linux) || os(macOS)
        if var builder = copy.desktopBuilder {
            builder.transientSpec.modal = modal
            copy.desktopBuilder = builder
        }
        #endif
        return copy
    }
}

// MARK: - WindowHandle outcome

extension WindowHandle {
    /// Outcome of attaching this window to its configured `TransientParent` before it mapped for the
    /// current native lifetime (`WindowHandle::transient_outcome`). `nil` when no transient parent
    /// was configured, before the native window exists, or after it closes.
    public func transientOutcome() -> TransientOutcome? {
        let (raw, live) = WindowHandleExtensionStore.shared.transientState(for: self)
        return live ? TransientOutcome.fromRaw(raw) : nil
    }

    /// Records the attach outcome for the current native lifetime (`set_transient_outcome`).
    func setTransientOutcome(_ outcome: TransientOutcome?) {
        WindowHandleExtensionStore.shared.setTransientOutcomeRaw(TransientOutcome.toRaw(outcome), for: self)
    }

    /// Hosts mark when a native window backs this handle (created) or stops backing it (closed,
    /// released); the outcome reads `nil` while none does. Closing also clears the outcome.
    func setTransientNativeWindow(live: Bool) {
        WindowHandleExtensionStore.shared.setTransientNativeLive(live, for: self)
        if !live { setTransientOutcome(nil) }
    }

    /// The raw stored outcome, including while no native window backs the handle (tests).
    var storedTransientOutcome: TransientOutcome? {
        TransientOutcome.fromRaw(WindowHandleExtensionStore.shared.transientState(for: self).raw)
    }
}
