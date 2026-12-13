import Testing
@testable import Rune

@Suite("Runtime companion slots", .serialized)
struct RuntimeCompanionTests {
    private struct Cache {
        var tag = 0
        var rests: [UInt64] = []
        var trims: [UInt64] = []
    }
    private final class Probe {
        weak var cache: RuntimeSlot<Cache>?
        var local: UInt64 = 0
        var global: UInt64 = 0
        var builds = 0
    }

    private func window(_ tag: Int, _ probe: Probe) -> Runtime<Int> {
        Runtime(state: tag, viewport: .init(100, 100)) { state, _ in
            let cache = runtimeSlotWithTrim(
                Cache.init,
                rest: { cache, generation in cache.rests.append(generation) },
                trim: { cache, generation in cache.trims.append(generation) }
            )
            cache.value.tag = state
            probe.cache = cache
            probe.local = runtimeCommitGeneration()
            probe.global = commitGeneration()
            probe.builds += 1
            return text(String(state))
        }
    }

    @Test func isolatedGenerationsAndSharedRestGating() throws {
        var rests = 0
        var trims = 0
        var windowRests = 0
        let restID = RuntimeRestHooks.register(shared: true) { rests += 1 }
        let windowID = RuntimeRestHooks.register {
            windowRests += 1
            RuntimeRestHooks.runAll()
        }
        let trimID = RuntimeTrimHooks.register { trims += 1; RuntimeTrimHooks.runAll() }
        defer {
            RuntimeRestHooks.unregister(restID)
            RuntimeRestHooks.unregister(windowID)
            RuntimeTrimHooks.unregister(trimID)
        }
        let a = Probe()
        let b = Probe()
        let second = window(2, b)
        var first: Runtime<Int>? = window(1, a)
        first?.frame(at: 0)
        second.frame(at: 0)
        #expect(a.local == 1 && b.local == 1)
        #expect(a.global != b.global)
        #expect(a.cache !== b.cache)
        #expect(a.cache?.value.tag == 1)
        #expect(b.cache?.value.tag == 2)
        let detached = runtimeSlot(Cache.init)
        #expect(a.cache !== detached && b.cache !== detached)

        let oldCommit = b.global
        second.update(at: 0.1) { n, _ in n = 22 }
        second.frame(at: 0.1)
        #expect(b.local == 2)
        #expect(b.cache?.value.tag == 22)
        #expect(isLiveCommit(a.global) && isLiveCommit(b.global))
        #expect(!isLiveCommit(oldCommit) && !isLiveCommit(0))

        second.trimUnused()
        #expect(trims == 1 && rests == 0)
        #expect(b.cache?.value.trims == [2])
        #expect(a.cache?.value.trims == [])
        second.frame(at: 0.2)
        #expect(b.builds == 2)
        second.rest(at: 0.3)
        #expect(b.cache?.value.rests == [2])
        #expect(a.cache?.value.rests == [])
        #expect(trims == 2 && rests == 0)
        #expect(windowRests == 1)
        first?.rest(at: 0.4)
        #expect(a.cache?.value.rests == [1])
        #expect(rests == 1)
        #expect(windowRests == 2)
        first = nil
        #expect(a.cache == nil)
        #expect(b.cache != nil)
        #expect(!isLiveCommit(a.global) && isLiveCommit(b.global))
        withExtendedLifetime(second) {}
    }

    @Test func slotsAllowNestedCreationAndSkipBorrowedCallbacks() {
        struct Nested { var value = 5 }
        let probe = Probe()
        let runtime = window(42, probe)
        runtime.frame(at: 0)
        runtime.update(at: 0.1) { _, _ in
            let existing = runtimeSlot(Cache.init)
            #expect(existing === probe.cache)
            let nested = runtimeSlot { Nested(value: existing.value.tag) }
            #expect(nested.value.value == 42)
            existing.withValue { cache in
                runtime.trimUnused()
                #expect(cache.trims.isEmpty)
            }
        }
        runtime.trimUnused()
        #expect(probe.cache?.value.trims == [1])
        runtime.rest()
    }
}
