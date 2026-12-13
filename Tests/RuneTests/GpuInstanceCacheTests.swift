import Testing
@testable import Rune

@Suite struct GpuInstanceCacheTests {
    private final class Instance {
        var current = true
        var disposed: (() -> Void)?
        deinit { disposed?() }
    }

    @Test func reentryKeepsTheWinnerAndDropsReplacedAndRedundantInstancesOutsideTheLock() {
        let cache = GpuInstanceCache<String, Instance>.Shared()
        var retirements: [Int] = []
        func lookup(_ make: () -> Instance) -> Instance {
            cache.cachedInstanceUnlocked(key: "surface", isCurrent: { $0.current },
                                         expectedGeneration: 7, currentGeneration: { 7 }) {
                (make(), false)
            }
        }
        weak var installed: Instance?
        do {
            let first = lookup {
                let winner = lookup { Instance() }
                installed = winner
                let redundant = Instance()
                redundant.disposed = { [weak cache] in retirements.append(cache?.count ?? -1) }
                return redundant
            }
            #expect(first === installed)
            #expect(retirements == [1])
            #expect(lookup { Issue.record("Cached instance was bypassed"); return Instance() } === first)
            first.disposed = { [weak cache] in retirements.append(cache?.count ?? -1) }
            first.current = false
        }
        let valid = lookup { Instance() }
        #expect(valid.current)
        #expect(installed == nil)
        #expect(retirements == [1, 1])
        #expect(cache.count == 1)
        cache.removeAll { $0 == "surface" }
        #expect(cache.count == 0)
    }

    @Test func generationChangePreventsPublicationDuringCreation() {
        let cache = GpuInstanceCache<Int, Instance>.Shared()
        var generation: UInt64 = 41
        let reentered = cache.cachedInstanceUnlocked(key: 1, isCurrent: { $0.current },
                                                     expectedGeneration: 41,
                                                     currentGeneration: { generation }) {
            generation = 42
            return (Instance(), true)
        }
        #expect(reentered.current)
        #expect(cache.count == 0)
        let replacement = cache.cachedInstanceUnlocked(key: 1, isCurrent: { $0.current },
                                                       expectedGeneration: 42,
                                                       currentGeneration: { generation }) {
            (Instance(), true)
        }
        #expect(replacement !== reentered)
        let normal = cache.cachedInstanceUnlocked(key: 1, requireNonDirect: true, isCurrent: { $0.current },
                                                  expectedGeneration: 42,
                                                  currentGeneration: { generation }) {
            (Instance(), false)
        }
        #expect(normal !== replacement)
        #expect(cache.count == 2)
    }
}
