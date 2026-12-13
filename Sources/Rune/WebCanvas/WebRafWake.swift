/// Browser wake policy shared by all canvas hosts. One canvas's pending
/// display callback must never suppress a different canvas's timer.
enum WebRafState: Equatable, Sendable {
    case idle, armed, occluded, occludedDirty

    var isOccluded: Bool { self == .occluded || self == .occludedDirty }
}

enum WebRafEvent: Equatable, Sendable {
    case requestRedraw, coveredDirty, redrawDelivered, occluded(Bool), reset
}

enum WebRafEffect: Equatable, Sendable {
    case requestRedraw, needsRedraw
}

enum CanvasWakeAction: Equatable, Sendable {
    case waitOnly, requestRedraw, waitUntil(Double)
}

extension WebMath {
    static func initialWebRafState(occluded: Bool, hidden: Bool) -> WebRafState {
        occluded || hidden ? .occluded : .idle
    }

    static func webTimerWakeCovered(_ raf: WebRafState, hidden: Bool, suspended: Bool) -> Bool {
        raf.isOccluded || webWakeCovered(hidden: hidden, suspended: suspended)
    }

    static func webCanvasWakeCovered(_ raf: WebRafState, hidden: Bool, suspended: Bool) -> Bool {
        webTimerWakeCovered(raf, hidden: hidden, suspended: suspended)
    }

    /// Mirrors the handle and visibility transitions in rune-web-wake.mjs.
    @discardableResult
    static func stepWebRaf(_ raf: inout WebRafState, event: WebRafEvent) -> WebRafEffect? {
        switch event {
        case .requestRedraw:
            if raf == .idle { raf = .armed }
            return .requestRedraw
        case .coveredDirty:
            if raf.isOccluded { raf = .occludedDirty }
        case .redrawDelivered:
            if raf == .armed { raf = .idle }
            if raf == .occludedDirty { raf = .occluded }
        case .occluded(true):
            if !raf.isOccluded { raf = .occluded }
        case .occluded(false):
            if raf.isOccluded {
                let dirty = raf == .occludedDirty
                raf = .idle
                if dirty { return .needsRedraw }
            }
        case .reset: raf = .idle
        }
        return nil
    }

    static func planCanvasWake(_ raf: WebRafState, hidden: Bool, suspended: Bool, deadline: Double?,
                               elapsed: Double, polledAt: Double) -> CanvasWakeAction {
        guard let deadline else { return .waitOnly }
        if webTimerWakeCovered(raf, hidden: hidden, suspended: suspended) {
            return .waitUntil(webHiddenTimerTarget(deadline: deadline, polledAt: polledAt))
        }
        if raf == .armed { return .waitOnly }
        return deadline <= elapsed ? .requestRedraw : .waitUntil(deadline)
    }
}

enum WebTimerWakeAction: Equatable, Sendable {
    case noRedraw, requestRedrawUncapped, requestRedrawCapped
}

struct WebAppWakeInput: Equatable, Sendable {
    var isAppWake = true
    var covered = false
    var hostChanged = false
    var hadUpdates = false
    var updatesChanged = false
    var explicitWake = false
    var compositorAnimating = false
}

enum WebAppWakePlan: Equatable, Sendable {
    case quietNoOp, tryQuietAppPoll, redraw(invalidate: Bool)
}

extension WebMath {
    static func requestWebRedrawCapped(
        _ raf: inout WebRafState, cap: inout FrameCap, at now: Double
    ) -> WebRafEffect? {
        if raf == .idle, case .defer = cap.request(at: now) { return nil }
        return stepWebRaf(&raf, event: .requestRedraw)
    }

    /// One canvas's cap cannot suppress another canvas's poll or a rest
    /// deadline. A hidden canvas runs only its own covered timer.
    static func planCanvasWakeWithCap(
        _ raf: WebRafState, hidden: Bool, suspended: Bool, runtimeDeadline: Double?,
        capDeadline: Double?, restDeadline: Double?, capNextAllowed: Double?,
        elapsed: Double, polledAt: Double
    ) -> CanvasWakeAction {
        if webTimerWakeCovered(raf, hidden: hidden, suspended: suspended) {
            return planCanvasWake(raf, hidden: hidden, suspended: suspended, deadline: runtimeDeadline,
                                  elapsed: elapsed, polledAt: polledAt)
        }
        if raf == .armed { return .waitOnly }
        if let capDeadline, capDeadline <= elapsed { return .requestRedraw }
        let due = runtimeDeadline.map { max($0, capNextAllowed ?? $0) }
        if let due, due <= elapsed { return .requestRedraw }
        let earliest = min(due ?? .infinity, capDeadline ?? .infinity, restDeadline ?? .infinity)
        return earliest.isFinite ? .waitUntil(earliest) : .waitOnly
    }

    static func decideWebTimerWake(
        capDue: Bool, restNeedsRedraw: Bool, runtimeDue: Bool, restingPoll: Bool?
    ) -> WebTimerWakeAction {
        if capDue { return .requestRedrawUncapped }
        if restNeedsRedraw { return .requestRedrawCapped }
        if !runtimeDue || restingPoll == false { return .noRedraw }
        return .requestRedrawCapped
    }

    static func planWebAppWake(_ input: WebAppWakeInput) -> WebAppWakePlan {
        if input.hostChanged || input.compositorAnimating || !input.isAppWake {
            return .redraw(invalidate: input.hostChanged && !input.hadUpdates)
        }
        if input.updatesChanged { return .redraw(invalidate: false) }
        if input.hadUpdates && !input.explicitWake { return .quietNoOp }
        if input.covered { return .redraw(invalidate: false) }
        return .tryQuietAppPoll
    }
}
