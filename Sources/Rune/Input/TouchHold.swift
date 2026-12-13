/// Direct host timers on desktop and mobile. Browser timers need a second
/// event-loop turn to let queued movement or release cancel the hold.
internal enum TouchHoldPolicy: Sendable, Equatable {
    case directTimer, confirmingTimer, hostContextMenu

    func timeout(_ delay: Double) -> Double {
        let base = delay.isFinite && delay > 0 ? delay : 0.5
        return self == .hostContextMenu ? max(1.7, base) : base
    }

    func deadline(now: Double, eventTime: Double, delay: Double) -> Double {
        let timeout = timeout(delay)
        let lag = now - eventTime
        if self != .directTimer && eventTime.isFinite && lag > 0 && lag < timeout {
            return now + (timeout - lag)
        }
        return now + timeout
    }
}

internal enum TouchHoldCommand: Sendable, Equatable {
    case confirm(AttemptToken), cancel
}

internal struct TouchHoldTimer: Sendable {
    private enum Phase {
        case idle, armed(AttemptToken, Double), confirming(AttemptToken), fired
    }

    var policy = TouchHoldPolicy.directTimer
    private var phase: Phase = .idle
    private var sequence = Seq()
    private var command: TouchHoldCommand?

    var deadline: Double? {
        if case .armed(_, let due) = phase { return due }
        return nil
    }

    mutating func takeCommand() -> TouchHoldCommand? {
        defer { command = nil }
        return command
    }

    mutating func start(now: Double, eventTime: Double, delay: Double, explicit: Bool) -> Double {
        cancel()
        // Only the generic secondary menu may defer to a browser-generated hold.
        let effective = explicit && policy == .hostContextMenu ? TouchHoldPolicy.confirmingTimer : policy
        let due = effective.deadline(now: now, eventTime: eventTime, delay: delay)
        phase = .armed(sequence.nextAttempt(), due)
        return due
    }

    mutating func tick(at now: Double) -> Bool {
        guard case .armed(let attempt, let due) = phase, now >= due else { return false }
        if policy == .directTimer {
            phase = .fired
            return true
        }
        phase = .confirming(attempt)
        command = .confirm(attempt)
        return false
    }

    mutating func confirm(_ attempt: AttemptToken) -> Bool {
        guard case .confirming(let expected) = phase, expected == attempt else { return false }
        phase = .fired
        return true
    }

    mutating func hostHold() -> Bool {
        switch phase {
        case .idle, .fired: return false
        case .confirming: command = .cancel
        case .armed: break
        }
        phase = .fired
        return true
    }

    mutating func cancel() {
        if case .confirming = phase { command = .cancel }
        phase = .idle
    }
}
