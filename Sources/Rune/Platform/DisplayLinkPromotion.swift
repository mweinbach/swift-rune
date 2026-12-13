// crates/rune/src/platform/promotion.rs and display_link/timing.rs
import Foundation

/// A vote for the display's preferred refresh rate. A zero range releases
/// the vote, leaving rate selection to Core Animation.
struct DisplayRefreshRange: Sendable, Equatable {
    let minimum: Float
    let maximum: Float
    let preferred: Float

    static let automatic = Self(minimum: 0, maximum: 0, preferred: 0)

    static func isSub60Cap(_ period: Double?) -> Bool {
        guard let period, period > 0, period.isFinite else { return false }
        return 1 / period < 59.5
    }

    /// Core Video drives itself at panel frequency. Its helper link only
    /// votes for higher refresh rates, leaving cadence to the target gate.
    var legacyHint: Self? { maximum > 60.5 ? self : nil }

    static func promotion(_ hz: Double, active: Bool, sub60Cap: Bool = false) -> Self? {
        guard active, hz.isFinite, hz >= 1 else { return nil }
        // Stay at or below fractional rates and absorb integer-nanosecond
        // roundoff around 60 Hz. Only explicit caps request lower cadence.
        let upper = min(hz, 1000)
        let maximum = Float(min(upper.rounded(), upper))
        if hz > 60.5 {
            return Self(minimum: min(80, maximum), maximum: maximum, preferred: maximum)
        }
        guard sub60Cap, hz < 59.5 else { return nil }
        return Self(minimum: max(1, (maximum * 0.5).rounded(.down)), maximum: maximum, preferred: maximum)
    }

    static func effectiveHz(hardwarePeriod: Double, capPeriod: Double?, screenMaximum: Double?) -> Double {
        let hardware: Double
        if let screenMaximum, screenMaximum.isFinite, screenMaximum > 0 {
            // The display may have temporarily clocked down on a quiet frame.
            hardware = screenMaximum
        } else {
            guard hardwarePeriod.isFinite, hardwarePeriod > 0 else { return 0 }
            hardware = 1 / hardwarePeriod
        }
        guard hardware > 0, hardware.isFinite else { return 0 }
        guard let capPeriod, capPeriod > 0 else { return hardware }
        return min(hardware, 1 / capPeriod)
    }
}

extension DisplayLinkCore {
    func promotionRange(at now: Double, screenMaximum: Double?) -> DisplayRefreshRange? {
        let cap = capPeriod(at: now)
        let hz = DisplayRefreshRange.effectiveHz(hardwarePeriod: hwPeriod, capPeriod: cap,
                                                  screenMaximum: screenMaximum)
        return DisplayRefreshRange.promotion(hz, active: isPaced, sub60Cap: DisplayRefreshRange.isSub60Cap(cap))
    }
}

/// Core Animation already speaks the same monotonic media clock as
/// AppKit. Publish the timestamp pair without rounding it through host
/// ticks, using the same wake coalescing and coast budget as Core Video.
final class DisplayLinkMediaPulses {
    private let pulses = DisplayLinkCallbackSeqlock()
    var periodNS = DisplayLinkClock.initialPeriodNS
    var expired: Bool { pulses.isCoastExpired }

    func armActive() { pulses.armActive() }
    func armCoast(_ ticks: UInt8) { pulses.armCoast(ticks) }
    func reset() { pulses.reset() }
    func pauseStopped() { pulses.pauseStopped() }
    func unconsume(_ receipt: DisplayLinkCallbackSeqlock.Consumption) { pulses.unconsume(receipt) }

    @discardableResult
    func receive(timestamp: Double, target: Double, duration: Double, firedAt: Double) -> Bool {
        guard !pulses.isStopped else { return false }
        if let ns = DisplayLinkClock.caPeriodNS(timestamp: timestamp, target: target, duration: duration) {
            periodNS = ns
        }
        let next = DisplayLinkClock.resolveCATarget(target: target, timestamp: timestamp, duration: duration,
                                                    mediaNow: firedAt, fallbackNS: periodNS)
        guard next > 0, next.isFinite, firedAt.isFinite else { return false }
        return pulses.onTick(target: next.bitPattern, firedAt: firedAt.bitPattern)
    }

    func take() -> (target: Double, firedAt: Double)? {
        guard let pulse = takeWithReceipt() else { return nil }
        return (pulse.target, pulse.firedAt)
    }

    func takeWithReceipt() -> (target: Double, firedAt: Double, consumed: DisplayLinkCallbackSeqlock.Consumption)? {
        let pair = pulses.takeTargetSeq()
        guard pair.target != 0, let consumed = pair.consumed else { return nil }
        return (Double(bitPattern: pair.target), Double(bitPattern: pair.firedAt), consumed)
    }
}

/// Independent of Objective-C so ordering, deduplication, and invalidation
/// can be exercised without a display or a run loop.
struct DisplayLinkCAState: Sendable, Equatable {
    private(set) var isPaused = true
    private(set) var isInvalidated = false
    private(set) var appliedRange = DisplayRefreshRange.automatic
    let supportsRange: Bool

    init(supportsRange: Bool) { self.supportsRange = supportsRange }

    mutating func setDesiredRange(_ desired: DisplayRefreshRange?) -> DisplayRefreshRange? {
        guard !isInvalidated, supportsRange else { return nil }
        let next = desired ?? .automatic
        guard next != appliedRange else { return nil }
        appliedRange = next
        return next
    }

    mutating func setPaused(_ paused: Bool) -> Bool {
        guard !isInvalidated, isPaused != paused else { return false }
        isPaused = paused
        return true
    }

    mutating func invalidate() -> Bool {
        guard !isInvalidated else { return false }
        isPaused = true
        isInvalidated = true
        return true
    }
}

/// On a secondary pacing source, pause an attached hint as soon as its
/// vote expires. Reapply a changed range before resuming the link.
enum DisplayPromotion: Sendable, Equatable {
    case uninitialized
    case unsupported
    case paused(last: DisplayRefreshRange?)
    case active(DisplayRefreshRange)

    enum Event {
        case sync(DisplayRefreshRange?)
        case attached(DisplayRefreshRange)
        case markUnsupported
        case invalidate
    }

    enum Effect: Equatable {
        case create(DisplayRefreshRange)
        case setRange(DisplayRefreshRange)
        case setPaused(Bool)
        case invalidate
    }

    mutating func step(_ event: Event) -> [Effect] {
        switch (self, event) {
        case (.unsupported, _): return []
        case (_, .markUnsupported):
            self = .unsupported
            return []
        case let (.uninitialized, .sync(.some(range))): return [.create(range)]
        case let (.uninitialized, .attached(range)):
            self = .active(range)
            return []
        case (.uninitialized, .sync(nil)), (.uninitialized, .invalidate),
             (.paused, .sync(nil)), (.paused, .attached), (.active, .attached):
            return []
        case let (.paused(last), .sync(.some(range))):
            self = .active(range)
            return last == range ? [.setPaused(false)] : [.setRange(range), .setPaused(false)]
        case let (.active(previous), .sync(.some(range))):
            guard previous != range else { return [] }
            self = .active(range)
            return [.setRange(range)]
        case let (.active(range), .sync(nil)):
            self = .paused(last: range)
            return [.setPaused(true)]
        case (.paused, .invalidate), (.active, .invalidate):
            self = .uninitialized
            return [.invalidate]
        }
    }
}

enum DisplayLinkClock {
    static let initialPeriodNS: UInt64 = 1_000_000_000 / 60

    private static func periodNS(_ seconds: Double) -> UInt64? {
        let count = (seconds * 1e9).rounded(.toNearestOrEven)
        guard count > 0, count < Double(UInt64.max) else { return nil }
        return UInt64(count)
    }

    static func hzPeriodNS(_ hz: Double) -> UInt64? {
        guard hz.isFinite, hz > 0 else { return nil }
        return periodNS(1 / hz)
    }

    static func millihertzPeriodNS(_ mhz: UInt32) -> UInt64? {
        guard mhz > 0 else { return nil }
        return periodNS(1000 / Double(mhz))
    }

    static func cvPeriodNS(value: Int64, scale: Int32, indefinite: Bool = false) -> UInt64? {
        guard !indefinite, value > 0, scale > 0 else { return nil }
        return periodNS(Double(value) / Double(scale))
    }

    static func caPeriodNS(timestamp: Double, target: Double, duration: Double) -> UInt64? {
        if duration > 0 && duration <= 1 { return periodNS(duration) }
        guard timestamp.isFinite, timestamp > 0, target > timestamp, target - timestamp <= 1 else { return nil }
        return periodNS(target - timestamp)
    }

    static func resolveCATarget(target: Double, timestamp: Double, duration: Double,
                                mediaNow: Double, fallbackNS: UInt64) -> Double {
        if target > 0 && target.isFinite { return target }
        if timestamp > 0, duration > 0, (timestamp + duration).isFinite { return timestamp + duration }
        if mediaNow > 0, mediaNow.isFinite {
            let fallback = mediaNow + Double(fallbackNS) * 1e-9
            if fallback.isFinite { return fallback }
        }
        return 0
    }

    private static func delta(_ seconds: Double) -> Double {
        guard seconds.isFinite, abs(seconds) < Double(UInt64.max) else { return 0 }
        return (seconds * 1e9).rounded(.toNearestOrEven) * 1e-9
    }

    static func mediaTargetTime(now: Double, mediaNow: Double, mediaTarget: Double) -> Double {
        let result = now + delta(mediaTarget - mediaNow)
        return result.isFinite ? result : now
    }

    static func mediaTickAge(mediaNow: Double, mediaFired: Double) -> Double {
        guard mediaFired > 0, mediaNow >= mediaFired else { return 0 }
        return delta(mediaNow - mediaFired)
    }

    static func targetTime(now: Double, hostNow: UInt64, hostTarget: UInt64, frequency: Double) -> Double {
        guard frequency > 0, frequency.isFinite else { return now }
        let ticks = Double(hostTarget >= hostNow ? hostTarget - hostNow : hostNow - hostTarget)
        let offset = delta(ticks / frequency)
        return hostTarget >= hostNow ? now + offset : now - offset
    }
}
