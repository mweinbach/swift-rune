/// Handles the two-finger double-tap gesture used by VoiceOver.
public typealias MagicTapHandler<State> = (inout State, inout Tx) -> Bool

extension El {
    /// Offers Magic Tap to the nearest eligible ancestor first. Return false
    /// to keep looking for a handler in the current modal scope.
    public consuming func onMagicTap(_ handler: @escaping MagicTapHandler<State>) -> Self {
        var copy = self
        copy.handlers.onMagicTap = handler
        return copy
    }
}

extension App {
    /// Handles Magic Tap after the VoiceOver focus chain declines the gesture.
    public func onMagicTap(_ handler: @escaping MagicTapHandler<State>) -> Self {
        var copy = self
        copy.onMagicTapHook = handler
        return copy
    }
}

extension Runtime {
    /// Tries keyboard focus and its live ancestors, then the application.
    @discardableResult
    public func performMagicTap() -> Bool { dispatchMagicTap(target: nil) }

    /// VoiceOver may focus a static label that cannot receive keyboard focus.
    /// A stale node must fall back to the app, never an unrelated focused item.
    @discardableResult
    public func performMagicTapNode(_ target: String) -> Bool { dispatchMagicTap(target: target) }

    private func dispatchMagicTap(target: String?) -> Bool {
        guard !inMagicTap, !isPanicked else { return false }
        inMagicTap = true
        defer { inMagicTap = false }
        enterWindowTurn()
        defer { leaveWindowTurn() }

        var chain: [(index: Int, path: String, handler: MagicTapHandler<State>)] = []
        var cursor: Int?
        if let target {
            cursor = a11yTargetIndex(target)
        } else {
            cursor = focusedPath.flatMap { nodeByPath[$0] }
        }
        while let index = cursor, a11yAllowed(index), !subtreeExiting(index) {
            let node = flatNodes[index]
            if !isNodeDisabled(index), node.el.hasAuthoredHandlers, let handler = node.el.handlers.onMagicTap {
                chain.append((index, node.path, handler))
            }
            cursor = node.ancestorIndex
        }
        guard !chain.isEmpty || onMagicTap != nil else { return false }
        let time = currentTime
        var tx = makeTx(at: time)
        func offer(_ handler: MagicTapHandler<State>, element: String? = nil) -> Bool {
            let accepted = invokeInputHandler(&tx, element: element, onFailure: false, handler)
            return Tx.took(accepted, &tx)
        }
        for candidate in chain {
            if offer(candidate.handler, element: candidate.path) {
                logEvent("magic_tap \(candidate.path)")
                if isNodeLocalOnly(candidate.index) { tx.localOnly() }
                applyTx(tx, at: time, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, liveOnlyLabel: "onMagicTap")
                return true
            }
            if tx.discardedForPanic || isPanicked { return false }
        }
        guard let app = onMagicTap, offer(app) else { return false }
        logEvent("magic_tap app")
        applyTx(tx, at: time, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, liveOnlyLabel: "onMagicTap")
        return true
    }
}

/// UIKit may deliver the same unhandled gesture to the element and its view
/// synchronously. Only suppress that immediate fallback, never the next turn.
struct IOSMagicTapRoute {
    var voiceOverFocus: String?
    private var declined = false
    private var generation: UInt64 = 0

    mutating func lostFocus(_ node: String) {
        if let voiceOverFocus, TextUTF8Key.equalBytes(voiceOverFocus, node) { self.voiceOverFocus = nil }
    }

    mutating func begin(target: String?) -> Bool {
        generation &+= 1
        defer { declined = false }
        return target != nil || !declined
    }

    mutating func markDeclined() -> UInt64 {
        declined = true
        return generation
    }

    mutating func clearDecline(_ token: UInt64) {
        if generation == token { declined = false }
    }

    mutating func reset() {
        voiceOverFocus = nil
        generation &+= 1
        declined = false
    }
}
