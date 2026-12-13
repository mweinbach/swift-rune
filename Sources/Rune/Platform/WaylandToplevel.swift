// crates/rune/src/window/chrome/linux_wm_state.rs

extension LinuxWaylandWmState {
    /// The last values sent by the compositor for one xdg_toplevel role.
    /// A configure replaces all tiled edges. Decorations and capabilities are
    /// independent events and stay in force until the compositor changes them.
    struct Report: Equatable {
        var serverDecorations: Bool?
        var tiledEdges: [Bool]?
        var capabilities: UInt16?

        mutating func configure(
            version: UInt32, states: [UInt32], capabilities: [UInt32]?, serverDecorations: Bool?
        ) {
            if let serverDecorations { self.serverDecorations = serverDecorations }
            // xdg_toplevel.state uses 5, 6, 7, 8 for left, right, top, bottom.
            tiledEdges = version >= 2
                ? [states.contains(7), states.contains(6), states.contains(8), states.contains(5)]
                : nil
            if version < 5 {
                self.capabilities = nil
            } else if let capabilities {
                self.capabilities = capabilities.reduce(into: UInt16(0)) { result, capability in
                    switch capability {
                    case 1: result |= capWindowMenu
                    case 2: result |= capMaximize
                    case 3: result |= capFullscreen
                    case 4: result |= capMinimize
                    default: break
                    }
                }
            }
        }

        func decode(decoration: DecorationMode, resizable: Bool, closeable: Bool) -> WindowManagerState {
            var wm = LinuxWaylandWmState.decode(.init(
                serverDecorations: serverDecorations ?? (decoration == .server),
                tiledEdges: tiledEdges, capabilities: capabilities,
                resizable: resizable, closeable: closeable))
            if serverDecorations == nil { wm.decorationMode = decoration }
            return wm
        }
    }
}

#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux

/// Delivers native xdg-shell configure events to one mapped window. SDL owns
/// its listener and never exposes the event arrays through SDL_SysWMinfo.
/// A host with access to those events can forward them here without changing
/// the proxy listener, user data or event queue.
@MainActor
public final class WaylandToplevelReporter {
    private static var active: [OpaquePointer: WaylandToplevelReporter] = [:]
    private let window: OpaquePointer
    private var report: LinuxWaylandWmState.Report?
    private var changed = false
    public let version: UInt32

    private init(window: OpaquePointer, version: UInt32) {
        self.window = window
        self.version = version
    }

    fileprivate static func acquire(_ window: OpaquePointer) -> WaylandToplevelReporter? {
        if let reporter = active[window] { return reporter }
        let version = rune_linux_toplevel_version(window)
        guard version > 0 else { return nil }
        let reporter = WaylandToplevelReporter(window: window, version: version)
        active[window] = reporter
        return reporter
    }

    static func detach(_ window: OpaquePointer) { active.removeValue(forKey: window) }

    static func snapshot(_ window: OpaquePointer, dirty: inout Bool) -> LinuxWaylandWmState.Report? {
        guard let reporter = active[window] else { return nil }
        if reporter.changed {
            dirty = true
            reporter.changed = false
        }
        return reporter.report
    }

    /// Call at the xdg_surface.configure boundary. Pass the complete
    /// xdg_toplevel.configure state array and the most recent wm_capabilities
    /// and zxdg_toplevel_decoration_v1.configure events for this transaction.
    /// Omit unchanged optional events. An empty array explicitly clears all
    /// capabilities. Returns false after this role is unmapped or destroyed.
    @discardableResult
    public func configure(
        states: [UInt32], capabilities: [UInt32]? = nil, serverDecorations: Bool? = nil
    ) -> Bool {
        guard Self.active[window] === self else { return false }
        var next = report ?? .init()
        next.configure(version: version, states: states, capabilities: capabilities,
                       serverDecorations: serverDecorations)
        if next != report {
            report = next
            changed = true
            rune_linux_wake(rune_linux_id(window), rune_linux_wake_type(window))
        }
        return true
    }
}

public extension WindowHandle {
    /// The reporter is valid for the current mapped xdg_toplevel only.
    /// Acquire a new reporter on reveal after hiding the window. Other
    /// backends and closed or unmapped windows return nil.
    @MainActor
    func waylandToplevelReporter() -> WaylandToplevelReporter? {
        guard let window = LinuxTransientHost.window(for: self) else { return nil }
        return WaylandToplevelReporter.acquire(window)
    }
}
#endif
