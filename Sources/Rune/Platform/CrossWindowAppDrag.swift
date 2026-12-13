import Foundation

// Host-side cross-window in-app drag routing (upstream `08fd995bc` `window/handler.rs` +
// `window/host/events/window/pointer.rs`, session storage per `a3a375c81`). The runtime half
// (`appDragOutsideScreenPoint`, `deliverCrossWindowAppDrag`, `appDragLastOutsideScreenPoint`,
// `dragEndsPending`) lives in Runtime/AppDragRuntime.swift; this is the multi-window host's fan-out
// decision, kept pure so it is tested headless.

/// What delivering a cross-window in-app drag to one window did
/// (`host_deliver_cross_window_app_drag`).
public struct CrossWindowAppDragDelivery: Sendable, Equatable {
    /// The point lay inside this window, which took the move or the release.
    public var took: Bool
    /// This window's content changed (it took the drag, or dropped a hover it still showed) and
    /// should redraw.
    public var needsRedraw: Bool

    public init(took: Bool, needsRedraw: Bool) {
        self.took = took
        self.needsRedraw = needsRedraw
    }

    public static let ignored = CrossWindowAppDragDelivery(took: false, needsRedraw: false)

    /// `host_deliver_cross_window_app_drag` minus the host's shown-window check: delivers to
    /// `runtime` and reports whether it took the drag and needs a redraw.
    internal static func deliver<State>(to runtime: Runtime<State>, screenX: Int32, screenY: Int32,
                                        release: Bool, at now: Double) -> CrossWindowAppDragDelivery {
        let hadHover = runtime.hasAppDragHover || runtime.appDragPreviewRect() != nil
        let took = runtime.deliverCrossWindowAppDrag(screenX: screenX, screenY: screenY, release: release, at: now)
        return CrossWindowAppDragDelivery(took: took, needsRedraw: took || hadHover)
    }
}

/// The multi-window host's cross-window in-app drag fan-out (`Windows::window_event`).
public enum CrossWindowAppDragRouting {
    /// The pointer event a window that may own an in-app drag received.
    public enum SourceEvent: Sendable, Equatable {
        /// A pointer move to `point` (window logical points, `CursorMoved`).
        case move(Vec2)
        /// The primary button's release (`MouseInput { Released, Left }`).
        case primaryRelease
        /// Any other event: never routed.
        case other
    }

    /// The outcome of one routed source event.
    public struct Outcome: Sendable, Equatable {
        /// Desktop pixels and release flag handed to the other windows, if any.
        public var routed: (x: Int32, y: Int32, release: Bool)?
        /// Some other window took the move / drop.
        public var deliveredRemote: Bool
        /// Whether the source window still handles its own event: a primary release another window
        /// took is not also the source's pointer-up.
        public var sourceHandlesEvent: Bool

        public static func == (a: Outcome, b: Outcome) -> Bool {
            a.routed?.x == b.routed?.x && a.routed?.y == b.routed?.y && a.routed?.release == b.routed?.release
                && a.deliveredRemote == b.deliveredRemote && a.sourceHandlesEvent == b.sourceHandlesEvent
        }

        public static let passThrough = Outcome(routed: nil, deliveredRemote: false, sourceHandlesEvent: true)
    }

    /// Routes `event` from the source window to every other shown window.
    ///
    /// - `outside`: the source's `appDragOutsideScreenPoint` for a move point.
    /// - `lastOutside`: the source's `appDragLastOutsideScreenPoint` on a primary release.
    /// - `peers`: one deliverer per other shown window, each called once (never short-circuited, so
    ///   every window clears a stale hover) with `(x, y, release)`; each returns whether it took it.
    public static func route(
        _ event: SourceEvent,
        outside: (Vec2) -> (Int32, Int32)?,
        lastOutside: () -> (Int32, Int32)?,
        peers: [(Int32, Int32, Bool) -> Bool]
    ) -> Outcome {
        guard !peers.isEmpty else { return .passThrough }
        let point: (Int32, Int32)?
        let release: Bool
        switch event {
        case .move(let p):
            point = outside(p)
            release = false
        case .primaryRelease:
            point = lastOutside()
            release = true
        case .other:
            return .passThrough
        }
        guard let (sx, sy) = point else { return .passThrough }
        var delivered = false
        for deliver in peers {
            delivered = deliver(sx, sy, release) || delivered
        }
        return Outcome(routed: (sx, sy, release), deliveredRemote: delivered,
                       sourceHandlesEvent: !(delivered && release))
    }

    /// Whether the host should then redraw every window whose `dragEndsPending` is set
    /// (upstream `has_pending_ends() || delivered_remote` → `wake_if_app_drag_pending`): after any
    /// routed event, and after a primary release (a drop ends the session in every window).
    public static func wakesPendingWindows(_ event: SourceEvent, after outcome: Outcome) -> Bool {
        outcome.routed != nil || event == .primaryRelease
    }
}
