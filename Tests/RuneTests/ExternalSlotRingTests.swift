import Testing
@testable import Rune

@Suite("External image ownership and in-flight cache leases")
struct ExternalSlotRingTests {
    @Test func ownershipRoundTripsForCopyAndSampling() {
        typealias Direction = DmabufBarrier.ExternalQueueFamily
        typealias Barrier = DmabufBarrier.BarrierSpec
        for source in [Direction.foreign, .externalFallback] {
            for target in [DmabufBarrier.ReadTarget.transferSrc, .shaderRead, .directSample] {
                let acquire = Barrier.planFor(phase: .acquire, target: target, external: source, queueFamilyIndex: 7)
                let release = Barrier.planFor(phase: .release, target: target, external: source, queueFamilyIndex: 7)
                #expect(acquire.srcQueueFamily == source.raw)
                #expect(acquire.dstQueueFamily == 7)
                #expect(release.srcQueueFamily == 7)
                #expect(release.dstQueueFamily == source.raw)
                #expect(acquire.oldLayout == .general)
                #expect(release.newLayout == .general)
                #expect(acquire.newLayout == release.oldLayout)
                #expect(acquire.dstAccess == release.srcAccess)
                #expect(acquire.dstStage == release.srcStage)
                #expect(acquire.srcAccess == .none && release.dstAccess == .none)
                if target == .transferSrc {
                    #expect(acquire == Barrier.plan(phase: .acquire, external: source, queueFamilyIndex: 7))
                    #expect(acquire.dstAccess == .transferRead && acquire.dstStage == .transfer)
                } else {
                    #expect(acquire.newLayout == .shaderReadOnlyOptimal)
                    #expect(acquire.dstAccess == .shaderRead)
                    #expect(acquire.dstStage == (target == .shaderRead ? .fragmentShader : .allCommands))
                }
                if source == .foreign {
                    #expect(acquire.srcStage == .topOfPipe && release.dstStage == .bottomOfPipe)
                    #expect(acquire.memoryBarrier == nil && release.memoryBarrier == nil)
                } else {
                    #expect(acquire.srcStage == .allCommands && release.dstStage == .allCommands)
                    #expect(acquire.memoryBarrier?.srcAccess == .memoryWrite)
                    #expect(acquire.memoryBarrier?.dstAccess == acquire.dstAccess)
                    #expect(release.memoryBarrier?.srcAccess == release.srcAccess)
                    #expect(release.memoryBarrier?.dstAccess == .memoryReadWrite)
                }
            }
        }
    }

    @Test func inFlightKeysCannotBeReusedOrEvicted() throws {
        var ring = ExternalSlotRing<Int, String>(maxEntries: 2, maxBytes: 20)
        let firstReservation = ring.insert(1, bytes: 10, value: "A")
        let secondReservation = ring.insert(2, bytes: 10, value: "B")
        let first = try #require(firstReservation)
        let second = try #require(secondReservation)
        withExtendedLifetime((first, second)) {
            if case .inUse = ring.lookup(where: { $0 == 1 }, fits: { _ in true }) {} else {
                Issue.record("a live lease must force a temporary import")
            }
            let rejected = ring.insert(3, bytes: 10, value: "C")
            let discarded = ring.retainLive { _ in false }
            #expect(rejected == nil)
            #expect(!discarded)
            #expect(ring.count == 2 && ring.totalBytes == 20)
        }
    }

    @Test func idleHitsPromoteAndInvalidatedValuesLeaveTheRing() {
        var ring = ExternalSlotRing<Int, String>(maxEntries: 2, maxBytes: 20)
        _ = ring.insert(1, bytes: 8, value: "A")
        _ = ring.insert(2, bytes: 8, value: "B")
        func lookup(_ key: Int) -> String? {
            if case .hit(let value, _) = ring.lookup(where: { $0 == key }, fits: { _ in true }) { return value }
            return nil
        }
        #expect(lookup(1) == "A")
        _ = ring.insert(3, bytes: 12, value: "C")
        #expect(lookup(2) == nil)
        #expect(lookup(3) == "C")
        #expect(lookup(1) == "A")
        if case .miss = ring.lookup(where: { $0 == 3 }, fits: { $0 == "different" }) {} else {
            Issue.record("stale resource survived a changed layout")
        }
        #expect(ring.totalBytes == 8 && ring.count == 1)
        let discarded = ring.retainLive { _ in false }
        #expect(discarded)
        #expect(ring.count == 0)
    }

    @Test func oversizeAndSaturatedBudgets() {
        var ring = ExternalSlotRing<Int, Int>(maxEntries: 0, maxBytes: 1)
        _ = ring.insert(1, bytes: 7, value: 2)
        #expect(ring.count == 1 && ring.totalBytes == 7)
        _ = ring.insert(2, bytes: 7, value: 4)
        #expect(ring.count == 1)
        var saturated = ExternalSlotRing<Int, Int>(maxEntries: 8, maxBytes: .max)
        for index in 0..<20 { _ = saturated.insert(index, bytes: .max, value: index) }
        #expect(saturated.totalBytes == .max)
        #expect(saturated.count == 8)
        saturated.clear()
        #expect(saturated.count == 0 && saturated.totalBytes == 0)
    }
}
