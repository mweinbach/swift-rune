#if !os(WASI)
import Foundation

/// A Metal timestamp of zero identifies a discarded drawable. A successful
/// clockless presentation is a different result, used by other platforms.
enum MetalPresentationTime {
    typealias Clock = () -> (now: Double, mediaNow: Double)

    static func instant(now: Double, mediaNow: Double, presented: Double) -> Double? {
        guard presented.isFinite, presented > 0 else { return nil }
        if now == mediaNow { return presented }
        let value = now + (presented - mediaNow)
        return value.isFinite && value >= 0 ? value : now
    }

    static func outcome(_ instant: Double?) -> PresentedOutcome {
        if let instant { return .presented(instant) }
        return .discarded
    }

    static func hostClock() -> (now: Double, mediaNow: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        return (now, now)
    }
}

/// Thread-safe drawable completion log. A trace, one-shot callbacks and pacing
/// feedback drain independently. Metal handlers do no file I/O or app work.
final class DrawablePresentLog: TracePresentSource, @unchecked Sendable {
    typealias Completion = (seq: UInt64, at: Double?)
    typealias Entry = (seq: UInt64, at: Double)
    private let lock = NSLock()
    private let traced: Bool
    var isTraced: Bool { traced }
    private let permanent: Bool
    private var callbacks: Bool
    private var callbackWatch = false
    private var shadowWatch = false
    private var skipWatch = false
    private var next: UInt64 = 0
    private var acquiredID: UInt64?
    private var latestDisplayed: UInt64 = 0
    private var latestLanded: UInt64 = 0
    private var latestSkipped: UInt64 = 0
    private var trace: [Entry] = []
    private var completions: [Entry] = []
    private var pacing = PacingRing()
    /// AppKit may need to invalidate a transparent window's shadow once its
    /// first drawable has landed. This callback lives entirely on the UI thread.
    @MainActor var onLanding: (@MainActor () -> Void)?

    init(traced: Bool = true, callbacks: Bool = false) {
        self.traced = traced
        permanent = callbacks
        self.callbacks = callbacks
    }

    var lastAcquired: UInt64 { lock.withLock { next } }
    var onScreen: UInt64 { lock.withLock { latestDisplayed } }
    var landed: UInt64 { lock.withLock { latestLanded } }
    var skipped: UInt64 { lock.withLock { latestSkipped } }
    var callbackWatching: Bool { lock.withLock { callbackWatch } }

    func claimDrawable() -> UInt64 {
        lock.withLock {
            next = max(next &+ 1, 1)
            acquiredID = next
            return next
        }
    }

    func acquired() -> UInt64? {
        lock.withLock {
            defer { acquiredID = nil }
            return acquiredID
        }
    }

    func watch(_ enabled: Bool) { lock.withLock { shadowWatch = enabled } }
    func watchSkip(_ enabled: Bool) { lock.withLock { skipWatch = enabled } }
    func setCallbackWatch(_ enabled: Bool) { lock.withLock { callbackWatch = enabled } }

    func setAfterPresentedActive(_ active: Bool) {
        guard !permanent else { return }
        lock.withLock {
            callbacks = active
            callbackWatch = active
            if !active { completions.removeAll(keepingCapacity: true) }
        }
    }

    /// Returns whether this completion needs an owner-thread wake.
    @discardableResult
    func presented(_ sequence: UInt64, hostTime: Double,
                   clock: MetalPresentationTime.Clock = MetalPresentationTime.hostClock) -> Bool {
        let visible = hostTime.isFinite && hostTime > 0
        let wake = lock.withLock {
            let entry = (seq: sequence, at: hostTime)
            if traced { trace.append(entry) }
            pacing.push(sequence, at: hostTime)
            if callbacks {
                if completions.count >= AfterPresentedTracker.maxPending { completions.removeFirst() }
                completions.append(entry)
            }
            latestLanded = max(latestLanded, sequence)
            if visible { latestDisplayed = max(latestDisplayed, sequence) }
            else { latestSkipped = max(latestSkipped, sequence) }
            return (callbacks && callbackWatch) || shadowWatch || (!visible && skipWatch)
        }
        if visible {
            LaunchMarks.onDisplay {
                let (_, mediaNow) = clock()
                return Date(timeIntervalSinceNow: hostTime - mediaNow)
            }
        }
        return wake
    }

    private static func convert(_ entries: [Entry], using clock: MetalPresentationTime.Clock) -> [Completion] {
        guard !entries.isEmpty else { return [] }
        let (now, mediaNow) = clock()
        return entries.map { entry in
            (entry.seq, MetalPresentationTime.instant(now: now, mediaNow: mediaNow, presented: entry.at))
        }
    }

    func take() -> [(seq: UInt64, atNs: UInt64?)] {
        let entries = lock.withLock {
            defer { trace = [] }
            return trace
        }
        return entries.map { seq, at in
            (seq, at.isFinite && at > 0 ? UInt64(exactly: (at * 1e9).rounded()) : nil)
        }
    }

    func pollAndWatch(_ watch: Bool, clock: MetalPresentationTime.Clock = MetalPresentationTime.hostClock)
        -> [Completion] {
        let entries = lock.withLock {
            callbackWatch = watch
            defer { completions = [] }
            return completions
        }
        return Self.convert(entries, using: clock)
    }

    func pollPacing(clock: MetalPresentationTime.Clock = MetalPresentationTime.hostClock) -> [Completion] {
        var result: [Completion] = []
        drainPacing(clock: clock) { result.append(($0, $1)) }
        return result
    }

    func drainPacing(clock: MetalPresentationTime.Clock = MetalPresentationTime.hostClock,
                     _ consume: (UInt64, Double?) -> Void) {
        var entries = lock.withLock {
            defer { pacing.clear() }
            return pacing
        }
        guard entries.count > 0 else { return }
        let (now, mediaNow) = clock()
        while let entry = entries.pop() {
            consume(entry.seq, MetalPresentationTime.instant(now: now, mediaNow: mediaNow, presented: entry.at))
        }
    }

    func clearPacing() { lock.withLock { pacing.clear() } }
}
#endif
