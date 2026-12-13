#if canImport(Dispatch) && !os(WASI)
import Dispatch
import Foundation

/// The host owns installations and cancellation. The worker owns only
/// immutable shader inputs, a completion ticket and a weak wake handle.
final class OutlinePipelineBuild<Pipeline: Sendable> {
    typealias Answer = Result<Pipeline, Error>

    private final class Ticket: @unchecked Sendable {
        let lock = NSLock()
        let group = DispatchGroup()
        var result: Answer?
        var cancelled = false
        weak var wake: Waker?

        init(_ wake: Waker) {
            self.wake = wake
            group.enter()
        }

        func finish(_ answer: Answer) {
            let notify: Waker? = lock.withLock {
                guard !cancelled else { return nil }
                result = answer
                return wake
            }
            group.leave()
            notify?.wake()
        }
    }

    private let ticket: Ticket

    init(wake: Waker, build: @escaping @Sendable () throws -> Pipeline) {
        let ticket = Ticket(wake)
        self.ticket = ticket
        DispatchQueue.global(qos: .userInitiated).async {
            if ticket.lock.withLock({ ticket.cancelled }) {
                ticket.group.leave()
            } else {
                ticket.finish(Result { try build() })
            }
        }
    }

    func take(wait: Bool = false) -> Answer? {
        if wait { ticket.group.wait() }
        return ticket.lock.withLock {
            defer { ticket.result = nil }
            return ticket.result
        }
    }

    func cancel() {
        let result = ticket.lock.withLock {
            ticket.cancelled = true
            defer { ticket.result = nil }
            return ticket.result
        }
        withExtendedLifetime(result) {}
    }

    deinit { cancel() }
}
#endif

#if canImport(CRuneGL)
import Foundation

/// KHR/ARB parallel shader completion must be queried with the drawing
/// context current. Request a paced owner-thread check instead of making
/// GL calls on a background queue or spinning during a cold link.
final class OutlineDriverCheck: @unchecked Sendable {
    private let lock = NSLock()
    private var scheduled = false
    private var ready = false

    func schedule(_ wake: Waker) {
        #if canImport(Dispatch) && !os(WASI)
        let arm = lock.withLock {
            guard !scheduled && !ready else { return false }
            scheduled = true
            return true
        }
        guard arm else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(12)) {
            [weak self, weak wake] in
            guard let self else { return }
            lock.withLock {
                scheduled = false
                ready = true
            }
            wake?.wake()
        }
        #endif
    }

    func takeRefresh() -> Bool {
        lock.withLock {
            defer { ready = false }
            return ready
        }
    }
}
#endif
