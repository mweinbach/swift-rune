import Testing
@testable import Rune

@Suite("Layer target handoff and format budgets")
struct LayerPlannerRevisionTests {
    private typealias Size = SIMD2<UInt32>
    private typealias Move = LayerTargetMove

    private func scope(_ width: Float, _ height: Float? = nil,
                       opacity: Float = 0.5, cache: (UInt64, UInt64)? = nil) -> LayerPlanScope {
        let edges = SIMD4<Float>(0, 0, width, height ?? width)
        return LayerPlanScope(begin: 0, end: 2, edges: edges, vis: edges, opacity: opacity, cache: cache)
    }

    private func decide(_ scopes: [LayerPlanScope], slots: [LayerHeld?] = [], retained: [LayerHeld] = [],
                        spare: [LayerHeld] = [], bpp: UInt64 = 8) -> LayerPlanner {
        let pool = LayerPoolSnapshot(slots: slots, retained: retained, spare: spare, bpp: bpp)
        var planner = LayerPlanner()
        planner.decide(plan: scopes, pools: pool, budget: LayerPolicy.defaultCacheBudget(bpp: bpp),
                       isolate: true, maxDim: 4096, maxTarget: 16384, rangesIncludeContents: true)
        return planner
    }

    @Test func finalBucketMayBeTruncatedAtAnUnalignedDeviceLimit() {
        var planner = LayerPlanner()
        let pool = LayerPoolSnapshot<LayerHeld>(slots: [], retained: [], spare: [], bpp: 4)
        planner.decide(plan: [scope(101, 100), scope(102, 20)], pools: pool, budget: 0,
                       isolate: true, maxDim: 101, maxTarget: 101, rangesIncludeContents: true)
        #expect(planner.dispositions[0] == .render(rect: [0, 0, 101, 100], cache: nil))
        #expect(planner.dispositions[1] == .inline)
        #expect(planner.targetMoves.contains(.pool(.create(slot: 0, size: [101, 101]))))
        let prior = LayerHeld(size: [101, 101], cache: nil)
        let held = LayerPoolSnapshot(slots: [prior], retained: [], spare: [], bpp: 4)
        planner.decide(plan: [scope(101, 100)], pools: held, budget: 0, isolate: true,
                       maxDim: 101, maxTarget: 101, rangesIncludeContents: true)
        #expect(planner.targetMoves == [.pool(.unblur(0))])
    }

    @Test func outgrownAndOversizedSlotsDropBeforeCreatingTheirReplacement() {
        for (held, wanted, bucket) in [
            (Size(64, 64), scope(410, 80), Size(448, 128)),
            (Size(512, 512), scope(64), Size(64, 64)),
        ] {
            let plan = decide([wanted], slots: [LayerHeld(size: held)])
            #expect(plan.targetMoves == [.dropSlot(0), .pool(.create(slot: 0, size: bucket)), .pool(.unblur(0))])
            #expect(plan.parked.len == 0)
        }
        let old = LayerHeld(size: Size(64, 64), cache: (7, 1))
        let plan = decide([scope(200, cache: (7, 2))], retained: [old])
        #expect(plan.targetMoves == [
            .pool(.set(slot: 0, from: .retained(0))), .dropSlot(0),
            .pool(.create(slot: 0, size: Size(256, 256))), .pool(.unblur(0)),
        ])
        #expect(plan.kept.len == 0 && plan.parked.len == 0)
    }

    @Test func retargetsSlotsAcrossSwapsAndChains() {
        let small = LayerHeld(size: Size(64, 64))
        let medium = LayerHeld(size: Size(256, 256))
        let large = LayerHeld(size: Size(512, 512))
        let swap = decide([scope(512), scope(64)], slots: [small, large])
        #expect(swap.slots == [.slot(1), .slot(0)])
        #expect(swap.parked.len == 0)
        #expect(swap.targetMoves == [.swap(0, 1, bothHeld: true),
                                    .pool(.unblur(1)), .pool(.unblur(0)), .pool(.unblur(1))])
        let chain = decide([scope(64), scope(256), scope(512)], slots: [medium, large, nil])
        #expect(chain.slots == [.new(Size(64, 64)), .slot(0), .slot(1)])
        #expect(chain.parked.len == 0)
        #expect(chain.targetMoves == [
            .swap(0, 1, bothHeld: true), .pool(.unblur(1)),
            .swap(0, 2, bothHeld: false), .pool(.unblur(2)),
            .pool(.create(slot: 0, size: Size(64, 64))),
            .pool(.unblur(0)), .pool(.unblur(1)), .pool(.unblur(2)),
        ])
    }

    @Test func flatteningParksAndReopeningReusesSameTexture() {
        let small = LayerHeld(size: Size(128, 128))
        let plan = decide([scope(256), scope(128), scope(128, opacity: 1)], slots: [small, small, small])
        #expect(plan.slots == [.new(Size(256, 256)), .slot(1), nil])
        #expect(plan.targetMoves.first == .dropSlot(0))
        #expect(plan.targetMoves.last == .pool(.park(2)))
        #expect(plan.parked.len == 1)
        for bounds in [Size(130, 130), Size(70, 70), Size(200, 70), Size(66, 600)] {
            let layer = scope(Float(bounds.x), Float(bounds.y))
            let bucket = LayerPlannerConstants.bucketOf(layer.edges).bucket
            let texture = LayerHeld(size: bucket)
            let reopened = decide([layer], spare: [texture])
            #expect(reopened.slots == [.spare(0)])
            #expect(reopened.parked.len == 0)
            let steady = decide([layer], slots: [texture])
            #expect(steady.slots == [.slot(0)])
            #expect(steady.targetMoves == [.pool(.unblur(0))])
        }
    }

    @Test func thinShrinkingLayerKeepsOneTexturePerHalving() {
        var held: LayerHeld?
        var allocations: [UInt32] = []
        for width in (64...640).reversed() {
            let plan = decide([scope(Float(width), 20)], slots: [held])
            #expect(plan.parked.len == 0)
            if case .new(let size)? = plan.slots[0] {
                allocations.append(size.x)
                held = LayerHeld(size: size)
            }
        }
        #expect(allocations == [640, 320, 192, 128])
    }

    @Test func legacyMoveProjectionReplaysSparseAndOccupiedHandoffs() {
        let pool = [LayerHeld(size: Size(256, 256)), LayerHeld(size: Size(512, 512))]
        let spare = LayerHeld(size: Size(64, 64))
        let plan = decide([scope(64), scope(256), scope(512)], slots: pool, spare: [spare])
        var slots: [LayerHeld?] = [pool[0], pool[1], nil]
        var spares = [spare]
        for move in plan.moves {
            switch move {
            case .park(let slot):
                if let target = slots[slot] { spares.append(target) }
                slots[slot] = nil
            case .set(let slot, .spare(let at)):
                spares.swapAt(at, spares.count - 1)
                slots[slot] = spares.removeLast()
            case .unblur: break
            default: Issue.record("Unexpected allocation during three-way handoff")
            }
        }
        #expect(slots == [spare, pool[0], pool[1]])
        #expect(spares.isEmpty)
    }

    @Test func scaledBudgetsEnforceEqualCapacityAndPreserveSmallSpares() {
        let flat = scope(64, opacity: 1)
        for bpp: UInt64 in [4, 8] {
            let maxCache = LayerPolicy.defaultCacheBudget(bpp: bpp)
            let maxSpare = LayerPolicy.spareBytes(bpp: bpp)
            #expect(maxCache / (64 * 64 * bpp) == UInt64(MAX_RETAINED_TARGETS))
            #expect(maxSpare / (64 * 64 * bpp) == UInt64(MAX_SPARE_TARGETS))
            let spare = [Size(64, 64), Size(128, 64)].map { LayerHeld(size: $0, bpp: bpp) }
            let huge = LayerHeld(size: Size(2816, 1472), bpp: bpp)
            #expect(huge.bytes <= maxCache && huge.bytes > maxSpare)
            let dropped = decide([flat], slots: [huge], spare: spare, bpp: bpp)
            #expect(dropped.targetMoves == [.dropSlot(0)])
            #expect(dropped.parked.len == 2)
            let slots = (1...9).map { LayerHeld(size: Size(512, 512), lastUsed: UInt64($0), bpp: bpp) }
            let closed = decide(Array(repeating: flat, count: 9), slots: slots, bpp: bpp)
            #expect(closed.parked.len == 8)
            #expect(closed.targetMoves.last == .pool(.drop(.spare(0))))
            let survivors = (0..<closed.parked.len).compactMap { index -> LayerHeld? in
                if case .slot(let i) = closed.parked.source(index) { return slots[i] }
                return nil
            }
            #expect(survivors.allSatisfy { $0.lastUsed >= 2 })
            #expect(survivors.reduce(0) { $0 + $1.bytes } == maxSpare)
        }
    }

    @Test func automaticBudgetFollowsFormatUntilExplicitOverride() {
        var sync = LayerPolicy.BudgetSync.automatic(applied: 32 << 20)
        #expect(sync.step(observed: 32 << 20, bpp: 4) == 16 << 20)
        #expect(sync.step(observed: 16 << 20, bpp: 8) == 32 << 20)
        #expect(sync.step(observed: 7 << 20, bpp: 4) == nil)
        #expect(sync == .explicit)
        #expect(sync.step(observed: 32 << 20, bpp: 4) == nil)
    }
}
