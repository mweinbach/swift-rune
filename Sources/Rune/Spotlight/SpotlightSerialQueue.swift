// SPDX-License-Identifier: MIT
import Foundation

/// Serializes CoreSpotlight writes, including the two halves of a domain
/// replacement. The platform and application callbacks always run unlocked.
internal final class SpotlightSerialQueue: @unchecked Sendable {
    typealias Outcome = Result<Void, SpotlightError>
    typealias Completion = @Sendable (Outcome) -> Void
    typealias Dispatch = @Sendable (Step, @escaping Completion) throws -> Void
    enum Step: Sendable, Equatable {
        case index([SpotlightItem]), deleteIDs([String]), deleteDomain(String), deleteAll
    }

    private struct Job {
        var step: Step
        let replacement: [SpotlightItem]?
        let done: @Sendable (Outcome) throws -> Void
    }
    private enum Work {
        case submit(UInt64, Step)
        case finish(@Sendable (Outcome) throws -> Void, Outcome)
    }

    private let lock = NSLock()
    private let dispatch: Dispatch
    private var nextID: UInt64 = 0
    private var active: Job?
    private var pending: ArraySlice<Job> = []
    private var continuation: Job?
    private var finished: Work?
    private var draining = false

    init(dispatch: @escaping Dispatch) { self.dispatch = dispatch }

    func enqueue(_ step: Step, done: @escaping @Sendable (Outcome) throws -> Void) {
        submit(Job(step: step, replacement: nil, done: done))
    }

    func replace(domain: String, items: [SpotlightItem], done: @escaping @Sendable (Outcome) throws -> Void) {
        // Snapshot the normalized identifiers before deleting anything.
        let prepared = items.map { $0.domainId == nil ? $0.domain(domain) : $0 }
        submit(Job(step: .deleteDomain(domain), replacement: prepared.isEmpty ? nil : prepared, done: done))
    }

    private func submit(_ job: Job) {
        lock.withLock { pending.append(job) }
        drain()
    }

    private func complete(_ id: UInt64, _ outcome: Outcome) {
        lock.withLock {
            // A duplicate callback from a finished delete must not complete
            // the index, or advance a newly enqueued request.
            guard id == nextID, let job = active else { return }
            active = nil
            if case .success = outcome, let items = job.replacement {
                continuation = Job(step: .index(items), replacement: nil, done: job.done)
            } else {
                finished = .finish(job.done, outcome)
            }
        }
        drain()
    }

    /// One caller owns the pump. Synchronous and reentrant completions simply
    /// make more work available to its next iteration.
    private func drain() {
        guard lock.withLock({
            guard !draining, active == nil else { return false }
            draining = true
            return true
        }) else { return }
        while let work = nextWork() {
            switch work {
            case .submit(let id, let step):
                do { try dispatch(step) { [self] result in complete(id, result) } }
                catch let error as SpotlightError { complete(id, .failure(error)) }
                catch { complete(id, .failure(.failed(error.localizedDescription))) }
            case .finish(let done, let outcome):
                do { try done(outcome) }
                catch { RuneStandardIO.error("rune: Spotlight completion failed: \(error)\n") }
            }
        }
    }

    private func nextWork() -> Work? {
        lock.withLock {
            if let finished {
                self.finished = nil
                return finished
            }
            guard active == nil, let job = continuation ?? pending.popFirst() else {
                draining = false
                return nil
            }
            continuation = nil
            if pending.isEmpty { pending = [] }
            else if pending.startIndex > 128 && pending.startIndex > pending.count {
                pending = ArraySlice(Array(pending))
            }
            nextID &+= 1
            if nextID == 0 { nextID = 1 }
            active = job
            return .submit(nextID, job.step)
        }
    }

    static func log(_ operation: String) -> Completion {
        { result in
            if case .failure(let error) = result {
                RuneStandardIO.error("rune: Spotlight \(operation) failed: \(error)\n")
            }
        }
    }
}
