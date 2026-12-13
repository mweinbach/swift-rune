// crates/rune/src/window/win32/slot.rs and slot/tp_wait.rs
// Keep the permit accounting of CRuneWin32/FrameSlot.hpp testable on every host.
// Multiple frames may be in flight. A quiet draw skip retains its existing claim,
// and a direct presentation repays only the release it consumed.

public struct Win32FrameSlot: Sendable, Equatable {
    /// How long one registered thread-pool wait lasts before waking the loop to re-check GPU and
    /// swap-chain liveness (`slot::WAIT_MS`).
    public static let waitMilliseconds: UInt32 = 100
    /// Consecutive `waitMilliseconds` timeouts (5 s) before granting a single unconfirmed fallback
    /// probe draw (`slot::INITIAL_PROBE_TIMEOUTS`).
    public static let initialProbeTimeouts: UInt32 = 50
    /// Upper bound on extra non-blocking polls used to drain surplus semaphore counts (`slot::MAX_DRAIN`).
    public static let maxDrain = 64

    /// A nil deadline is INFINITE. Relative FILETIME units count backwards
    /// in 100 ns intervals, and zero requests an immediate timeout.
    public static func relativeFiletime(_ ms: UInt32) -> Int64? {
        ms == .max ? nil : -Int64(ms) * 10_000
    }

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
        /// A signalled semaphore count has already been consumed. The next
        /// draw takes the reservation without polling the object again.
        case ready
        /// The current draw owns a permit until presentation or surface replacement.
        case claimed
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
        case failed = 4
        case debtPaid = 5
        case recreateSurface = 6

        public var shouldRedraw: Bool { self != .stale }
        public var shouldDrainInput: Bool { self == .timedOut }
        public var isCompositorSignal: Bool { self == .ready || self == .debtPaid }
        public var preservesQuietTimer: Bool { isCompositorSignal || self == .stale }

        public func applyQuietTimer(_ frame: inout WindowTimerFrame) {
            if !preservesQuietTimer { frame.noLongerQuiet() }
        }
    }

    /// What the registered wait's callback recorded (`slot::WAIT_PENDING` / `WAIT_SIGNALLED` /
    /// `WAIT_TIMED_OUT`).
    public enum WaitOutcome: UInt8, Sendable, Equatable {
        case pending = 0
        case signalled = 1
        case timedOut = 2
        case failed = 3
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
    public private(set) var activeTicket: UInt64?
    private var nextTicket: UInt64 = 1
    static let maxTicket: UInt64 = (1 << 62) - 1

    public init(state: State = .free) {
        self.state = state
        if case .waiting = state { activeTicket = allocateTicket() }
    }

    private mutating func allocateTicket() -> UInt64 {
        let ticket = nextTicket
        nextTicket = ticket == Self.maxTicket ? 1 : ticket + 1
        return ticket
    }

    /// Whether a thread-pool wait is currently registered for swap-chain room (`Slot::waiting`).
    public var waiting: Bool {
        if case .waiting = state { return true }
        return false
    }

    /// Number of completed releases still owed for direct or timeout-probe presents.
    public private(set) var surplus: UInt32 = 0
    public private(set) var afterDebtPaid = false
    public private(set) var boundObject: UInt64?
    public private(set) var lastWaitUs: UInt64?
    private var started: Double?

    public mutating func takeLastWaitUs() -> UInt64? {
        defer { lastWaitUs = nil }
        return lastWaitUs
    }

    /// A simple poll represents a single release. The object overload also
    /// models multiple immediately available releases and handle replacement.
    public mutating func take(waitable: Poll?, register: () -> Bool) -> Take {
        takePersistent(waitable: waitable) { _ in register() }
    }

    public mutating func takePersistent(waitable: Poll?, register: (UInt64) -> Bool) -> Take {
        onePoll(waitable, preserveReady: false, register: register)
    }

    public mutating func armAfterPresent(waitable: Poll?, register: (UInt64) -> Bool) -> Take {
        onePoll(waitable, preserveReady: true, register: register)
    }

    private mutating func onePoll(_ waitable: Poll?, preserveReady: Bool, register: (UInt64) -> Bool) -> Take {
        var next = waitable
        return take(object: waitable == nil ? nil : 1, preserveReady: preserveReady, at: 0,
                    poll: { defer { next = nil }; return next ?? .timeout }, register: register)
    }

    private static func increment(_ value: UInt32) -> UInt32 { value == .max ? value : value + 1 }

    /// Identity refers to the kernel object, independent of the process handle value.
    public mutating func take(object: UInt64?, preserveReady: Bool = false, at now: Double,
                              poll: () -> Poll, register: (UInt64) -> Bool) -> Take {
        guard let object else { reset(); return .draw }
        if let boundObject, boundObject != object {
            let previous = state
            reset()
            if case .owed = previous, !preserveReady { state = .owed(timeouts: 0, probes: 0) }
        }
        switch state {
        case .free:
            guard !preserveReady else { return .draw }
            lastWaitUs = nil
            if poll() == .signalled {
                boundObject = object
                state = .claimed
            } else {
                boundObject = nil
            }
            return .draw
        case .claimed, .probing:
            return .draw
        case .ready:
            if !preserveReady { state = .claimed }
            return .draw
        case .waiting:
            return .later
        case let .owed(timeouts, probes):
            boundObject = object
            let before = surplus
            guard repay(poll) else { return .draw }
            if surplus == 0 {
                switch poll() {
                case .signalled:
                    grant(at: now, preserveReady: preserveReady)
                    return .draw
                case .timeout:
                    if before > 0 { afterDebtPaid = true }
                case .failed:
                    reset()
                    return .draw
                }
            }
            if started == nil { started = now }
            let ticket = allocateTicket()
            guard register(ticket) else { reset(); return .draw }
            activeTicket = ticket
            state = before == surplus ? .waiting(timeouts: timeouts, probes: probes)
                                      : .waiting(timeouts: 0, probes: 0)
            return .later
        }
    }

    /// Never drain more releases than the number of unpaid presents.
    private mutating func repay(_ poll: () -> Poll) -> Bool {
        for _ in 0..<min(Self.maxDrain, Int(clamping: surplus)) {
            switch poll() {
            case .signalled: surplus -= 1
            case .timeout: return true
            case .failed: reset(); return false
            }
        }
        return true
    }

    private mutating func recordWait(at now: Double) {
        guard let started else { lastWaitUs = nil; return }
        let us = max(0, (now - started) * 1_000_000)
        lastWaitUs = us >= Double(UInt64.max) ? .max : UInt64(us)
    }

    private mutating func grant(at now: Double, preserveReady: Bool) {
        recordWait(at: now)
        started = nil
        state = preserveReady ? .ready : .claimed
        afterDebtPaid = false
    }

    public mutating func cameBack(_ outcome: WaitOutcome) -> CameBack {
        guard let ticket = activeTicket else { return .stale }
        return cameBack(ticket: ticket, outcome: outcome)
    }

    public mutating func cameBack(ticket: UInt64, outcome: WaitOutcome,
                                  at now: Double = 0, poll: () -> Poll = { .timeout }) -> CameBack {
        guard ticket != 0, ticket == activeTicket, outcome != .pending,
              case .waiting(let timeouts, let probes) = state else { return .stale }
        activeTicket = nil
        switch outcome {
        case .pending: return .stale
        case .signalled:
            if surplus > 0 {
                surplus -= 1
                guard repay(poll) else { return .failed }
                if surplus == 0 {
                    switch poll() {
                    case .failed: reset(); return .failed
                    case .signalled: grant(at: now, preserveReady: true); return .ready
                    case .timeout: afterDebtPaid = true
                    }
                }
                state = .owed(timeouts: 0, probes: 0)
                return .debtPaid
            }
            grant(at: now, preserveReady: true)
            return .ready
        case .timedOut:
            let next = Self.increment(timeouts)
            if afterDebtPaid && next >= 5 {
                recordWait(at: now)
                afterDebtPaid = false
                state = .owed(timeouts: 0, probes: 0)
                return .recreateSurface
            }
            if !afterDebtPaid && next >= Self.timeoutBudget(probes: probes) {
                state = .probing(probes: Self.increment(probes))
                started = nil
                return .probe
            }
            state = .owed(timeouts: next, probes: probes)
            return .timedOut
        case .failed:
            reset()
            return .failed
        }
    }

    /// A presentation without a handle reserves the next wait for a subsequent take.
    public mutating func presented() {
        if state == .free { state = .owed(timeouts: 0, probes: 0); return }
        presented(object: nil)
    }

    /// Reconcile a direct present with a release already consumed by an outstanding
    /// callback. A later notification carrying its old ticket has no effect.
    public mutating func presented(object: UInt64?, alreadySignalled: Bool = false,
                                   poll: () -> Poll = { .timeout }) {
        if let object {
            if let boundObject, object != boundObject { reset() }
            boundObject = object
        }
        var probes: UInt32 = 0
        switch state {
        case .ready, .claimed:
            surplus = 0
        case .probing(let previous):
            probes = previous
            surplus = Self.increment(surplus)
        case .free where object == nil:
            return
        case .waiting where alreadySignalled:
            break
        case .owed, .free, .waiting:
            if object != nil {
                switch poll() {
                case .signalled: break
                case .timeout: surplus = Self.increment(surplus)
                case .failed: reset(); return
                }
            }
        }
        activeTicket = nil
        started = nil
        afterDebtPaid = false
        state = .owed(timeouts: 0, probes: probes)
    }

    public mutating func reconfigured(ok: Bool) {
        if !ok { reset() }
    }

    public mutating func reset() {
        activeTicket = nil
        _ = allocateTicket()
        state = .free
        afterDebtPaid = false
        surplus = 0
        boundObject = nil
        started = nil
        lastWaitUs = nil
    }
}

extension Runtime {
    /// A saturated swap chain can stall for seconds. Handle pending input
    /// (including a key that closes a modal) with no new GPU submission.
    /// Swift dispatches some host keys synchronously, so also commit their
    /// pending model changes before publishing the accessibility tree.
    @discardableResult
    func drainWin32SlotInput(_ outcome: Win32FrameSlot.CameBack, at now: Double) -> Bool {
        guard outcome.shouldDrainInput, hasPendingInput || frameInputCauseSinceLastFrame else { return false }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        _ = takeHoldFrame()
        hiddenTimerFrame(at: now)
        drainHiddenInput(at: timerWake.takenPolledAt ?? currentTime)
        // A requested hold must never park the slot's liveness retry.
        _ = takeHoldFrame()
        return true
    }
}
