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
    /// Process-wide holds backed by the real `SetThreadExecutionState`.
    public static let shared = Win32ExecutionStateHolds(setState: { flags in
        UInt32(SetThreadExecutionState(EXECUTION_STATE(flags)))
    })

    public init() {}

    public func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError> {
        Self.shared.acquire()
    }
}
#endif
