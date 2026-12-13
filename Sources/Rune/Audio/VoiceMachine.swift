/// Deterministic lifecycle. Device changes debounce on a monotonic clock. A server reset
/// replaces the unit immediately and invalidates old route-change deadlines.
internal struct VoiceMachine {
    enum Event: Sendable {
        case start, stop, startSucceeded
        case startFailed(String)
        case deviceChanged(now: Double)
        case settleDue(AttemptToken, now: Double)
        case interruptionBegan, interruptionEnded(shouldResume: Bool)
        case mediaServerReset, enterBackground, enterForeground
        case syncMute, syncEcho, shutdown
    }

    enum Effect: Equatable {
        case startDevice, stopDevice, rebuildDevice, disposeDevice
        case applyMute, applyEcho
        case waitUntil(Double)
        case emit(VoiceEvent)
    }

    private(set) var state = VoiceState.stopped
    private var attempts = Seq()
    private var rebuildEvent = VoiceEvent.deviceChanged
    private(set) var deadline: (attempt: AttemptToken, due: Double)?
    let settleDelay: Double

    init(settleDelay: Double = 0.2) {
        self.settleDelay = settleDelay.isFinite ? max(0, settleDelay) : 0.2
    }

    mutating func step(_ event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.stopped, .start), (.failed, .start), (.interrupted, .start):
            state = .starting
            return .one(.startDevice)
        case (.failed, .stop):
            state = .stopped
            return .one(.emit(.stopped))
        case (.starting, .stop), (.running, .stop), (.rebuilding, .stop), (.interrupted, .stop):
            deadline = nil
            state = .stopped
            return .two(.stopDevice, .emit(.stopped))
        case (.starting, .startSucceeded):
            state = .running
            return .one(.emit(.started))
        case (.rebuilding, .startSucceeded) where deadline == nil:
            state = .running
            return .one(.emit(rebuildEvent))
        case (.starting, .startFailed(let reason)), (.rebuilding, .startFailed(let reason)):
            state = .failed(reason)
            deadline = nil
            return .one(.emit(.failed(reason)))
        case (.running, .deviceChanged(let now)), (.starting, .deviceChanged(let now)),
             (.rebuilding, .deviceChanged(let now)):
            if state != .rebuilding { rebuildEvent = .deviceChanged }
            state = .rebuilding
            let due = now + settleDelay
            deadline = (attempts.nextAttempt(), due)
            return .one(.waitUntil(due))
        case (.rebuilding, .settleDue(let attempt, let now)):
            guard let current = deadline, current.attempt == attempt, now >= current.due else { return .none }
            deadline = nil
            return .one(.rebuildDevice)
        case (.starting, .interruptionBegan), (.running, .interruptionBegan), (.rebuilding, .interruptionBegan):
            deadline = nil
            state = .interrupted
            return .two(.stopDevice, .emit(.interrupted))
        case (.interrupted, .interruptionEnded(true)):
            state = .starting
            return .two(.emit(.interruptionEnded(resumed: true)), .startDevice)
        case (.interrupted, .interruptionEnded(false)):
            state = .stopped
            return .one(.emit(.interruptionEnded(resumed: false)))
        case (.starting, .mediaServerReset), (.running, .mediaServerReset), (.rebuilding, .mediaServerReset):
            _ = attempts.next()
            deadline = nil
            state = .rebuilding
            rebuildEvent = .mediaServerReset
            return .one(.rebuildDevice)
        case (.interrupted, .mediaServerReset):
            state = .stopped
            return .two(.disposeDevice, .emit(.mediaServerReset))
        case (.stopped, .mediaServerReset), (.failed, .mediaServerReset):
            return .one(.disposeDevice)
        case (.starting, .syncMute), (.running, .syncMute):
            return .one(.applyMute)
        case (.starting, .syncEcho), (.running, .syncEcho):
            return .one(.applyEcho)
        case (_, .shutdown):
            state = .stopped
            deadline = nil
            return .one(.disposeDevice)
        default:
            return .none
        }
    }
}
