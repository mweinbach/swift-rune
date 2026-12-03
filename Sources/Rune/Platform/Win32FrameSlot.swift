// Pure model of the Windows swap-chain frame slot (`window/win32/slot.rs`, upstream b2b3ced72).
//
// A window's flip-model swap chain holds at most one frame the compositor hasn't shown, and its
// frame-latency waitable object is signalled when it can take another. A surface that wants a frame
// while the swap chain is full registers a thread-pool wait instead of blocking. The wait lasts
// `waitMilliseconds` before waking the loop to re-check GPU and swap-chain liveness; a timeout alone
// never grants a draw (a saturated GPU can keep a healthy swap chain full for seconds), so the slot
// stays `owed` and only an exponentially backed-off probe draw is allowed when no signal arrives.
//
// The native implementation lives in `CRuneWin32/PresentQueue.cpp` (`RunePresentQueue::take` /
// `RunePresentQueue::awakened`); this value type keeps the same transitions testable on every OS.

/// Swap-chain slot state for one window surface (`win32::slot::Slot`, b2b3ced72).
public struct Win32FrameSlot: Sendable, Equatable {
    /// How long one registered thread-pool wait lasts before waking the loop to re-check GPU and
    /// swap-chain liveness (`slot::WAIT_MS`).
    public static let waitMilliseconds: UInt32 = 100
    /// Consecutive `waitMilliseconds` timeouts (5 s) before granting a single unconfirmed fallback
    /// probe draw (`slot::INITIAL_PROBE_TIMEOUTS`).
    public static let initialProbeTimeouts: UInt32 = 50
    /// Upper bound on extra non-blocking polls used to drain surplus semaphore counts (`slot::MAX_DRAIN`).
    public static let maxDrain = 64

    /// Consecutive timeouts required before granting the next unconfirmed fallback draw: starts at
    /// `initialProbeTimeouts` and doubles after each probe that still gets no signal, saturating at
    /// `UInt32.max` (`slot::timeout_budget`).
    public static func timeoutBudget(probes: UInt32) -> UInt32 {
        guard probes < 32 else { return .max }
        let scale = UInt32(1) << probes
        let (budget, overflow) = initialProbeTimeouts.multipliedReportingOverflow(by: scale)
        return overflow ? .max : budget
    }

    /// Where the slot stands (`slot::Slot` variants).
    public enum State: Sendable, Equatable {
        /// No frame of ours is queued.
        case free
        /// A single fallback probe draw was granted after `probes` consecutive timeout budgets
        /// expired with no semaphore signal.
        case probing(probes: UInt32)
        /// A frame was presented: the next one waits until the object says the queue has room.
        case owed(timeouts: UInt32, probes: UInt32)
        /// Owed, and the wait that asks for the next frame is registered.
        case waiting(timeouts: UInt32, probes: UInt32)
    }

    /// What the surface's next frame does (`slot::Take`).
    public enum Take: Sendable, Equatable {
        /// Draw now.
        case draw
        /// Don't: the registered wait asks for the frame.
        case later
    }

    /// Result of handling a frame-slot wake (`slot::CameBack`).
    public enum CameBack: Int32, Sendable, Equatable {
        /// Not waiting, or the current wait has not completed yet (a stale wake): leave it alone.
        case stale = 0
        /// The waitable object signalled (its count is ours now): draw now.
        case ready = 1
        /// The wait timed out without a signal: keep backpressure and re-check liveness.
        case timedOut = 2
        /// Consecutive timeouts reached `timeoutBudget(probes:)`: allow one fallback probe draw.
        case probe = 3
    }

    /// What the registered wait's callback recorded (`slot::WAIT_PENDING` / `WAIT_SIGNALLED` /
    /// `WAIT_TIMED_OUT`).
    public enum WaitOutcome: UInt8, Sendable, Equatable {
        case pending = 0
        case signalled = 1
        case timedOut = 2
    }

    /// A zero-timeout poll of the swap chain's waitable object (`WaitForSingleObject(object, 0)`).
    public enum Poll: Sendable, Equatable {
        /// `WAIT_OBJECT_0`: the queue has room (and the poll took the count).
        case signalled
        /// `WAIT_TIMEOUT`: the queue is still full.
        case timeout
        /// `WAIT_FAILED` / `WAIT_ABANDONED`: the handle is no longer valid.
        case failed
    }

    public private(set) var state: State

    public init(state: State = .free) {
        self.state = state
    }

    /// Whether a thread-pool wait is currently registered for swap-chain room (`Slot::waiting`).
    public var waiting: Bool {
        if case .waiting = state { return true }
        return false
    }

    /// The frame about to draw takes the swap chain's room, or waits for it (`Slot::take_with_timeout`).
    ///
    /// - Parameters:
    ///   - waitable: the swap chain's waitable object as polled now, or `nil` when the surface has
    ///     none (lost or replaced swap chain). Only consulted while `owed`.
    ///   - register: registers the thread-pool wait; `false` when registration failed.
    public mutating func take(waitable: Poll?, register: () -> Bool) -> Take {
        switch state {
        case .free, .probing:
            return .draw
        case .waiting:
            // An in-place `ResizeBuffers` keeps the same kernel semaphore, so a registered wait still
            // wakes; only a lost waitable starts afresh.
            guard waitable != nil else {
                state = .free
                return .draw
            }
            return .later
        case .owed(let timeouts, let probes):
            guard let poll = waitable else {
                state = .free
                return .draw
            }
            switch poll {
            case .signalled:
                // Native code drains surplus counts (bounded by `maxDrain`) before drawing.
                state = .free
                return .draw
            case .timeout:
                guard register() else {
                    // No thread-pool wait: draw, and let `acquire` find what it finds.
                    state = .free
                    return .draw
                }
                state = .waiting(timeouts: timeouts, probes: probes)
                return .later
            case .failed:
                state = .free
                return .draw
            }
        }
    }

    /// The registered wait came back with `outcome` (`Slot::came_back`). Signalled frees the slot;
    /// a timeout keeps it owed (granting at most exponentially backed-off probe draws); a wake for
    /// a wait that is still pending, or when nothing waits, is stale and changes nothing.
    public mutating func cameBack(_ outcome: WaitOutcome) -> CameBack {
        guard case .waiting(let timeouts, let probes) = state else { return .stale }
        switch outcome {
        case .pending:
            return .stale
        case .signalled:
            state = .free
            return .ready
        case .timedOut:
            let next = timeouts == .max ? timeouts : timeouts + 1
            if next >= Self.timeoutBudget(probes: probes) {
                state = .probing(probes: probes == .max ? probes : probes + 1)
                return .probe
            }
            state = .owed(timeouts: next, probes: probes)
            return .timedOut
        }
    }

    /// A frame was presented (`Slot::presented`). Preserves the consecutive probe count when the
    /// frame was a timeout probe; resets it after any confirmed draw.
    public mutating func presented() {
        let probes: UInt32
        if case .probing(let count) = state { probes = count } else { probes = 0 }
        state = .owed(timeouts: 0, probes: probes)
    }

    /// The swap chain was configured in place (`Slot::reconfigured`): success keeps any owed or
    /// waiting state; failure drops the swap chain and clears it.
    public mutating func reconfigured(ok: Bool) {
        if !ok { reset() }
    }

    /// The swap chain was replaced or dropped, or the GPU was lost (`Slot::reset`).
    public mutating func reset() {
        state = .free
    }
}
