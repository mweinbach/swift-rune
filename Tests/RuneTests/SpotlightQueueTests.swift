// SPDX-License-Identifier: MIT
import Foundation
import Testing
@testable import Rune

@Suite("Spotlight domain replacement")
struct SpotlightQueueTests {
    private typealias Queue = SpotlightSerialQueue

    /// The fake index can deliver duplicate, delayed or synchronous replies.
    private final class Index: @unchecked Sendable {
        let lock = NSLock()
        private var steps: [Queue.Step] = []
        private var callbacks: [Queue.Completion] = []
        private var completed: [String] = []
        var history: [Queue.Step] { lock.withLock { steps } }
        var results: [String] { lock.withLock { completed } }

        func record(_ step: Queue.Step, _ reply: @escaping Queue.Completion) {
            lock.withLock {
                steps.append(step)
                callbacks.append(reply)
            }
        }

        func done(_ name: String) -> Queue.Completion {
            { [self] outcome in
                lock.withLock {
                    switch outcome {
                    case .success: completed.append(name)
                    case .failure(let error): completed.append("\(name): \(error.description)")
                    }
                }
            }
        }

        func complete(_ index: Int, _ outcome: Queue.Outcome = .success(())) throws {
            let callback = lock.withLock { callbacks.indices.contains(index) ? callbacks[index] : nil }
            let respond = try #require(callback)
            respond(outcome)
        }

        func release() { lock.withLock { callbacks = [] } }
    }

    private let item = SpotlightItem(id: "1", title: "A note")

    @Test func validatesTheWholeOperationBeforeIndexingOrAnswering() throws {
        let index = Index()
        let bad = SpotlightItem(id: "", title: "Invalid")
        let domains = ["", "   \0\r\n"]
        for domain in domains {
            let result = Spotlight.replaceDomain(domain, items: [item], headless: true, onDone: index.done(domain))
            guard case .failure(.invalid) = result else { Issue.record("Accepted empty domain"); return }
        }
        let items = Spotlight.replaceDomain("notes", items: [item,bad], headless: true, onDone: index.done("bad"))
        guard case .failure(.invalid) = items else { Issue.record("Accepted an invalid item"); return }
        #if !os(macOS)
        let unsupported = Spotlight.replaceDomain("notes", items: [item], headless: false, onDone: index.done("os"))
        guard case .failure(.unsupported) = unsupported else { Issue.record("Unexpected platform support"); return }
        #endif
        #expect(index.results.isEmpty)
        try Spotlight.replaceDomain(" notes ", items: [item], headless: true, onDone: index.done("ok")).get()
        #expect(index.results == ["ok"])
    }

    @Test func aReplacementIsIndivisibleAndInheritsOnlyMissingDomains() throws {
        let index = Index()
        defer { index.release() }
        let queue = Queue { step, reply in index.record(step, reply) }
        let explicit = SpotlightItem(id: "2", title: "Other").domain("other")
        queue.replace(domain: "notes", items: [item, explicit], done: index.done("notes"))
        queue.enqueue(.deleteIDs(["stale"]), done: index.done("delete"))
        queue.replace(domain: "articles", items: [], done: index.done("articles"))
        queue.enqueue(.deleteAll, done: index.done("all"))
        #expect(index.history == [.deleteDomain("notes")])
        try index.complete(0)
        #expect(index.history == [.deleteDomain("notes"), .index([item.domain("notes"),explicit])])
        #expect(item.domainId == nil)
        try index.complete(0, .failure(.failed("stale")))
        #expect(index.results.isEmpty)
        try index.complete(1)
        #expect(index.history.last == .deleteIDs(["stale"]))
        #expect(index.results == ["notes"])
        try index.complete(2)
        #expect(index.history.last == .deleteDomain("articles"))
        try index.complete(3)
        #expect(index.history.last == .deleteAll)
        try index.complete(4)
        try index.complete(4)
        #expect(index.results == ["notes","delete","articles","all"])
        #expect(index.history.count == 5)
    }

    @Test func failedDeleteAbortsIndexAndAnIndexErrorStillCompletesTheQueue() throws {
        let index = Index()
        defer { index.release() }
        let queue = Queue { step, reply in index.record(step, reply) }
        queue.replace(domain: "A", items: [item], done: index.done("A"))
        queue.replace(domain: "B", items: [item], done: index.done("B"))
        let failure = SpotlightError.failed("rejected")
        try index.complete(0, .failure(failure))
        #expect(index.history == [.deleteDomain("A"), .deleteDomain("B")])
        try index.complete(1)
        #expect(index.history.last == .index([item.domain("B")]))
        try index.complete(2, .failure(failure))
        #expect(index.results == ["A: \(failure)", "B: \(failure)"])
    }

    @Test func synchronousFailureAndReentrantCompletionsNeverRunUnderTheLock() {
        let index = Index()
        defer { index.release() }
        let queue = Queue { step, reply in
            index.record(step, reply)
            if case .deleteIDs = step { throw SpotlightError.failed("unable to start") }
            reply(.success(()))
        }
        queue.enqueue(.deleteIDs(["0"])) { result in
            index.done("failed")(result)
            queue.replace(domain: "retry", items: [item], done: index.done("retried"))
            queue.enqueue(.deleteAll, done: index.done("last"))
            throw SpotlightError.failed("application callback")
        }
        #expect(index.history == [.deleteIDs(["0"]), .deleteDomain("retry"),
                                 .index([item.domain("retry")]), .deleteAll])
        #expect(index.results == ["failed: \(SpotlightError.failed("unable to start"))", "retried", "last"])
    }

    @Test func repeatedSynchronousCompletionsDontRecurseThroughTheFIFO() throws {
        let index = Index()
        defer { index.release() }
        let queue = Queue { step, reply in
            if case .deleteAll = step { index.record(step, reply) }
            else { reply(.success(())) }
        }
        queue.enqueue(.deleteAll, done: index.done("start"))
        for n in 0..<2_048 { queue.enqueue(.deleteIDs([String(n)]), done: index.done(String(n))) }
        try index.complete(0)
        #expect(index.results == ["start"] + (0..<2_048).map(String.init))
    }
}
