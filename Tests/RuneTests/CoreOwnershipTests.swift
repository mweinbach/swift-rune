import Foundation
import Testing
@testable import Rune

@Suite("Core storage, effects and main queue")
struct CoreOwnershipTests {
    @Test func sharedCopiesDetachOnFirstWriteOnly() {
        var empty = Cold<[Int]> { [] }
        let original = empty
        #expect(empty.strongCount == 0)
        #expect(empty.value == [])
        #expect(Cold.ptrEq(empty, original))
        let didMutate = empty.mutateIfPresent { $0.append(99) }
        #expect(!didMutate && empty.get() == nil)
        empty.value.append(1)
        #expect(!Cold.ptrEq(empty, original))
        var copy = empty
        #expect(Cold.ptrEq(copy, empty))
        #expect(empty.strongCount >= 2)
        copy.mutateIfPresent { $0.append(2) }
        #expect(!Cold.ptrEq(copy, empty))
        #expect(copy.intoOwned() == [1, 2])
        #expect(empty.intoOwned() == [1])
        let boxed = SharedBox([1, 2])
        var other = boxed
        #expect(MemoryLayout<SharedBox<[Int]>>.stride == MemoryLayout<UnsafeRawPointer>.stride)
        #expect(SharedBox.ptrEq(boxed, other))
        #expect(boxed.strongCount >= 2)
        other.value.append(3)
        #expect(!SharedBox.ptrEq(boxed, other))
        #expect(other.intoInner() == [1, 2, 3])
        #expect(boxed.intoInner() == [1, 2])
    }

    @Test func emptyManyCanBeReusedAndDoesNotMutateACopy() {
        var effects = Effects.two(1, 2)
        effects.push(3)
        let snapshot = effects
        effects.removeAll(keepingCapacity: true)
        guard case .many(let list) = effects.storage else {
            Issue.record("lost the reusable spill buffer")
            return
        }
        #expect(list.isEmpty && effects.isEmpty)
        effects.push(4)
        #expect(!effects.isEmpty)
        effects.append(contentsOf: 5...500)
        #expect(Array(snapshot) == [1, 2, 3])
        #expect(effects.count == 497)
        let drained = effects.drain()
        #expect(drained == Array(4...500))
        #expect(effects.isEmpty)
    }

    @Test func mainQueueDelaysSaturate() {
        #expect(dispatchDeltaNS(.zero) == 0)
        #expect(dispatchDeltaNS(.seconds(-1)) == 0)
        #expect(dispatchDeltaNS(.nanoseconds(1)) == 1)
        #expect(dispatchDeltaNS(.seconds(1) + .nanoseconds(5)) == 1_000_000_005)
        #expect(dispatchDeltaNS(.nanoseconds(Int64.max)) == .max)
        #expect(dispatchDeltaNS(.nanoseconds(Int64.max) + .nanoseconds(1)) == .max)
        #expect(dispatchDeltaNS(.seconds(Int64.max)) == .max)
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func mainQueueRunsOnceAndSurvivesThrow() async {
        struct Expected: Error {}
        let done: Int = await withCheckedContinuation { completion in
            onMain { throw Expected() }
            onMainAfter(.milliseconds(1)) { completion.resume(returning: 1) }
        }
        #expect(done == 1)
    }
    #endif
}
