import Foundation
import Rune

public struct CodecScrubContext {
    public let codec: any NumberFieldCodec
    public let rate: Float
    public let committedText: String?
    public let currentValue: Double?
    public let currentText: String

    public init(codec: any NumberFieldCodec, rate: Float, committedText: String?, currentValue: Double?, currentText: String) {
        self.codec = codec
        self.rate = rate
        self.committedText = committedText
        self.currentValue = currentValue
        self.currentText = currentText
    }
}

public enum CodecScrubEffect: Equatable, Sendable {
    case began(String?)
    case changed(String?)
    case ended(String?)
    case cancelled(restoreCommitted: String?, restoreValue: Double?, changed: Bool)
    case focusInput
}

/// A discrete scrub accumulates fractional travel between moves. Shift changes
/// the number of steps per tick. Alt changes the distance needed for each tick.
public enum CodecScrubState: Equatable, Sendable {
    case idle
    case pending(press: Vec2, grip: Grip<NumberScrubToken>)
    case active(Active)

    public struct Active: Equatable, Sendable {
        public var lastX: Float
        public var restoreCommitted: String?
        public var restoreValue: Double?
        public var remainderTenths: Double
        public var current: String?
        public var grip: Grip<NumberScrubToken>

        mutating func advance(
            _ dx: Float, shift: Bool, alt: Bool, context: CodecScrubContext
        ) -> Bool {
            guard dx.isFinite && dx != 0 else { return false }
            let codec = context.codec
            if dx > 0 ? codec.atMax(current) : codec.atMin(current) {
                remainderTenths = 0
                return false
            }
            let threshold = Double(normalizeNumberScrubRate(context.rate)) * 10
            let distance = Double(dx) * (alt && !shift ? 1 : 10)
            let total = remainderTenths + distance
            let count = (total / threshold).rounded(.towardZero)
            guard count != 0 else {
                remainderTenths = total
                return false
            }
            let ticks = Int64(exactly: count) ?? (count < 0 ? .min : .max)
            let (scaled, overflow) = ticks.multipliedReportingOverflow(by: shift && !alt ? 10 : 1)
            let steps = overflow ? (ticks < 0 ? Int64.min : Int64.max) : scaled
            guard let next = codec.step(current, steps: steps), current != next else {
                remainderTenths = 0
                return false
            }
            let clamped = steps > 0 ? codec.atMax(next) : codec.atMin(next)
            remainderTenths = clamped ? 0 : total - count * threshold
            current = next
            return true
        }
    }

    public var isIdle: Bool { if case .idle = self { return true }; return false }

    public mutating func step(_ event: NumberScrubEvent, _ context: CodecScrubContext) -> Effects<CodecScrubEffect> {
        switch event {
        case let .down(point):
            var effects = Effects<CodecScrubEffect>.none
            if case let .active(a) = self { effects.push(.ended(a.current)) }
            var grip = Grip<NumberScrubToken>.idle
            grip.press(NumberScrubToken(), at: point)
            self = .pending(press: point, grip: grip)
            return effects
        case let .move(point, shift, alt):
            switch self {
            case .idle: return .none
            case .pending(let press, var grip):
                _ = grip.moved(to: point)
                let dx = point.x - press.x
                guard dx.isFinite && abs(dx) > numberScrubDeadZone else {
                    self = .pending(press: press, grip: grip)
                    return .none
                }
                let start = context.currentText == (context.committedText ?? "")
                    ? context.committedText
                    : context.codec.commit(context.currentText, previous: context.committedText)
                var active = Active(lastX: point.x, restoreCommitted: context.committedText,
                                    restoreValue: context.currentValue, remainderTenths: 0, current: start, grip: grip)
                let changed = active.advance(dx, shift: shift, alt: alt, context: context)
                self = .active(active)
                return changed ? .two(.began(start), .changed(active.current)) : .one(.began(start))
            case .active(var active):
                _ = active.grip.moved(to: point)
                let dx = point.x - active.lastX
                active.lastX = point.x
                let changed = active.advance(dx, shift: shift, alt: alt, context: context)
                self = .active(active)
                return changed ? .one(.changed(active.current)) : .none
            }
        case let .up(point, cancelled, escaped):
            defer { self = .idle }
            switch self {
            case .idle: return .none
            case let .pending(press, _):
                let distance = hypot(point.x - press.x, point.y - press.y)
                return !cancelled && distance <= numberScrubDeadZone ? .one(.focusInput) : .none
            case let .active(active):
                if escaped {
                    return .one(.cancelled(restoreCommitted: active.restoreCommitted, restoreValue: active.restoreValue,
                                           changed: active.current != active.restoreCommitted))
                }
                return .one(.ended(active.current))
            }
        case let .pointerMoved(point):
            switch self {
            case .idle: break
            case .pending(let press, var grip):
                self = grip.pointerMoved(to: point) == nil ? .pending(press: press, grip: grip) : .idle
            case .active(var active):
                if active.grip.pointerMoved(to: point) != nil {
                    self = .idle
                    return .one(.ended(active.current))
                }
                self = .active(active)
            }
            return .none
        }
    }
}

/// Standalone reducer for clients that keep their own scrub state.
public func stepCodecScrub(
    _ state: inout CodecScrubState, _ event: NumberScrubEvent, _ context: CodecScrubContext
) -> Effects<CodecScrubEffect> {
    state.step(event, context)
}
