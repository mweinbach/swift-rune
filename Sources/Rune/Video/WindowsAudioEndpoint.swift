#if canImport(CRuneMedia)
import CRuneMedia
import Foundation

/// Shared with the normal audio sink so device loss during open, padding,
/// submission or Start takes the same recovery path.
internal enum WasapiErrorKind: Int32, Error, Sendable {
    case other, deviceInvalidated, serviceNotRunning, endpointCreateFailed, endpointNotFound

    init(hresult: UInt32) {
        self = Self(rawValue: rune_wasapi_classify(hresult)) ?? .other
    }

    var requiresRebind: Bool { self != .other }
}

/// Retry policy for the video renderer. All deadlines are monotonic milliseconds.
internal struct WindowsEndpointRecovery {
    enum Fault: Error, Equatable {
        case endpoint(WasapiErrorKind)
        case zeroCapacity, noSpace, stalledTimeout, rejectedWrite
    }
    enum Action: Equatable { case wait(UInt32), detach }

    static let activeWait: UInt32 = 20
    static let stoppedWait: UInt32 = 250
    private(set) var attempts = 0
    private(set) var deadline: UInt64?
    private(set) var lastFailure: WasapiErrorKind?
    private var failedAt: UInt64?
    private var immediate = true
    private var noSpace = 0
    private var stalled = 0
    private var transient = 0

    var degraded: Bool {
        attempts > 0 || noSpace > 0 || stalled > 0 || transient > 0 || lastFailure != nil
    }

    func mayFade(broken: Bool, changed: Bool) -> Bool { !broken && !changed && !degraded }

    private mutating func clearCounters() {
        noSpace = 0
        stalled = 0
        transient = 0
    }

    /// A successful open alone does not demonstrate a working audio endpoint.
    mutating func opened() {
        clearCounters()
        immediate = false
        deadline = nil
    }

    mutating func committed() {
        if degraded { self = Self(immediate: false) }
    }

    mutating func deviceSwitched(at now: UInt64) {
        clearCounters()
        immediate = true
        deadline = now
    }

    init() {}
    private init(immediate: Bool) { self.immediate = immediate }

    @discardableResult
    mutating func failed(_ kind: WasapiErrorKind, at now: UInt64) -> UInt32 {
        let delay = min(2_000, 100 << min(attempts, 5))
        if attempts < Int.max { attempts += 1 }
        lastFailure = kind
        failedAt = now
        deadline = min(UInt64.max - UInt64(delay), now) + UInt64(delay)
        immediate = false
        clearCounters()
        return UInt32(min(200, delay))
    }

    /// Zero requests one immediate attempt. A noisy notification source cannot
    /// trigger an open more than once per 50 ms after a failed attempt.
    mutating func waitBeforeOpen(at now: UInt64, notified: Bool) -> UInt32 {
        if immediate {
            immediate = false
            return 0
        }
        if notified {
            guard let failedAt else { return 0 }
            deadline = min(UInt64.max - 50, failedAt) + 50
        }
        guard let deadline, deadline > now else { return 0 }
        // Prune queued samples regularly even if the next retry is farther away.
        return UInt32(min(deadline - now, 200))
    }

    mutating func handle(_ fault: Fault, at now: UInt64) -> Action {
        switch fault {
        case .endpoint(let kind) where kind.requiresRebind:
            failed(kind, at: now)
        case .zeroCapacity:
            failed(.endpointCreateFailed, at: now)
        case .noSpace:
            noSpace += 1
            if noSpace < 4 { return .wait(10) }
            failed(.deviceInvalidated, at: now)
        case .stalledTimeout:
            stalled += 1
            // The render event has already consumed the active wait.
            if stalled < 8 { return .wait(0) }
            failed(.deviceInvalidated, at: now)
        case .rejectedWrite, .endpoint:
            transient += 1
            if transient < 3 { return .wait(Self.activeWait) }
            failed(fault == .rejectedWrite ? .deviceInvalidated : .other, at: now)
        }
        return .detach
    }
}

/// Keeps the audio clock from owning a video timeline after its endpoint
/// disappears. A seek resets the monotonic watermark even during backoff.
internal struct WindowsStreamEpoch {
    private(set) var id: UInt64 = 1
    private(set) var active = false
    private(set) var watermark: Double?

    mutating func flush() {
        id &+= 1
        watermark = nil
    }

    mutating func setAttached(_ attached: Bool, at position: Double?) {
        id &+= 1
        active = attached
        if let position, position.isFinite { watermark = max(watermark ?? position, position) }
    }

    func allowsNudge(_ expected: UInt64) -> Bool { active && id == expected }

    @discardableResult
    mutating func prune(_ feed: VideoPlayout.Feed, at position: Double, channels: Int, rate: Double) -> Int {
        guard !active, position.isFinite, channels > 0, rate.isFinite, rate > 0 else { return 0 }
        let current = max(position, watermark ?? position)
        watermark = current
        feed.cursor = nil
        let before = feed.samples
        feed.discard(before: current - VideoPlayout.retainTail, channels: channels, rate: rate)
        if feed.samples != before { id &+= 1 }
        return before - feed.samples
    }
}

/// Device notifications stay connected while the audio stream is detached.
/// The event also interrupts an active hardware wait on pause, seek or shutdown.
internal final class WindowsEndpointWake: @unchecked Sendable {
    enum Result: Int32 { case failed = -1, timedOut, control, ready }

    #if os(Windows)
    private let handle = rune_wasapi_wake_create()
    deinit { rune_wasapi_wake_destroy(handle) }
    func start() { rune_wasapi_watch(handle) }
    func finish() { rune_wasapi_unwatch(handle) }
    func takeAvailable() -> Bool { rune_wasapi_take_available(handle) != 0 }
    #else
    func start() {}
    func finish() {}
    func takeAvailable() -> Bool { false }
    #endif

    private let condition = NSCondition()
    private var pending = false

    func signal() {
        #if os(Windows)
        if let handle {
            rune_wasapi_signal(handle)
            return
        }
        #endif
        condition.lock()
        pending = true
        condition.signal()
        condition.unlock()
    }

    @discardableResult
    func wait(_ milliseconds: UInt32, output: OpaquePointer? = nil) -> Result {
        #if os(Windows)
        if let handle {
            let result = rune_wasapi_wait(handle, output, milliseconds)
            if result >= 0 || output != nil { return Result(rawValue: result) ?? .failed }
        }
        #endif
        condition.lock()
        defer { condition.unlock() }
        if !pending { _ = condition.wait(until: Date(timeIntervalSinceNow: Double(milliseconds) / 1_000)) }
        defer { pending = false }
        return pending ? .control : .timedOut
    }
}
#endif
