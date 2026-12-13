import Foundation

// =============================================================================
// Wayland `zxdg_exporter_v2` (xdg-foreign) Portal Parent Export
// (`platform/wayland/foreign.rs`, `platform/wayland/foreign/wire.rs`,
//  `file_dialog/portal_format.rs::parent_window`, commits `71add23e5` & `7ab486a43`)
// =============================================================================

/// Pure state machine, portal `parent_window` formatter, and per-display cached exporter
/// for exporting a Wayland toplevel via `zxdg_exporter_v2` so XDG Desktop Portal file dialogs
/// attach as children of the window that opened them.
public enum WaylandForeign {
    /// Lifecycle state of one Wayland window's `zxdg_exported_v2` export.
    public enum State: Sendable, Equatable {
        /// No export has been requested for this window while shown.
        case idle
        /// `zxdg_exporter_v2.export_toplevel` was sent; waiting for `zxdg_exported_v2.handle`.
        case exporting
        /// The compositor sent `handle`; kept valid until the window hides or closes.
        case exported(String)
        /// The display lacks `zxdg_exporter_v2` (or failed to bind); retries on next show after hide.
        case unavailable

        public static let initial: State = .idle

        /// The non-empty handle a portal dialog's `parent_window` names, once the compositor gave one.
        public var handle: String? {
            if case .exported(let value) = self, !value.isEmpty {
                return value
            }
            return nil
        }
    }

    /// Inputs driving one Wayland window's `xdg-foreign` export machine.
    public enum Event: Sendable, Equatable {
        /// The window gained focus. `canExport` is true when the display has a live `zxdg_exporter_v2`
        /// and a valid `wl_surface` handle.
        case focused(canExport: Bool)
        /// The compositor emitted `zxdg_exported_v2.handle`.
        case handle(String)
        /// The window is hiding or closing; any active export must be destroyed.
        case hidden
    }

    /// Protocol side effects emitted by `step(state:event:)`.
    public enum Effect: Sendable, Equatable {
        /// Call `zxdg_exporter_v2.export_toplevel(surface)`.
        case export
        /// Call `zxdg_exported_v2.destroy()` on the held export.
        case destroy
    }

    /// Advances `state` by `event` and returns the ordered side effects.
    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.idle, .focused(canExport: true)):
            state = .exporting
            return .one(.export)
        case (.idle, .focused(canExport: false)):
            state = .unavailable
            return .none
        case (.exporting, .handle(let handle)), (.exported, .handle(let handle)):
            state = .exported(handle)
            return .none
        case (.exporting, .hidden), (.exported, .hidden):
            state = .idle
            return .one(.destroy)
        case (.unavailable, .hidden):
            state = .idle
            return .none
        case (.exporting, .focused), (.exported, .focused), (.unavailable, .focused),
             (.idle, .handle), (.unavailable, .handle),
             (.idle, .hidden):
            return .none
        }
    }

    /// Formats the XDG Desktop Portal `parent_window` identifier (`file_dialog/portal_format.rs`):
    /// prefers a focused X11 window (`x11:<hex>`), else a non-empty Wayland `xdg-foreign` handle
    /// (`wayland:<handle>`), else empty string `""`.
    public static func portalParentWindow(xid: UInt32, waylandHandle: String?) -> String {
        if xid != 0 {
            return "x11:\(String(xid, radix: 16))"
        }
        if let waylandHandle, !waylandHandle.isEmpty {
            return "wayland:\(waylandHandle)"
        }
        return ""
    }
}

/// Wire seam for one per-display `zxdg_exporter_v2` binding (`platform/wayland/foreign/wire.rs`).
public protocol WaylandForeignExporterDriver {
    associatedtype ExportedId: Hashable

    /// Opens a display's `zxdg_exporter_v2` binding once. Returning `false` marks the display
    /// `.unavailable` so subsequent windows on the same display do not retry a roundtrip.
    mutating func openDisplay(_ displayKey: UInt) -> Bool

    /// Exports `surfaceKey` on `displayKey`, returning a unique `ExportedId` for routing
    /// `zxdg_exported_v2.handle` events, or `nil` if the surface cannot be exported.
    mutating func exportToplevel(displayKey: UInt, surfaceKey: UInt) -> ExportedId?

    /// Destroys a previously exported `zxdg_exported_v2` object on `displayKey`.
    mutating func destroyExported(displayKey: UInt, exportedId: ExportedId, flush: Bool)

    /// Drains already-queued events on `displayKey` without blocking and returns the handle
    /// routed to `exportedId`, if the compositor has sent one.
    mutating func takeHandle(displayKey: UInt, exportedId: ExportedId) -> String?

    /// Tears down the cached per-display `zxdg_exporter_v2` controller before `wl_display` closes.
    mutating func closeDisplay(_ displayKey: UInt)

    /// Relinquishes the disconnected controller without sending requests.
    mutating func disarmDisplay(_ displayKey: UInt)
    mutating func displayFailed(_ displayKey: UInt) -> Bool
}

public extension WaylandForeignExporterDriver {
    mutating func disarmDisplay(_ displayKey: UInt) {}
    mutating func displayFailed(_ displayKey: UInt) -> Bool { false }
}

/// Caches one `zxdg_exporter_v2` binding per `wl_display` and tracks each shown Wayland window's
/// export across focus changes and hide/show cycles (`7ab486a43`).
public struct WaylandForeignDisplayCache<Driver: WaylandForeignExporterDriver> {
    private enum DisplaySlot {
        case unavailable
        case live
        case dead
    }

    private struct ExportEntry {
        var state: WaylandForeign.State = .initial
        var displayKey: UInt
        var exportedId: Driver.ExportedId?
    }

    public var driver: Driver
    private var controllers: [UInt: DisplaySlot] = [:]
    private var exports: [UInt: ExportEntry] = [:]
    private var focusedSurface: UInt?

    public init(driver: Driver) {
        self.driver = driver
    }

    /// Number of cached display slots, including negative results and dead connections.
    public var cachedDisplayCount: Int { controllers.count }

    /// Number of windows currently tracked in the export table.
    public var activeExportCount: Int { exports.count }

    /// Currently focused Wayland surface key, if any.
    public var focusedSurfaceKey: UInt? { focusedSurface }

    /// Invalidate cached tokens as well as pending exports. Mark the display
    /// before disconnecting it. A subsequent shutdown permits pointer reuse.
    public mutating func markDisplayDead(_ displayKey: UInt) {
        guard controllers[displayKey] == .live else { return }
        controllers[displayKey] = .dead
        for key in exports.keys where exports[key]?.displayKey == displayKey {
            exports[key]?.exportedId = nil
            exports[key]?.state = .unavailable
        }
        driver.disarmDisplay(displayKey)
    }

    public func isDisplayDead(_ displayKey: UInt) -> Bool {
        controllers[displayKey] == .dead
    }

    /// Records focus gain/loss for a Wayland window (`window_focus_raw`).
    public mutating func windowFocus(displayKey: UInt, surfaceKey: UInt, focused: Bool) {
        if !focused {
            if focusedSurface == surfaceKey {
                focusedSurface = nil
            }
            return
        }
        focusedSurface = surfaceKey
        let canExport = ensureDisplay(displayKey)
        var entry = exports[surfaceKey] ?? ExportEntry(displayKey: displayKey)
        if entry.displayKey != displayKey {
            if let oldId = entry.exportedId {
                driver.destroyExported(displayKey: entry.displayKey, exportedId: oldId, flush: true)
                entry.exportedId = nil
            }
            entry.displayKey = displayKey
            entry.state = .initial
        }
        apply(&entry, surfaceKey: surfaceKey, event: .focused(canExport: canExport))
        exports[surfaceKey] = entry
    }

    /// Tears down a hiding or closing Wayland window's export (`window_hidden_raw`).
    public mutating func windowHidden(surfaceKey: UInt) {
        if focusedSurface == surfaceKey {
            focusedSurface = nil
        }
        guard var entry = exports.removeValue(forKey: surfaceKey) else { return }
        apply(&entry, surfaceKey: surfaceKey, event: .hidden)
        if let leftover = entry.exportedId {
            driver.destroyExported(displayKey: entry.displayKey, exportedId: leftover, flush: true)
        }
    }

    /// Returns the focused Wayland window's non-empty `xdg-foreign` handle, draining any already-queued
    /// `zxdg_exported_v2.handle` event without blocking.
    public mutating func parentHandle() -> String? {
        guard let key = focusedSurface, var entry = exports[key] else {
            return nil
        }
        if let exportedId = entry.exportedId,
           controllers[entry.displayKey] == .live,
           let incoming = driver.takeHandle(displayKey: entry.displayKey, exportedId: exportedId)
        {
            apply(&entry, surfaceKey: key, event: .handle(incoming))
            exports[key] = entry
        }
        if controllers[entry.displayKey] == .live, driver.displayFailed(entry.displayKey) {
            markDisplayDead(entry.displayKey)
            return nil
        }
        return entry.state.handle
    }

    /// Destroys all live exports and cached per-display exporters before `wl_display` closes.
    public mutating func shutdown() {
        focusedSurface = nil
        let remaining = exports
        exports.removeAll()
        for (_, entry) in remaining {
            if let exportedId = entry.exportedId {
                driver.destroyExported(displayKey: entry.displayKey, exportedId: exportedId, flush: false)
            }
        }
        let displays = controllers
        controllers.removeAll()
        for (displayKey, slot) in displays {
            if case .live = slot {
                driver.closeDisplay(displayKey)
            }
        }
    }

    private mutating func ensureDisplay(_ displayKey: UInt) -> Bool {
        if let existing = controllers[displayKey] {
            if case .live = existing {
                if driver.displayFailed(displayKey) {
                    markDisplayDead(displayKey)
                    return false
                }
                return true
            }
            return false
        }
        if driver.openDisplay(displayKey) {
            controllers[displayKey] = .live
            return true
        } else {
            controllers[displayKey] = .unavailable
            return false
        }
    }

    private mutating func apply(
        _ entry: inout ExportEntry,
        surfaceKey: UInt,
        event: WaylandForeign.Event
    ) {
        let effects = WaylandForeign.step(state: &entry.state, event: event)
        for effect in effects {
            switch effect {
            case .export:
                if let prev = entry.exportedId {
                    entry.exportedId = nil
                    driver.destroyExported(displayKey: entry.displayKey, exportedId: prev, flush: false)
                }
                if controllers[entry.displayKey] == .live {
                    entry.exportedId = driver.exportToplevel(
                        displayKey: entry.displayKey,
                        surfaceKey: surfaceKey
                    )
                }
            case .destroy:
                if let exportedId = entry.exportedId {
                    entry.exportedId = nil
                    driver.destroyExported(displayKey: entry.displayKey, exportedId: exportedId, flush: true)
                }
            }
        }
    }
}
