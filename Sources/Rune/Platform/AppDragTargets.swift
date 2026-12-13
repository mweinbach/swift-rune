import RuneMotion

/// A native hit-test that found no application at the point differs from a
/// host that cannot ask the window manager about stacking order.
internal enum AppDragTopWindow: Equatable {
    case unsupported
    case window(UInt64)
    case desktop
}

internal struct AppDragTargetCandidate: Equatable {
    let slot: Int
    let nativeId: UInt64?
    let visible: Bool
    let alwaysOnTop: Bool
    let containsPoint: Bool

    static func isVisible(shown: Bool, minimized: Bool, clickThrough: Bool, concealed: Bool) -> Bool {
        shown && !minimized && !clickThrough && !concealed
    }
}

internal struct AppDragFocusOrder {
    private(set) var slots: [Int] = []

    mutating func promote(_ slot: Int) {
        if slots.first == slot { return }
        if let index = slots.firstIndex(of: slot) { slots.remove(at: index) }
        slots.insert(slot, at: 0)
    }

    mutating func retain(_ keep: (Int) -> Bool) { slots.removeAll { !keep($0) } }
}

internal enum AppDragTarget: Equatable {
    case window(Int)
    case ownChrome
    case outside

    static func resolve(
        _ candidates: [AppDragTargetCandidate], top: AppDragTopWindow, focus: AppDragFocusOrder
    ) -> AppDragTarget {
        switch top {
        case .window(let id):
            guard let window = candidates.first(where: { $0.nativeId == id && $0.visible }) else { return .outside }
            return window.containsPoint ? .window(window.slot) : .ownChrome
        case .desktop: return .outside
        case .unsupported:
            for floating in [true, false] {
                let eligible = candidates.lazy.filter { $0.visible && $0.containsPoint && $0.alwaysOnTop == floating }
                for slot in focus.slots where eligible.contains(where: { $0.slot == slot }) { return .window(slot) }
                if let window = eligible.last { return .window(window.slot) }
            }
            return .outside
        }
    }
}

/// Type-erased window access keeps target delivery in the target's input turn.
/// Generic application state never crosses a window boundary.
internal protocol AppDragEndpoint: AnyObject {
    var ownsActiveAppDrag: Bool { get }
    var hasAppDragPending: Bool { get }
    func appDragScreenPoint(_ point: Vec2) -> (Int32, Int32)?
    func windowPointFromScreen(_ sx: Int32, _ sy: Int32) -> Vec2?
    func dispatchAppDrag(screen: (Int32, Int32), release: Bool, at now: Double) -> Bool
    func clearCrossWindowAppDragHover(at now: Double) -> Bool
    func trackCoveredAppDragMove(to point: Vec2, at now: Double)
    func finishCoveredAppDragRelease(outside: Bool, screen: (Int32, Int32)?, at now: Double) -> Bool
    func releaseRemoteAppDragPointer(at now: Double)
    func tryHandoffAppDragToDragOut(at point: Vec2, now: Double) -> Bool
    func resetAppDragOutsideHandoff()
}

extension Runtime: AppDragEndpoint {
    internal func appDragScreenPoint(_ point: Vec2) -> (Int32, Int32)? {
        ownsActiveAppDrag ? screenPixels(at: point) : nil
    }

    internal func dispatchAppDrag(screen: (Int32, Int32), release: Bool, at now: Double) -> Bool {
        hostInput(.pointer) {
            deliverCrossWindowAppDrag(screenX: screen.0, screenY: screen.1, release: release, at: now)
        }
    }

    internal func clearCrossWindowAppDragHover(at now: Double) -> Bool {
        guard hasAppDragHover || appDragState.preview.drawnId != nil
                || appDragState.queue.contains(where: \.isHoverMove)
                || (appDragState.store.isGloballyActive && appDragWindowPointer != nil) else { return false }
        pointerLeave(at: now)
        appDragPointerLeave()
        return true
    }

    /// Remember the physical source position even while another window covers
    /// the pointer. Its own target chain and ghost remain inactive until reentry.
    internal func trackCoveredAppDragMove(to point: Vec2, at now: Double) {
        pointerLeave(at: now)
        pointerPosition = point
        appDragState.preview.pointerLeft = true
    }

    internal func releaseRemoteAppDragPointer(at now: Double) {
        primaryPointerHeld = false
        pressActivations.end(.primary)
        inputMachines.pressedLeft = false
        pointerLeave(at: now)
        appDragPointerLeave()
        appDragState.handoff = nil
    }

    internal func finishCoveredAppDragRelease(outside: Bool, screen: (Int32, Int32)?, at now: Double) -> Bool {
        let s = appDragState
        guard let active = s.phase.draggingIds, s.store.take(ifId: active.id) != nil else { return false }
        releaseRemoteAppDragPointer(at: now)
        let outcome: PayloadDragOutcome = outside ? .releasedOutside(screen: screen) : .cancelled
        for effect in stepAppDrag(&s.phase, .cancel) {
            if case .finish(_, let source, _) = effect { queueAppDrag(.end(path: source, outcome: outcome)) }
        }
        return true
    }
}

/// One native window participating in a single routing decision. AppKit can
/// express the target point in its own backing scale using projectedScreen.
@MainActor
internal struct AppDragDestination {
    let slot: Int
    let runtime: any AppDragEndpoint
    let nativeId: UInt64?
    let visible: Bool
    let alwaysOnTop: Bool
    let now: Double
    var projectedScreen: (Int32, Int32)?
    var prepare: () -> Void = {}
    var redraw: () -> Void = {}

    func candidate(at screen: (Int32, Int32)) -> AppDragTargetCandidate {
        let position = projectedScreen ?? screen
        return AppDragTargetCandidate(
            slot: slot, nativeId: nativeId, visible: visible, alwaysOnTop: alwaysOnTop,
            containsPoint: visible && runtime.windowPointFromScreen(position.0, position.1) != nil
        )
    }
}

extension CrossWindowAppDragRouting {
    /// Production routing chooses one visible window before invoking handlers.
    /// Peer callbacks are sequential. A missed remote release cannot fall
    /// through to an accepting element underneath the selected window.
    @MainActor
    internal static func route(
        source: AppDragDestination, point: Vec2, release: Bool, top: AppDragTopWindow,
        peers: [AppDragDestination], focus: AppDragFocusOrder
    ) -> Outcome {
        let rt = source.runtime
        guard let screen = rt.appDragScreenPoint(point) else { return .passThrough }
        var candidates = ([source] + peers).map { $0.candidate(at: screen) }
        // The source can occupy any slot in the native window list. Preserve
        // reverse creation order as a tie-breaker on hosts without hit tests.
        if top == .unsupported { candidates.sort { $0.slot < $1.slot } }
        let target = AppDragTarget.resolve(candidates, top: top, focus: focus)
        for peer in peers where target != .window(peer.slot) {
            if peer.runtime.clearCrossWindowAppDragHover(at: peer.now) { peer.redraw() }
        }
        if target == .window(source.slot) {
            rt.resetAppDragOutsideHandoff()
            return .passThrough
        }
        source.prepare()
        var delivered = false
        var handled = true
        switch target {
        case .window(let slot):
            if let peer = peers.first(where: { $0.slot == slot && $0.visible }) {
                peer.prepare()
                delivered = peer.runtime.dispatchAppDrag(screen: peer.projectedScreen ?? screen,
                                                        release: release, at: peer.now)
                if delivered { peer.redraw() }
            }
            if release {
                if delivered {
                    rt.releaseRemoteAppDragPointer(at: source.now)
                } else {
                    _ = rt.finishCoveredAppDragRelease(outside: true, screen: screen, at: source.now)
                }
            } else {
                rt.resetAppDragOutsideHandoff()
                rt.trackCoveredAppDragMove(to: point, at: source.now)
            }
        case .ownChrome, .outside:
            let outside = target == .outside
            if release {
                handled = rt.finishCoveredAppDragRelease(outside: outside, screen: outside ? screen : nil, at: source.now)
            } else if !outside || !rt.tryHandoffAppDragToDragOut(at: point, now: source.now) {
                rt.trackCoveredAppDragMove(to: point, at: source.now)
            }
        }
        if handled { source.redraw() }
        for peer in peers where peer.runtime.hasAppDragPending { peer.redraw() }
        return Outcome(routed: (x: screen.0, y: screen.1, release: release), deliveredRemote: delivered,
                       sourceHandlesEvent: !handled)
    }
}
