/// Deferred web accessibility work. The original dirty time follows a
/// change through every handoff between a settle timer and an idle callback.
public enum WebA11yScheduleState: Sendable, Equatable, Hashable {
    case clean
    case cooldown(flushedAt: Double)
    case commitDefer(attempt: AttemptToken, since: Double, due: Double)
    case scrollDefer(attempt: AttemptToken, since: Double, due: Double)
    case idlePending(attempt: AttemptToken, forced: Bool, since: Double = 0)

    public static let scrollSettleSeconds: Double = 0.150
    public static let idleTimeoutSeconds: Double = 0.250
    public static let commitCoalesceSeconds: Double = 0.250
    public static let scrollMaxDeferSeconds: Double = 0.750

    /// No outstanding callback. A recent flush can still coalesce the next commit.
    public var isClean: Bool {
        switch self {
        case .clean, .cooldown: true
        default: false
        }
    }
}

public enum WebA11yScheduleEvent: Sendable, Equatable, Hashable {
    case frame(now: Double, document: Bool, dirty: Bool, scrolling: Bool, nonVirtualCommit: Bool)
    case settleDue(attempt: AttemptToken, now: Double, scrolling: Bool)
    case idleDue(attempt: AttemptToken, now: Double, scrolling: Bool)
    case consumerDemand
}

public enum WebA11yScheduleEffect: Sendable, Equatable, Hashable {
    case flushNow
    case scheduleSettle(attempt: AttemptToken, delaySeconds: Double)
    case scheduleIdle(attempt: AttemptToken, timeoutSeconds: Double)
    case cancelTimers
}

public enum WebA11yScheduler {
    public static func step(
        seq: inout Seq,
        state: inout WebA11yScheduleState,
        event: WebA11yScheduleEvent
    ) -> Effects<WebA11yScheduleEffect> {
        typealias State = WebA11yScheduleState
        typealias Work = Effects<WebA11yScheduleEffect>
        let settle = State.scrollSettleSeconds
        let cap = State.scrollMaxDeferSeconds

        func clean(flush: Bool) -> Work {
            let pending = !state.isClean
            state = .clean
            if pending { return flush ? .two(.cancelTimers, .flushNow) : .one(.cancelTimers) }
            return flush ? .one(.flushNow) : .none
        }

        func idle(since: Double, now: Double) -> Work {
            let token = seq.nextAttempt()
            state = .idlePending(attempt: token, forced: now >= since + cap, since: since)
            return .one(.scheduleIdle(attempt: token, timeoutSeconds: State.idleTimeoutSeconds))
        }

        func wait(since: Double, now: Double, due: Double, scroll: Bool) -> Work {
            let token = seq.nextAttempt()
            state = scroll ? .scrollDefer(attempt: token, since: since, due: due)
                           : .commitDefer(attempt: token, since: since, due: due)
            let delay = scroll && due == now + settle ? settle : max(0, due - now)
            return .one(.scheduleSettle(attempt: token, delaySeconds: delay))
        }

        func scrolling(since: Double, now: Double) -> Work {
            guard now < since + cap else { return idle(since: since, now: now) }
            return wait(since: since, now: now, due: min(now + settle, since + cap), scroll: true)
        }

        switch event {
        case .consumerDemand:
            return clean(flush: true)
        case .frame(_, document: true, let dirty, _, _):
            return clean(flush: dirty)
        case .frame(let now, document: false, let dirty, let moving, let nonVirtual):
            if moving {
                switch state {
                case .clean, .cooldown:
                    return dirty ? scrolling(since: now, now: now) : .none
                case .idlePending(let token, let forced, let since):
                    if forced || now >= since + cap {
                        state = .idlePending(attempt: token, forced: true, since: since)
                        return .none
                    }
                    return scrolling(since: since, now: now)
                case .commitDefer(_, let since, _):
                    return scrolling(since: since, now: now)
                case .scrollDefer(let token, let since, let due):
                    if now < due && now < since + cap {
                        // The armed callback will read the updated deadline.
                        state = .scrollDefer(attempt: token, since: since, due: min(now + settle, since + cap))
                        return .none
                    }
                    return scrolling(since: since, now: now)
                }
            }
            if !dirty {
                if case .cooldown(let flushed) = state, now < flushed + State.commitCoalesceSeconds { return .none }
                return clean(flush: false)
            }
            switch state {
            case .clean:
                return idle(since: now, now: now)
            case .cooldown(let flushed):
                let due = flushed + State.commitCoalesceSeconds
                if now >= due { return idle(since: now, now: now) }
                return wait(since: now, now: now, due: due, scroll: false)
            case .commitDefer(_, let since, let due):
                return now >= min(due, since + cap) ? idle(since: since, now: now) : .none
            case .scrollDefer(_, let since, let due):
                return nonVirtual || now >= min(due, since + cap) ? idle(since: since, now: now) : .none
            case .idlePending(let token, false, let since) where now >= since + cap:
                state = .idlePending(attempt: token, forced: true, since: since)
                return .none
            case .idlePending:
                return .none
            }
        case .settleDue(let token, let now, let moving):
            let since: Double, due: Double, scroll: Bool
            switch state {
            case .commitDefer(token, let start, let end): (since, due, scroll) = (start, end, false)
            case .scrollDefer(token, let start, let end): (since, due, scroll) = (start, end, true)
            default: return .none
            }
            if moving { return scrolling(since: since, now: now) }
            if now < min(due, since + cap) { return wait(since: since, now: now, due: due, scroll: scroll) }
            return idle(since: since, now: now)
        case .idleDue(let token, let now, let moving):
            guard case .idlePending(token, let forced, let since) = state else { return .none }
            if moving && !forced && now < since + cap { return scrolling(since: since, now: now) }
            state = .cooldown(flushedAt: now)
            return .one(.flushNow)
        }
    }
}
