import Foundation
import Testing
@testable import Rune

#if canImport(Dispatch) && !os(WASI)
import Dispatch

@Suite("Latest request replacement and cancellation")
struct LatestOwnershipTests {
    private final class Key: Equatable, @unchecked Sendable {
        let serial: Int
        weak var owner: Latest<Int>?
        let released: DispatchSemaphore

        init(_ serial: Int, _ owner: Latest<Int>, _ released: DispatchSemaphore) {
            self.serial = serial
            self.owner = owner
            self.released = released
        }

        static func == (lhs: Key, rhs: Key) -> Bool { lhs.serial == rhs.serial }

        deinit {
            // Key destruction may consult the queue or submit new work.
            _ = owner?.isPending
            released.signal()
        }
    }

    @Test func cancelReplacementAndDropReleaseCapturedKeysOutsideTheCondition() {
        let dropped = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let q = Latest<Int>(debounceSeconds: 60)
            for number in 0..<8 {
                q.requestIfChanged(key: Key(number, q, dropped)) { $0.serial }
                if number == 4 { q.cancel() }
            }
            finished.signal()
        }
        #expect(finished.wait(timeout: .now() + 5) == .success)
        for _ in 0..<8 {
            if dropped.wait(timeout: .now() + 5) != .success {
                Issue.record("a superseded key was retained or dropped while locked")
                return
            }
        }
        #expect(dropped.wait(timeout: .now()) == .timedOut)
    }

    @Test func equalityRetainsSubmittedTypeAndAcceptsNonHashableKeys() {
        struct Query: Equatable, Sendable { let text: String }
        let woke = DispatchSemaphore(value: 0)
        let q = Latest<Int>(waker: { woke.signal() })
        q.requestIfChanged(key: Int(1)) { _ in 1 }
        #expect(woke.wait(timeout: .now() + 3) == .success)
        #expect(q.take() == 1)
        q.requestIfChanged(key: UInt(1)) { _ in 2 }
        #expect(woke.wait(timeout: .now() + 3) == .success)
        #expect(q.take() == 2)
        q.requestIfChanged(key: Query(text: "same")) { _ in 3 }
        #expect(woke.wait(timeout: .now() + 3) == .success)
        q.requestIfChanged(key: Query(text: "same")) { _ in 4 }
        #expect(q.take() == 3)
        #expect(!q.isPending)
    }

    @Test func staleBrowserTimerCannotStartAReplacementJob() throws {
        let inner = LatestInner<Int>(waker: nil)
        inner.slot.wait(due: 0) { 1 }
        let stale = try #require(inner.slot.waiting?.attempt)
        inner.slot.wait(due: 0) { 2 }
        let newest = try #require(inner.slot.waiting?.attempt)
        inner.drive(ifWaitingFor: stale)
        #expect(inner.slot.isPending)
        inner.drive(ifWaitingFor: newest)
        #expect(inner.slot.settledValue == .some(2))
    }
}
#endif
