// Rune window/surface/redraw. Repeat requests can prod the native pump
// without losing the timestamp used to rescue a starved paint.
internal enum WindowRedraw: Equatable, Sendable {
    case idle
    case asked(at: Double)
    case satisfied
    case painting
    case paintingAgain
    case wants

    static let starve: Double = 0.016

    enum Event: Equatable, Sendable {
        case ask(Double)
        case drewOutsidePaint
        case paint
        case painted
        case turnEnds(now: Double, paints: Bool)
    }

    enum Effect: Equatable, Sendable {
        case none
        case request
        case paintNow
    }

    mutating func step(_ event: Event, file: StaticString = #fileID, line: UInt = #line) -> Effect {
        let effect = advance(event)
        if case .ask = event { LiveFrameLog.current?.asked(file: file, line: line) }
        else if effect != .none { LiveFrameLog.current?.asked(file: file, line: line) }
        return effect
    }

    private mutating func advance(_ event: Event) -> Effect {
        switch (self, event) {
        case (.painting, .ask), (.paintingAgain, .ask):
            self = .paintingAgain
        case (.asked, .ask):
            return .request
        case (_, .ask(let now)), (.wants, .turnEnds(let now, _)):
            self = .asked(at: now)
            return .request
        case (.asked, .drewOutsidePaint):
            self = .satisfied
        case (_, .paint):
            self = .painting
        case (.painting, .painted):
            self = .idle
        case (.paintingAgain, .painted):
            self = .wants
        case (.asked(let at), .turnEnds(let now, true)) where now >= at + Self.starve:
            self = .painting
            return .paintNow
        default:
            break
        }
        return .none
    }

    mutating func step(_ event: Event, cap: inout FrameCap, file: StaticString = #fileID, line: UInt = #line) -> Effect {
        let previous = self
        let effect = step(event, file: file, line: line)
        guard effect == .request else { return effect }
        if case .asked = previous { return effect }
        guard case .asked(let at) = self else { return effect }
        if case .defer = cap.request(at: at) {
            self = .idle
            return .none
        }
        return effect
    }

    mutating func takeOnPaint() -> Bool {
        switch self {
        case .satisfied:
            self = .idle
            return true
        case .asked, .idle:
            self = .idle
        default:
            break
        }
        return false
    }
}

extension FrameCap {
    /// Project the runtime clock to host uptime only at the timer boundary.
    /// Developer time scaling affects app motion, never a display's Hz limit.
    func pacedDeadline<State>(
        runtime: Runtime<State>, proposed: Double?, wall: Double, started: Double, scale: Double
    ) -> Double? {
        guard enabled, let proposed else { return proposed }
        func host(_ time: Double) -> Double { started + time / scale }
        let due = runtime.pollWakeDeadline()
        let isPoll = due.map { $0 <= proposed } ?? false
        let poll = due.map { (polled: Optional(host(runtime.polledAt())), due: host($0)) }
        let deadline = clampRuntimeDeadline(
            now: wall, poll: poll, pollDeadline: isPoll ? host(proposed) : nil,
            motionDeadline: isPoll ? nil : host(proposed), subFrameThreshold: Runtime<State>.timerFrameInterval
        )
        return deadline.map { ($0 - started) * scale }
    }
}
