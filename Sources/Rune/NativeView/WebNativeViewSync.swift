import Foundation

struct WebNativeViewSync {
    private var previous: [WebNativeViewPlan] = []

    private struct Packet: Encodable {
        var slots: [WebNativeViewPlan]?
        var command: Command?
    }

    private struct Command: Encodable {
        var kind: String
        var id: String?
        var backward: Bool?
        var seq: UInt64?

        init(_ command: NativeResponderCommand) {
            switch command {
            case .enter(let view, let dir, let token):
                kind = "enter"
                id = String(view.rawValue)
                backward = dir == .backward
                seq = token
            case .reclaim(let view):
                kind = "reclaim"
                id = view.map { String($0.rawValue) }
            }
        }
    }

    mutating func take(_ draws: [NativeViewDraw], scale: Float, documentOffset: Double,
                       command: NativeResponderCommand?) -> Data? {
        guard !draws.isEmpty || !previous.isEmpty || command != nil else { return nil }
        let plans = WebNativeViewPlan.build(draws.filter { $0.view != nil }, scale: scale, documentOffset: documentOffset)
        let changed = plans != previous
        guard changed || command != nil else { return nil }
        let packet = Packet(slots: changed ? plans : nil, command: command.map(Command.init))
        guard let data = try? JSONEncoder().encode(packet) else { return nil }
        previous = plans
        return data
    }
}

extension WebAppHost {
    /// A focus notification may return from a microtask after its target
    /// disappeared or another view requested entry. Only the owner can blur.
    internal func handleNativeViewFocus(id: String?, event: String?, seq: UInt64?,
                                        backward: Bool?, at now: Double) -> Bool {
        guard let id, let raw = UInt64(id), raw != 0, let state = runtime.nativeViewState else { return false }
        let view = NativeViewId(rawValue: raw)
        let signal: NativeFocusEvent
        switch event {
        case "entered":
            guard let seq else { return false }
            signal = .entered(view: view, seq: seq)
        case "refused":
            guard let seq else { return false }
            signal = .refused(view: view, seq: seq)
        case "clicked_in":
            guard state.draws.contains(where: { $0.viewId == view && $0.view != nil && !$0.inert }) else { return false }
            signal = .clickedIn(view: view)
        case "tabbed_out":
            signal = .tabbedOut(view: view, dir: NativeFocusDirection(backward: backward ?? false))
        case "blurred":
            guard case .hosted(let owner, _) = state.focus.owner, view == owner else { return false }
            if config.preserveHostFocus {
                runtime.releaseHostFocus(nil, at: now)
            } else {
                var tx = runtime.makeTx(at: now)
                tx.blur()
                runtime.applyTx(tx, at: now)
            }
            finishActivation(at: now, activate: false)
            return true
        default: return false
        }
        guard runtime.applyNativeViewFocusEvents([signal], at: now) else { return false }
        let activate = event == "tabbed_out" && state.focus.owner == .rune
            && (!config.preserveHostFocus || runtime.focusedPath != nil)
        finishActivation(at: now, activate: activate)
        return true
    }
}
