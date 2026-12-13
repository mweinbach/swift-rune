import Foundation
#if os(Windows)
import WinSDK
#endif

// =============================================================================
// Windows keep-awake backend (`platform/idle_inhibit/win32.rs`, commit `38695c064`)
// =============================================================================

/// Per-thread `SetThreadExecutionState` refcounts (`win32::THREAD_STATE`).
///
/// `SetThreadExecutionState` is per-thread rather than per-window, so windows on one UI thread
/// share one ``KeepAwakeRefCount``: `0 -> 1` engages
/// `ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED`, `1 -> 0` restores `ES_CONTINUOUS`.
/// The OS call is injectable so the refcount logic is testable off Windows.
public final class Win32ExecutionStateHolds: @unchecked Sendable {
    public typealias SetState = @Sendable (UInt32) -> UInt32

    private let lock = NSLock()
    private var perThread: [UInt64: KeepAwakeRefCount] = [:]
    private let setState: SetState
    private let threadID: @Sendable () -> UInt64

    /// `setState` mirrors `SetThreadExecutionState`: returns the previous state, `0` on failure.
    public init(setState: @escaping SetState, threadID: @escaping @Sendable () -> UInt64 = Win32ExecutionStateHolds.currentThreadID) {
        self.setState = setState
        self.threadID = threadID
    }

    /// Stable id of the calling thread.
    public static let currentThreadID: @Sendable () -> UInt64 = {
        #if os(Windows)
        return UInt64(GetCurrentThreadId())
        #else
        return UInt64(UInt(bitPattern: ObjectIdentifier(Thread.current).hashValue))
        #endif
    }

    private func refCount(for thread: UInt64) -> KeepAwakeRefCount {
        lock.withLock {
            if let existing = perThread[thread] { return existing }
            let setState = self.setState
            let created = KeepAwakeRefCount(
                engageResult: {
                    setState(KeepAwake.executionStateFlags(true)) == 0
                        ? .failure(KeepAwakeError("SetThreadExecutionState failed"))
                        : .success(())
                },
                disengage: { _ = setState(KeepAwake.executionStateFlags(false)) }
            )
            perThread[thread] = created
            return created
        }
    }

    /// Takes one reference on the calling thread's execution state (`Win32Guard::acquire`).
    public func acquire() -> Result<any KeepAwakeHold, KeepAwakeError> {
        refCount(for: threadID()).acquire()
    }

    /// Live holds on the calling thread (`win32::thread_refcount`).
    public func threadRefCount() -> Int {
        let thread = threadID()
        return lock.withLock { perThread[thread]?.count ?? 0 }
    }
}

#if os(Windows)
/// Windows idle-inhibit backend using refcounted `SetThreadExecutionState` (`Win32Guard`).
public struct Win32KeepAwakeBackend: KeepAwakeBackend {
    /// Legacy per-caller holds for embedders that manage their own OS thread.
    public static let shared = Win32ExecutionStateHolds(setState: { flags in
        UInt32(SetThreadExecutionState(EXECUTION_STATE(flags)))
    })

    public init() {}

    public func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError> {
        do {
            return .success(try Win32KeepAwakeWorker.shared.acquire(.display))
        } catch {
            return .failure(error)
        }
    }
}
#endif

extension KeepAwake {
    public enum EffectiveLevel: Sendable, Hashable {
        case none, system, display

        public var executionState: UInt32 {
            switch self {
            case .none: KeepAwake.esContinuous
            case .system: KeepAwake.esContinuous | KeepAwake.esSystemRequired
            case .display: KeepAwake.executionStateFlags(true)
            }
        }
    }

    public struct DualRefCountState: Sendable, Equatable {
        public private(set) var systemCount = 0
        public private(set) var displayCount = 0
        public var isIdle: Bool { systemCount == 0 && displayCount == 0 }
        public var level: EffectiveLevel { displayCount > 0 ? .display : (systemCount > 0 ? .system : .none) }

        public init() {}

        fileprivate mutating func change(_ scope: KeepAwakeScope, acquire: Bool) {
            func next(_ count: Int) -> Int {
                if acquire { return count == Int.max ? count : count + 1 }
                return max(0, count - 1)
            }
            switch scope {
            case .system: systemCount = next(systemCount)
            case .display: displayCount = next(displayCount)
            }
        }
    }

    public enum DualRefCountEvent: Sendable, Equatable {
        case acquire(KeepAwakeScope), release(KeepAwakeScope), acquireFailed(KeepAwakeScope)
    }

    /// Emit a single OS transition when the strongest request changes. A failed
    /// acquire rolls back only its own count and leaves the previous OS level.
    public static func stepDualRefCount(state: inout DualRefCountState, event: DualRefCountEvent) -> EffectiveLevel? {
        let before = state.level
        switch event {
        case .acquire(let scope): state.change(scope, acquire: true)
        case .release(let scope): state.change(scope, acquire: false)
        case .acquireFailed(let scope):
            state.change(scope, acquire: false)
            return nil
        }
        return state.level == before ? nil : state.level
    }
}

#if os(Windows) || (os(Linux) && DEBUG) || (os(macOS) && DEBUG)
/// SetThreadExecutionState belongs to one native thread. Serial dispatch queues
/// may switch threads, so use a dedicated worker for both windows and guards.
final class Win32KeepAwakeWorker: @unchecked Sendable {
    typealias SetState = Win32ExecutionStateHolds.SetState

    private final class Channel: @unchecked Sendable {
        private let condition = NSCondition()
        private var request: (flags: UInt32, retries: Int)?
        private var result: Bool?
        private var stopped = false

        init(setState: @escaping SetState) {
            Thread.detachNewThread { [self] in
                Thread.current.name = "rune-keep-awake"
                defer { _ = setState(KeepAwake.esContinuous) }
                while let request = receive() {
                    var success = false
                    for attempt in 0...request.retries {
                        #if os(Windows)
                        if attempt != 0 { _ = SwitchToThread() }
                        #endif
                        if setState(request.flags) != 0 { success = true; break }
                    }
                    condition.lock()
                    result = success
                    condition.signal()
                    condition.unlock()
                }
            }
        }

        private func receive() -> (flags: UInt32, retries: Int)? {
            condition.lock()
            defer { condition.unlock() }
            while request == nil && !stopped { condition.wait() }
            defer { request = nil }
            return request
        }

        // The outer state lock serializes callers, including the round trip.
        func apply(_ level: KeepAwake.EffectiveLevel, retries: Int) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            request = (level.executionState, retries)
            result = nil
            condition.signal()
            while result == nil && !stopped { condition.wait() }
            return result == true
        }

        func stop() {
            condition.lock()
            stopped = true
            condition.broadcast()
            condition.unlock()
        }
    }

    #if os(Windows)
    static let shared = Win32KeepAwakeWorker { UInt32(SetThreadExecutionState(EXECUTION_STATE($0))) }
    #endif

    private let lock = NSLock()
    private var state = KeepAwake.DualRefCountState()
    private let channel: Channel

    init(setState: @escaping SetState) {
        channel = Channel(setState: setState)
    }

    deinit { channel.stop() }

    var counts: KeepAwake.DualRefCountState { lock.withLock { state } }

    func acquire(_ scope: KeepAwakeScope) throws(KeepAwakeError) -> KeepAwakeGuard {
        lock.lock()
        defer { lock.unlock() }
        if let level = KeepAwake.stepDualRefCount(state: &state, event: .acquire(scope)),
           !channel.apply(level, retries: 0) {
            _ = KeepAwake.stepDualRefCount(state: &state, event: .acquireFailed(scope))
            throw .failed("SetThreadExecutionState failed")
        }
        return KeepAwakeGuard(scope) { [self] in
            lock.withLock {
                if let level = KeepAwake.stepDualRefCount(state: &state, event: .release(scope)) {
                    _ = channel.apply(level, retries: 2)
                }
            }
        }
    }
}
#endif
