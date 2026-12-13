#if !RuneKitCoreOnly || RuneKitNumberPad
import Rune

public enum BackspaceHold: Sendable, Hashable {
    case clear, `repeat`, off
}

/// Hold timing in seconds. A nonpositive or nonfinite delay disables its timer.
public struct NumberPadHoldConfig: Sendable, Equatable {
    public static let defaultClearDelay: Double = 0.55
    public static let defaultRepeatDelay: Double = 0.40
    public static let defaultRepeatInterval: Double = 0.08

    public var mode: BackspaceHold
    public var clearDelay: Double
    public var repeatDelay: Double
    public var repeatInterval: Double

    public init(
        mode: BackspaceHold = .clear,
        clearDelay: Double = Self.defaultClearDelay,
        repeatDelay: Double = Self.defaultRepeatDelay,
        repeatInterval: Double = Self.defaultRepeatInterval
    ) {
        self.mode = mode
        self.clearDelay = clearDelay
        self.repeatDelay = repeatDelay
        self.repeatInterval = repeatInterval
    }
}

public enum NumberPadPhase: Sendable, Equatable {
    case idle
    case holdingClear(attempt: AttemptToken, due: Double)
    case cleared
    case holdingRepeat(attempt: AttemptToken, due: Double)
    case repeating(attempt: AttemptToken, due: Double)
}

public enum NumberPadEvent: Sendable, Equatable {
    case backspaceDown(now: Double, config: NumberPadHoldConfig)
    case tick(now: Double)
    case timeout(attempt: AttemptToken, now: Double)
    case backspaceUp, cancel, reset
}

public enum NumberPadEffect: Sendable, Equatable {
    case wakeAt(attempt: AttemptToken, due: Double)
    case emit(PadKey)
}

/// Pure hold state for one pad. Attempts prevent a delayed wake from firing
/// after cancellation or after another press begins.
public struct NumberPadState: Sendable, Equatable {
    public private(set) var phase: NumberPadPhase = .idle
    private var seq = Seq()
    private var config = NumberPadHoldConfig()
    private var suppressNextPress = false

    public init() {}

    public var isHolding: Bool { phase != .idle }

    public var due: (attempt: AttemptToken, due: Double)? {
        switch phase {
        case let .holdingClear(attempt, due), let .holdingRepeat(attempt, due), let .repeating(attempt, due):
            (attempt, due)
        case .idle, .cleared: nil
        }
    }

    public mutating func takeSuppressPress() -> Bool {
        defer { suppressNextPress = false }
        return suppressNextPress
    }

    public mutating func step(_ event: NumberPadEvent) -> Effects<NumberPadEffect> {
        switch event {
        case .backspaceDown(let now, let config):
            self.config = config
            suppressNextPress = false
            phase = .idle
            let delay = config.mode == .clear ? config.clearDelay : config.repeatDelay
            guard config.mode != .off, let deadline = validDue(now, delay) else { return .none }
            let token = seq.nextAttempt()
            phase = config.mode == .clear
                ? .holdingClear(attempt: token, due: deadline)
                : .holdingRepeat(attempt: token, due: deadline)
            return .one(.wakeAt(attempt: token, due: deadline))
        case .tick(let now):
            return advance(to: now)
        case .timeout(let attempt, let now):
            guard let due, attempt == due.attempt else { return .none }
            return advance(to: now.isFinite ? max(now, due.due) : due.due)
        case .backspaceUp:
            switch phase {
            case .cleared, .repeating: suppressNextPress = true
            default: suppressNextPress = false
            }
            phase = .idle
        case .cancel, .reset:
            suppressNextPress = false
            phase = .idle
        }
        return .none
    }

    private func validDue(_ now: Double, _ delay: Double) -> Double? {
        guard now.isFinite, delay.isFinite, delay > 0 else { return nil }
        let deadline = now + delay
        return deadline.isFinite ? deadline : nil
    }

    private mutating func advance(to now: Double) -> Effects<NumberPadEffect> {
        guard now.isFinite, var next = due?.due, now >= next else { return .none }
        if case .holdingClear = phase {
            phase = .cleared
            return .one(.emit(.clear))
        }

        // Bound catch-up work after suspension and schedule from the current
        // time if an entire burst was consumed.
        var effects = Effects<NumberPadEffect>.none
        for _ in 0..<32 where now >= next {
            effects.push(.emit(.backspace))
            guard let advanced = validDue(next, config.repeatInterval) else {
                phase = .repeating(attempt: seq.nextAttempt(), due: .infinity)
                return effects
            }
            next = advanced
        }
        if now >= next {
            guard let resynced = validDue(now, config.repeatInterval) else {
                phase = .idle
                return effects
            }
            next = resynced
        }
        let token = seq.nextAttempt()
        phase = .repeating(attempt: token, due: next)
        effects.push(.wakeAt(attempt: token, due: next))
        return effects
    }

    public mutating func beginBackspaceTx(_ config: NumberPadHoldConfig, _ tx: inout Tx) {
        for case let .wakeAt(_, deadline) in step(.backspaceDown(now: tx.clock, config: config)) {
            tx.wakeAt(deadline)
        }
    }

    public mutating func endBackspace() { _ = step(.backspaceUp) }
    public mutating func cancel() { _ = step(.cancel) }

    @discardableResult
    public mutating func reset() -> Bool {
        let active = isHolding || suppressNextPress
        _ = step(.reset)
        return active
    }

    public mutating func pollWithWake(_ now: Double) -> (keys: [PadKey], wake: Double?) {
        var keys: [PadKey] = []
        var wake: Double?
        for effect in step(.tick(now: now)) {
            switch effect {
            case .wakeAt(_, let deadline): wake = deadline
            case .emit(let key): keys.append(key)
            }
        }
        return (keys, wake)
    }

    public mutating func poll(_ now: Double) -> [PadKey] { pollWithWake(now).keys }

    public mutating func pollTx(_ tx: inout Tx) -> [PadKey] {
        let (keys, wake) = pollWithWake(tx.clock)
        if let wake { tx.wakeAt(wake) }
        return keys
    }
}
#endif
