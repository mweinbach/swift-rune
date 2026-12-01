import Foundation

// =============================================================================
// Wayland Layer-Shell Idle Inhibition (`zwp_idle_inhibit_manager_v1`)
// (`platform/layer_shell_machine/idle_inhibit.rs`, `platform/layer_shell/surface.rs`,
//  commit `1f3a96306`)
// =============================================================================

/// Pure Wayland `zwp_idle_inhibitor_v1` lifecycle state machine for a layer surface.
///
/// Guarantees that a surface holds at most one inhibitor at a time, creates none without an
/// advertised manager or after the surface has ended, keeps an existing inhibitor across manager
/// withdrawal until released or ended, and destroys every created inhibitor at most once.
public enum WaylandIdleInhibit {
    /// Lifecycle state of a single layer surface's `zwp_idle_inhibitor_v1`.
    public enum State: Sendable, Equatable {
        /// The surface is live and holds no inhibitor.
        case idle
        /// The surface is live and holds one `zwp_idle_inhibitor_v1`.
        case inhibiting
        /// The surface is closing, closed, lost its output, failed its connection, or dropping.
        /// No inhibitor is held and none will be created.
        case ended

        public static let initial: State = .idle

        /// True while the surface holds a live `zwp_idle_inhibitor_v1`.
        public var isInhibiting: Bool {
            self == .inhibiting
        }

        /// True once the surface has ended and may no longer create an inhibitor.
        public var isEnded: Bool {
            self == .ended
        }
    }

    /// Input to the per-surface idle-inhibit state machine.
    public enum Event: Sendable, Equatable {
        /// Caller asked to inhibit idle (`inhibit == true`) or stop inhibiting (`inhibit == false`).
        /// `managerAvailable` is whether the compositor currently advertises
        /// `zwp_idle_inhibit_manager_v1`.
        case set(inhibit: Bool, managerAvailable: Bool)
        /// Surface is closing, closed, lost its output, failed its connection, or dropping.
        case end
    }

    /// Protocol request to perform on the Wayland queue.
    public enum Effect: Sendable, Equatable {
        /// Call `zwp_idle_inhibit_manager_v1.create_inhibitor(surface)`.
        case create
        /// Call `zwp_idle_inhibitor_v1.destroy()` on the held inhibitor.
        case destroy
    }

    /// Advances `state` on `event` and returns the protocol effect to send, if any.
    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.idle, .set(inhibit: true, managerAvailable: true)):
            state = .inhibiting
            return .one(.create)
        case (.idle, .set):
            return .none
        case (.inhibiting, .set(inhibit: false, _)):
            state = .idle
            return .one(.destroy)
        case (.inhibiting, .set(inhibit: true, _)):
            return .none
        case (.idle, .end):
            state = .ended
            return .none
        case (.inhibiting, .end):
            state = .ended
            return .one(.destroy)
        case (.ended, _):
            return .none
        }
    }
}

/// Wire seam for one layer surface's `zwp_idle_inhibit_manager_v1` integration
/// (`platform/layer_shell/surface.rs` & `globals.rs`).
public protocol WaylandIdleInhibitWire {
    associatedtype Inhibitor

    /// Reads the shared registry without binding `zwp_idle_inhibit_manager_v1`.
    mutating func hasIdleInhibitManager() -> Bool

    /// Lazily binds `zwp_idle_inhibit_manager_v1` (at most once per display while advertised) and
    /// calls `create_inhibitor(surface)`, returning `nil` if unavailable.
    mutating func createInhibitor() -> Inhibitor?

    /// Calls `zwp_idle_inhibitor_v1.destroy()` on `inhibitor`.
    mutating func destroyInhibitor(_ inhibitor: Inhibitor)

    /// Flushes the Wayland queue when a create or destroy request was queued.
    mutating func flush()
}

/// Per-surface idle-inhibit controller implementing `LayerSurface`'s exact lazy-bind,
/// no-commit immediate toggle, and close/drop teardown semantics (`1f3a96306`).
public struct WaylandIdleInhibitSurface<Wire: WaylandIdleInhibitWire> {
    public private(set) var state: WaylandIdleInhibit.State = .initial
    public private(set) var desiredInhibit: Bool = false
    private var inhibitor: Wire.Inhibitor?

    public init(inhibitIdle: Bool = false, wire: inout Wire) {
        self.desiredInhibit = inhibitIdle
        if inhibitIdle, let created = wire.createInhibitor() {
            let effects = WaylandIdleInhibit.step(
                state: &state,
                event: .set(inhibit: true, managerAvailable: true)
            )
            if effects.contains(.create) {
                self.inhibitor = created
            } else {
                wire.destroyInhibitor(created)
            }
        }
    }

    public var hasLiveInhibitor: Bool {
        inhibitor != nil
    }

    /// Reads the shared registry without binding `zwp_idle_inhibit_manager_v1`.
    public func supportsIdleInhibit(wire: inout Wire) -> Bool {
        wire.hasIdleInhibitManager()
    }

    /// Applies `inhibit` immediately without waiting for a frame, returning whether the compositor
    /// currently advertises `zwp_idle_inhibit_manager_v1`.
    @discardableResult
    public mutating func setInhibitIdle(
        _ inhibit: Bool,
        lifecycle: LayerShellLifecycleState,
        wire: inout Wire
    ) -> Bool {
        desiredInhibit = inhibit
        if lifecycle.isClosed || lifecycle.isClosing {
            if end(wire: &wire) {
                wire.flush()
            }
            return wire.hasIdleInhibitManager()
        }
        let needCreate = inhibit && state == .idle
        var createdInhibitor: Wire.Inhibitor?
        let managerAvailable: Bool
        if needCreate {
            createdInhibitor = wire.createInhibitor()
            managerAvailable = createdInhibitor != nil
        } else {
            managerAvailable = wire.hasIdleInhibitManager()
        }
        var sent = false
        for effect in WaylandIdleInhibit.step(
            state: &state,
            event: .set(inhibit: inhibit, managerAvailable: managerAvailable)
        ) {
            switch effect {
            case .create:
                if let created = createdInhibitor {
                    createdInhibitor = nil
                    inhibitor = created
                    sent = true
                }
            case .destroy:
                if let live = inhibitor {
                    inhibitor = nil
                    wire.destroyInhibitor(live)
                    sent = true
                }
            }
        }
        if let unused = createdInhibitor {
            wire.destroyInhibitor(unused)
        }
        if sent {
            wire.flush()
        }
        return managerAvailable
    }

    /// Ends idle inhibition on surface close, output removal, fatal connection error, or drop.
    /// Returns `true` when an active inhibitor was destroyed.
    @discardableResult
    public mutating func end(wire: inout Wire) -> Bool {
        var destroyed = false
        for effect in WaylandIdleInhibit.step(state: &state, event: .end) {
            if effect == .destroy, let live = inhibitor {
                inhibitor = nil
                wire.destroyInhibitor(live)
                destroyed = true
            }
        }
        return destroyed
    }
}
