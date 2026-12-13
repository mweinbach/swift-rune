import Foundation

public enum TransportState: Sendable, Equatable, CustomStringConvertible {
    case idle, connected, buffering, reconnecting(attempt: Int), offline, error(RemoteError)

    public var isConnected: Bool { self == .connected }
    public var isBuffering: Bool { self == .buffering }
    public var isReconnecting: Bool {
        if case .reconnecting = self { return true }
        return false
    }
    public var isOffline: Bool { self == .offline }
    public var isError: Bool {
        if case .error = self { return true }
        return false
    }
    public var description: String {
        switch self {
        case .idle: "idle"
        case .connected: "connected"
        case .buffering: "buffering"
        case .reconnecting(let attempt): "reconnecting (attempt \(attempt))"
        case .offline: "offline"
        case .error(let failure): failure.description
        }
    }
}

/// Timing and availability details accompany the existing Swift state cases.
public struct TransportSnapshot: Sendable, Equatable {
    public let state: TransportState
    public let attemptToken: AttemptToken
    public let consecutiveFailures: Int
    public let totalReconnects: UInt64
    public let totalBytesFetched: UInt64
    public let currentOutageMS: UInt64
    public let backoffMS: UInt64
    public let cachedReadsAvailable: Bool
    public let lastErrorMessage: String?
}

public struct ReconnectPolicy: Sendable, Equatable {
    public var initialBackoff: TimeInterval
    public var maxBackoff: TimeInterval
    public var backoffMultiplier: UInt32
    public var offlineThreshold: TimeInterval
    public var maxRetryWindow: TimeInterval
    public var maxAttemptsPerRead: Int
    public var maxRetryAfter: TimeInterval

    public init(
        initialBackoff: TimeInterval = 0.1, maxBackoff: TimeInterval = 4, backoffMultiplier: UInt32 = 2,
        offlineThreshold: TimeInterval = 3, maxRetryWindow: TimeInterval = 35,
        maxAttemptsPerRead: Int = 32, maxRetryAfter: TimeInterval = 15
    ) {
        self.initialBackoff = initialBackoff
        self.maxBackoff = maxBackoff
        self.backoffMultiplier = backoffMultiplier
        self.offlineThreshold = offlineThreshold
        self.maxRetryWindow = maxRetryWindow
        self.maxAttemptsPerRead = maxAttemptsPerRead
        self.maxRetryAfter = maxRetryAfter
    }

    public func validate() throws {
        guard [initialBackoff, maxBackoff, offlineThreshold, maxRetryWindow, maxRetryAfter].allSatisfy({
            $0.isFinite && $0 >= 0
        }), maxBackoff >= initialBackoff, backoffMultiplier > 0, maxAttemptsPerRead > 0 else {
            throw RemoteError.invalidConfig
        }
    }

    internal static func milliseconds(_ duration: TimeInterval) -> UInt64 {
        guard duration > 0 else { return 0 }
        let value = duration * 1_000
        guard value < Double(UInt64.max) else { return .max }
        // An exact millisecond expressed in seconds may multiply back to
        // a value one ulp below the integer, for example 4.095 * 1000.
        let nearest = value.rounded()
        return UInt64(nearest / 1_000 == duration ? nearest : value)
    }

    private func exponentialBackoffMS(_ attempt: Int) -> UInt64 {
        let ceiling = Self.milliseconds(maxBackoff)
        var delay = min(ceiling, Self.milliseconds(initialBackoff))
        for _ in 0..<(min(31, max(1, attempt)) - 1) {
            let (value, overflow) = delay.multipliedReportingOverflow(by: UInt64(max(1, backoffMultiplier)))
            delay = overflow ? ceiling : min(ceiling, value)
            if delay == ceiling { break }
        }
        return delay
    }

    public func backoffForAttempt(_ attempt: Int, retryAfter: TimeInterval? = nil) -> TimeInterval {
        max(Double(exponentialBackoffMS(attempt)) / 1_000, min(maxRetryAfter, retryAfter ?? 0))
    }

    /// Exponential delay with the bounded server hint applied at media-clock precision.
    public func backoffDuration(forAttempt attempt: Int, retryAfter: Duration? = nil) -> Duration {
        let base = Duration.milliseconds(exponentialBackoffMS(attempt))
        guard let retryAfter else { return base }
        let cap = MediaDuration.durationFromSeconds(maxRetryAfter)
        return max(base, min(cap, retryAfter))
    }
}

public enum ReconnectDecision: Sendable, Equatable {
    case retry(attempt: Int, backoff: TimeInterval, token: AttemptToken)
    case giveUp(offlineElapsedMS: UInt64)
}

/// Injectable monotonic time for deterministic transport and decode tests.
public protocol RemoteClock: Sendable {
    func nowMS() -> UInt64
    func sleepCancellable(_ duration: TimeInterval, cancelled: @Sendable () -> Bool) -> Bool
}

public struct SystemClock: RemoteClock {
    private let origin = ProcessInfo.processInfo.systemUptime
    public init() {}

    public func nowMS() -> UInt64 {
        ReconnectPolicy.milliseconds(ProcessInfo.processInfo.systemUptime - origin)
    }

    public func sleepCancellable(_ duration: TimeInterval, cancelled: @Sendable () -> Bool) -> Bool {
        guard !cancelled(), duration.isFinite else { return false }
        #if !os(WASI)
        let end = ProcessInfo.processInfo.systemUptime + max(0, duration)
        while true {
            if cancelled() { return false }
            let remaining = end - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { break }
            Thread.sleep(forTimeInterval: min(0.025, remaining))
        }
        #endif
        return !cancelled()
    }
}

/// Pure transport state. A sequence token fences each retry. A new read has
/// its own retry window while an outage spans all failed reads until recovery.
public struct TransportMachine: Sendable {
    public let policy: ReconnectPolicy
    public private(set) var state: TransportState = .idle
    private var sequence = Seq()
    private var outageStarted: UInt64?
    private var failures = 0
    private var reconnects: UInt64 = 0
    private var fetched: UInt64 = 0
    private var delay: UInt64 = 0
    private var cached = false
    private var message: String?

    public init(policy: ReconnectPolicy = .init()) {
        self.policy = policy
        _ = sequence.nextAttempt()
    }

    public func snapshot(nowMS: UInt64) -> TransportSnapshot {
        let start = min(outageStarted ?? nowMS, nowMS)
        return TransportSnapshot(
            state: state, attemptToken: sequence.currentAttempt, consecutiveFailures: failures,
            totalReconnects: reconnects, totalBytesFetched: fetched,
            currentOutageMS: nowMS - start, backoffMS: delay, cachedReadsAvailable: cached,
            lastErrorMessage: message
        )
    }

    @discardableResult
    public mutating func beginFetch() -> Bool {
        guard state == .idle || state == .connected else { return false }
        state = .buffering
        return true
    }

    @discardableResult
    public mutating func onSuccess(bytes: UInt64) -> Bool {
        fetched += min(UInt64.max - fetched, bytes)
        if outageStarted != nil || failures > 0, reconnects != .max { reconnects += 1 }
        let changed = state != .connected
        state = .connected
        failures = 0
        message = nil
        outageStarted = nil
        cached = false
        delay = 0
        return changed
    }

    public mutating func onTransientFailure(
        nowMS: UInt64, readStartedMS: UInt64, readAttempt: Int, retryAfter: TimeInterval? = nil,
        cachedReadsAvailable: Bool
    ) -> ReconnectDecision {
        let start = outageStarted ?? nowMS
        outageStarted = start
        let elapsed = nowMS - min(nowMS, start)
        let readElapsed = nowMS - min(nowMS, readStartedMS)
        let window = ReconnectPolicy.milliseconds(policy.maxRetryWindow)
        if failures != .max { failures += 1 }
        cached = cachedReadsAvailable
        message = nil
        let token = sequence.nextAttempt()
        if readAttempt >= policy.maxAttemptsPerRead || readElapsed >= window {
            state = .offline
            delay = 0
            return .giveUp(offlineElapsedMS: elapsed)
        }
        let raw = policy.backoffForAttempt(readAttempt, retryAfter: retryAfter)
        delay = min(window - readElapsed, ReconnectPolicy.milliseconds(raw))
        state = elapsed >= ReconnectPolicy.milliseconds(policy.offlineThreshold)
            ? .offline : .reconnecting(attempt: failures)
        return .retry(attempt: readAttempt, backoff: Double(delay) / 1_000, token: token)
    }

    @discardableResult
    public mutating func onFatalError(_ error: RemoteError, message: String? = nil) -> Bool {
        let changed = state != .error(error) || self.message != (message ?? error.description)
        self.message = message ?? error.description
        state = .error(error)
        delay = 0
        return changed
    }

    @discardableResult
    public mutating func onFatalError(_ message: String) -> Bool {
        onFatalError(.transport, message: message)
    }

    @discardableResult
    public mutating func beginReconnectProbe(nowMS: UInt64) -> Bool {
        guard state == .offline else { return beginFetch() }
        state = .reconnecting(attempt: failures == .max ? .max : failures + 1)
        delay = 0
        return true
    }
}
