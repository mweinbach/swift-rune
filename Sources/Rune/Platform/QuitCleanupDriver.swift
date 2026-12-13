// Desktop cleanup phase, crates/rune/src/quit/cleanup.rs and window/app_events.rs.
import Foundation

internal struct PendingQuit: Equatable, Sendable {
    var after: QuitAfter = .exit
    var reason: QuitReason = .user
    var terminateOpen = false

    mutating func merge(_ next: PendingQuit) {
        if next.after == .relaunch { after = .relaunch }
        reason = reason.merged(with: next.reason)
        terminateOpen = terminateOpen || next.terminateOpen
    }
}

/// Shared with callbacks invoked by native menus and by nested OS event loops.
/// Never call a user hook, wake function or application delegate under this lock.
internal final class QuitCleanupRegistry: @unchecked Sendable {
    static let shared = QuitCleanupRegistry()

    private let lock = NSLock()
    private var registered = false
    private var liveMainHosts = 0
    private var active = false
    private var pending: PendingQuit?

    var hasHooks: Bool { lock.withLock { registered } }
    var isActive: Bool { lock.withLock { active } }
    var shouldHoldLastWindowVisible: Bool { lock.withLock { registered && liveMainHosts == 1 } }
    var hasPendingQuit: Bool { lock.withLock { pending != nil } }

    func setHooks(_ registered: Bool, liveMainHosts: Int) {
        lock.withLock {
            self.registered = registered
            self.liveMainHosts = max(0, liveMainHosts)
        }
    }

    func mainHostFinished() {
        lock.withLock { liveMainHosts = max(0, liveMainHosts - 1) }
    }

    func setActive(_ value: Bool) { lock.withLock { active = value } }

    func queue(_ request: PendingQuit) {
        lock.withLock {
            if pending == nil { pending = request } else { pending?.merge(request) }
        }
    }

    func takePendingQuit() -> PendingQuit? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }

    func reset() {
        lock.withLock {
            registered = false
            liveMainHosts = 0
            active = false
            pending = nil
        }
    }
}

internal struct CleanupAttempt: Equatable, Sendable {
    let id: AttemptToken
    let deadline: Double
    var request: PendingQuit
}

internal enum CleanupEvent: Equatable, Sendable {
    case start(count: Int, timeout: Duration, request: PendingQuit, now: Double)
    case dispatched(AttemptToken, remaining: Int, now: Double)
    case checkTokens(remaining: Int)
    case tick(now: Double)
    case sessionEnd
    case exiting
}

internal enum CleanupEffect: Equatable, Sendable {
    case dispatchHooks(AttemptToken)
    case armDeadline(Double)
    case closeBarrier
    case exitNow(after: QuitAfter, terminateOpen: Bool)
}

internal enum CleanupState: Equatable, Sendable {
    case idle
    case starting(CleanupAttempt)
    case waiting(CleanupAttempt)
    case done(QuitCleanupStatus, after: QuitAfter)

    var isActive: Bool {
        switch self {
        case .starting, .waiting: true
        case .idle, .done: false
        }
    }

    var deadline: Double? {
        if case .waiting(let attempt) = self { return attempt.deadline }
        return nil
    }

    var status: QuitCleanupStatus {
        switch self {
        case .idle: .idle
        case .starting, .waiting: .waiting
        case .done(let status, _): status
        }
    }

    static func computeDeadline(now: Double, timeout: Duration) -> Double {
        let parts = max(.zero, timeout).components
        let deadline = now + Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
        // Some host time representations cannot add Duration.seconds(Int64.max).
        // Use the upstream one-year fallback rather than expiring on overflow.
        return deadline < Double(Int64.max) ? deadline : now + 365 * 86_400
    }

    private mutating func finish(
        _ status: QuitCleanupStatus, request: PendingQuit
    ) -> Effects<CleanupEffect> {
        self = .done(status, after: request.after)
        return .two(.closeBarrier, .exitNow(after: request.after,
                                           terminateOpen: status == .sessionEnd || request.terminateOpen))
    }

    mutating func step(_ event: CleanupEvent, attempts: inout Seq) -> Effects<CleanupEffect> {
        switch (self, event) {
        case (.idle, .start(let count, let timeout, let request, let now)):
            guard count > 0, !request.reason.isSessionEnd else {
                return .one(.exitNow(after: request.after, terminateOpen: request.terminateOpen))
            }
            let attempt = CleanupAttempt(id: attempts.nextAttempt(),
                                         deadline: Self.computeDeadline(now: now, timeout: timeout),
                                         request: request)
            self = .starting(attempt)
            return .one(.dispatchHooks(attempt.id))

        case (.starting(var attempt), .start(_, _, let request, _)),
             (.waiting(var attempt), .start(_, _, let request, _)):
            attempt.request.merge(request)
            if request.reason.isSessionEnd { return finish(.sessionEnd, request: attempt.request) }
            if case .starting = self { self = .starting(attempt) } else { self = .waiting(attempt) }
            return .none

        case (.done(let status, _), .start(_, _, let request, _)):
            if request.after == .relaunch { self = .done(status, after: .relaunch) }
            return .none

        case (.starting(let attempt), .dispatched(let id, let remaining, let now)) where id == attempt.id:
            if remaining == 0 { return finish(.completed, request: attempt.request) }
            if now >= attempt.deadline { return finish(.timedOut, request: attempt.request) }
            self = .waiting(attempt)
            return .one(.armDeadline(attempt.deadline))

        case (.waiting(let attempt), .checkTokens(remaining: 0)):
            return finish(.completed, request: attempt.request)
        case (.waiting(let attempt), .tick(let now)) where now >= attempt.deadline:
            return finish(.timedOut, request: attempt.request)

        case (.starting(let attempt), .sessionEnd), (.waiting(let attempt), .sessionEnd):
            return finish(.sessionEnd, request: attempt.request)
        case (.starting(let attempt), .exiting), (.waiting(let attempt), .exiting):
            self = .done(.sessionEnd, after: attempt.request.after)
            return .one(.closeBarrier)
        default:
            return .none
        }
    }
}

/// A type-erased participant is valid only for the current dispatch. The
/// barrier retains the wake function and no window, renderer or user state.
@MainActor
internal struct NativeCleanupHost {
    let timeout: Duration?
    let keepVisible: Bool
    let hide: () -> Void
    let quit: () -> Void
    let cleanup: (QuitCleanup) -> Void
    var cancel: (() -> Void)?
}

internal final class CleanupDriver {
    private(set) var state: CleanupState = .idle
    private var attempts = Seq()
    private var barrier: CleanupBarrier?
    private let registry: QuitCleanupRegistry?

    init(registry: QuitCleanupRegistry? = nil) { self.registry = registry }

    static func forProcess() -> CleanupDriver { CleanupDriver(registry: .shared) }

    var isActive: Bool { state.isActive }
    var deadline: Double? { state.deadline }
    var remaining: Int { barrier?.remaining ?? 0 }

    func send(_ event: CleanupEvent) -> Effects<CleanupEffect> {
        let effects = state.step(event, attempts: &attempts)
        registry?.setActive(state.isActive)
        return effects
    }

    func poll(now: Double) -> Effects<CleanupEffect> {
        guard isActive else { return .none }
        let effects = send(.checkTokens(remaining: remaining))
        return effects.isEmpty ? send(.tick(now: now)) : effects
    }

    func closeBarrier() {
        barrier?.close()
        barrier = nil
    }

    func onExiting() {
        _ = send(.exiting)
        closeBarrier()
        registry?.reset()
    }

    deinit {
        barrier?.close()
        registry?.setActive(false)
    }

    struct Exit: Sendable, Equatable {
        let after: QuitAfter
        let terminateOpen: Bool
    }

    private func finish(_ effects: Effects<CleanupEffect>) -> Exit? {
        for effect in effects {
            switch effect {
            case .closeBarrier:
                closeBarrier()
                switch state.status {
                case .completed: QuitMarks.record("quit.cleanup.done")
                case .timedOut: QuitMarks.record("quit.cleanup.timeout")
                case .sessionEnd: QuitMarks.record("quit.cleanup.session_end")
                default: break
                }
            case .exitNow(let after, let terminateOpen):
                return Exit(after: after, terminateOpen: terminateOpen)
            case .armDeadline, .dispatchHooks: break
            }
        }
        return nil
    }

    func advance(now: Double) -> Exit? { finish(poll(now: now)) }
    func sessionEnd() -> Exit? { finish(send(.sessionEnd)) }

    /// Dispatch ordinary quit hooks first, then one cleanup token per opted-in
    /// host. The longest registered timeout is shared across every participant.
    @MainActor
    func begin(_ request: PendingQuit, hosts: [NativeCleanupHost], now: Double,
               wake: (@Sendable () -> Void)? = nil) -> Exit? {
        let hideEarly = registry !== QuitCleanupRegistry.shared || QuitLifecycle.shouldHideEarly(request.reason)
        return begin(request, hosts: hosts, now: now, hideEarly: hideEarly, wake: wake)
    }

    @MainActor
    func begin(_ request: PendingQuit, hosts: [NativeCleanupHost], now: Double,
               hideEarly: Bool, wake: (@Sendable () -> Void)? = nil) -> Exit? {
        let timeouts = hosts.compactMap(\.timeout)
        let effects = send(.start(count: timeouts.count, timeout: timeouts.max() ?? .zero,
                                  request: request, now: now))
        let exit = finish(effects)
        var attempt: AttemptToken?
        for case .dispatchHooks(let id) in effects { attempt = id }
        if attempt != nil || exit != nil {
            for host in hosts {
                host.cancel?()
                if hideEarly && (exit != nil || !host.keepVisible) { host.hide() }
            }
            if hideEarly { QuitMarks.record("quit.hidden") }
        }

        // Standalone drivers can be used in deterministic host tests without
        // changing the process-wide lifecycle or starting its watchdog.
        let process = registry === QuitCleanupRegistry.shared
        let runHooks = process
            ? QuitLifecycle.send(.start(ending: false, after: request.after),
                                 reason: request.reason).contains(.runHooks)
            : attempt != nil || exit != nil
        if runHooks {
            QuitLifecycle.withScopedQuit(.quitting(request.reason)) {
                for host in hosts { host.quit() }
            }
            QuitMarks.record("quit.hooks")
            if process { QuitLifecycle.send(.hooksRan) }
        }

        guard let attempt, case .starting(let live) = state, live.id == attempt else { return exit }
        let shared = CleanupBarrier(count: timeouts.count, wake: wake)
        barrier = shared
        QuitMarks.record("quit.cleanup.start")
        QuitLifecycle.withScopedQuit(.quitting(request.reason)) {
            for host in hosts where host.timeout != nil {
                // A nested OS session-end callback can invalidate the attempt.
                guard isActive else { break }
                host.cleanup(QuitCleanup(shared))
            }
        }
        return finish(send(.dispatched(attempt, remaining: shared.remaining, now: now)))
    }
}

/// Overlay the deferred cleanup phase on the normal NSTerminateLater handshake.
/// Duplicate interactive requests should wake the owner to answer NO. Session
/// end may preempt even a decision already queued behind a modal callback.
internal func stepQuitRequestWithCleanup(
    state: inout QuitRequestState, event: QuitRequestEvent, reason: QuitReason,
    hasRequestHooks: Bool, hasCleanupHooks: Bool, cleanupActive: Bool
) -> [QuitRequestEffect] {
    guard case .osQuitRequested(_, let quitting) = event else {
        return stepQuitRequest(state: &state, event: event)
    }
    if cleanupActive {
        if reason.isSessionEnd {
            switch state {
            case .idle: return [.returnNow]
            case .asking: break
            case .replyQueued: state = .replyQueued(allow: true)
            case .waitingForIdle: state = .waitingForIdle(allow: true)
            }
            return [.returnLater]
        }
        if state == .idle {
            state = .asking
            return [.wakeAndReturnLater]
        }
    }
    let effective = hasRequestHooks || hasCleanupHooks && !reason.isSessionEnd
    return stepQuitRequest(state: &state, event: .osQuitRequested(hasHooks: effective, quitting: quitting))
}
