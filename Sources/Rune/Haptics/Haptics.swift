import Foundation

// MARK: - System Haptic Feedback (`crates/rune/src/haptics.rs`)

/// Constants for the per-runtime haptic cooldown and bounded ring buffer (`haptics.rs`).
public enum HapticConstants {
    /// Requests kept for the host before the oldest is dropped (`MAX_PENDING`).
    public static let maxPending: Int = 32
    /// Minimum runtime-clock interval (30 ms) between repeated identical `Haptic` requests (`COOLDOWN_SECS`).
    public static let cooldownSeconds: Double = 0.030
}

/// Phase of the per-runtime haptic cooldown state machine on the runtime clock (`haptics::CooldownState`).
public enum HapticCooldownState: Sendable, Equatable {
    /// No active cooldown window; any haptic fires immediately.
    case idle
    /// `last` fired at `since`; repeats of `last` are suppressed until `until`, while any
    /// different `Haptic` variant fires immediately and starts a fresh window.
    case cooling(last: Haptic, since: Double, until: Double)
}

/// Events fed into `stepHapticCooldown` (`haptics::CooldownEvent`).
public enum HapticCooldownEvent: Sendable, Equatable {
    /// A handler requested `haptic` at runtime clock `now`.
    case request(haptic: Haptic, now: Double)
    /// Runtime clock advanced to `now` (returns `.cooling` to `.idle` once due).
    case tick(now: Double)
}

/// Effects returned by `stepHapticCooldown` (`haptics::CooldownEffect`).
public enum HapticCooldownEffect: Sendable, Equatable {
    /// Enqueue `haptic` for the host to play.
    case emit(Haptic)
}

/// Pure transition for the 30 ms same-kind haptic cooldown on the runtime clock (`haptics::step_cooldown`).
@discardableResult
public func stepHapticCooldown(
    state: inout HapticCooldownState,
    event: HapticCooldownEvent
) -> [HapticCooldownEffect] {
    switch event {
    case .tick(let now):
        if case let .cooling(_, since, until) = state, (now < since || now >= until) {
            state = .idle
        }
        return []
    case .request(let haptic, let now):
        let suppressed: Bool
        if case let .cooling(last, since, until) = state,
           last == haptic,
           now >= since,
           now < until {
            suppressed = true
        } else {
            suppressed = false
        }
        if suppressed {
            return []
        }
        state = .cooling(last: haptic, since: now, until: now + HapticConstants.cooldownSeconds)
        return [.emit(haptic)]
    }
}

/// Bounded 32-entry ring buffer + 30 ms same-kind cooldown state machine (`haptics::Haptics`).
public struct HapticQueue: Sendable, Equatable {
    public private(set) var cooldown: HapticCooldownState = .idle
    private var ring: [Haptic]
    private var head: Int = 0
    private var countStorage: Int = 0

    public init() {
        self.ring = Array(repeating: .selection, count: HapticConstants.maxPending)
    }

    public var isEmpty: Bool { countStorage == 0 }
    public var count: Int { countStorage }

    /// Passes a single request through the 30 ms same-kind cooldown at `now` and returns
    /// `.performed` if admitted or `.throttled` if suppressed.
    @discardableResult
    public mutating func push(_ haptic: Haptic, at now: Double) -> HapticOutcome {
        let effects = stepHapticCooldown(state: &cooldown, event: .request(haptic: haptic, now: now))
        guard !effects.isEmpty else { return .throttled }
        for effect in effects {
            if case .emit(let emitted) = effect {
                enqueue(emitted)
            }
        }
        return .performed
    }

    /// Passes `requests` through the 30 ms same-kind cooldown at `now` (`Haptics::push_at`).
    public mutating func push<S: Sequence>(_ requests: S, at now: Double) where S.Element == Haptic {
        for haptic in requests {
            _ = push(haptic, at: now)
        }
    }

    private mutating func enqueue(_ haptic: Haptic) {
        let cap = HapticConstants.maxPending
        if countStorage == cap {
            ring[head] = haptic
            head = (head + 1) % cap
        } else {
            let tail = (head + countStorage) % cap
            ring[tail] = haptic
            countStorage += 1
        }
    }

    /// Discards all pending haptics without allocating.
    public mutating func clear() {
        head = 0
        countStorage = 0
    }

    /// Drains all pending haptics in FIFO order into `body` (`Haptics::drain_into`).
    public mutating func drainInto(_ body: (Haptic) -> Void) {
        let len = countStorage
        let start = head
        head = 0
        countStorage = 0
        let cap = HapticConstants.maxPending
        for i in 0..<len {
            body(ring[(start + i) % cap])
        }
    }

    /// Drains all pending haptics in FIFO order (`Haptics::take`).
    public mutating func take() -> [Haptic] {
        guard countStorage > 0 else { return [] }
        var out: [Haptic] = []
        out.reserveCapacity(countStorage)
        drainInto { out.append($0) }
        return out
    }

    /// Drains pending haptics for a live host: when `play` and `openUrlsNatively` are true,
    /// performs them via `perform`; otherwise discards them (`haptics::flush_live` / `flush_with`).
    public mutating func flush(
        play: Bool,
        openUrlsNatively: Bool,
        perform: (Haptic) -> Void = { AppleHaptics.perform($0) }
    ) {
        guard !isEmpty else { return }
        if play && openUrlsNatively {
            drainInto(perform)
        } else {
            clear()
        }
    }
}

/// Convenience aliases matching upstream `ImpactStrength::Soft` / `Rigid` onto Wave 1A's `ImpactStrength`.
public extension ImpactStrength {
    static let soft: ImpactStrength = .light
    static let rigid: ImpactStrength = .heavy
}
