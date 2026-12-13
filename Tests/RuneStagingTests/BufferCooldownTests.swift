import Testing
@testable import RuneStaging
#if canImport(Metal)
import Metal
#endif

@Suite("Upload buffer cooldown and reallocation")
struct BufferCooldownTests {
    @Test func floorAndStrideAwareShrinkPlans() {
        let mib = 1 << 20
        func plan(_ bytes: Int, _ used: Int, _ floor: Int = 0, stride: Int = 128) -> BufferCooldown.Plan {
            BufferCooldown.shrinkPlan(currentBytes: bytes, usedBytes: used, minBytes: 32 << 10,
                                      allocationFloor: floor, stride: stride)
        }
        #expect(plan(2 * mib, 2_000 * 128) == .immediate(2_048))
        #expect(plan(2 * mib, 600 << 10) == .cooldown(8_192))
        #expect(plan(mib, 260 << 10) == .cooldown(4_096))
        #expect(plan(mib, 500 << 10) == .cooldown(4_096))
        #expect(plan(mib, (512 << 10) + 1) == .none)
        #expect(plan(256 << 10, 64 << 10) == .immediate(512))
        #expect(plan(256 << 10, (64 << 10) + 1) == .cooldown(1_024))
        #expect(plan(2 * mib, 0) == .immediate(256))
        #expect(plan(32 << 10, 0) == .none)
        #expect(plan(128 << 10, 0, 64 << 10) == .cooldown(512))
        #expect(plan(256 << 10, 0, 64 << 10) == .immediate(512))
        #expect(plan(2 * mib, 0, stride: 0) == .none)
        #expect(plan(2 * mib, Int.max) == .none)
        #expect(BufferCooldown.shrinkPlan(currentBytes: 98_304, usedBytes: 4_800, minBytes: 4_096,
                                          allocationFloor: 0, stride: 48) == .immediate(171))
    }

    @Test func threeWarmTicksThenLiveShrinkOnDemandWithBurstReset() {
        let current = 1 << 20
        var policy = BufferCooldown()
        func tick() -> Int? {
            policy.trim(currentBytes: current, usedBytes: current / 2, minBytes: 0, stride: 128)
        }
        func demand(_ count: Int) -> Int? {
            policy.demand(count: count, currentBytes: current, stride: 128, allocationFloor: 0)
        }
        for i in 1...3 {
            #expect(tick() == nil)
            #expect(policy.state == .quiet(streak: i))
        }
        #expect(demand(4096) == nil)
        #expect(policy.state == .quiet(streak: 3))
        #expect(demand(4097) == nil)
        #expect(policy.state == .active)
        for _ in 1...4 { #expect(tick() == nil) }
        #expect(policy.state == .readyToShrink(targetCapacity: 4096))
        #expect(demand(1500) == 4096)
        #expect(policy.state == .active)
        for _ in 1...4 { #expect(tick() == nil) }
        #expect(demand(4097) == nil)
        #expect(policy.state == .active)
        #expect(tick() == nil)
        policy.reallocated()
        #expect(policy.state == .active)
    }

    @Test func idleHalfCapacityCanShrinkOnFourthTick() {
        var policy = BufferCooldown()
        for turn in 1...4 {
            let target = policy.trim(currentBytes: 128 << 10, usedBytes: 0, minBytes: 1024,
                                     allocationFloor: 64 << 10, stride: 128)
            #expect(target == (turn == 4 ? 512 : nil))
        }
        #expect(policy.state == .active)
    }

    #if canImport(Metal)
    @Test func metalGrowthQuietTrimAndDeferredShrink() {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let minimum = 256 * 128
        var buffer = GrowBuffer(device: device, label: "Cooldown", stride: 128,
                                initialCapacity: 256, minBytes: minimum)
        let grew = buffer.ensure(device: device, count: 16_000)
        #expect(grew && buffer.capacity == 16_384)
        for _ in 0..<4 {
            let replaced = buffer.shrinkIfOversized(device: device, usedBytes: 5_000 * 128, minBytes: minimum)
            #expect(!replaced && buffer.capacity == 16_384)
        }
        let deferred = buffer.ensure(device: device, count: 5_000)
        #expect(deferred && buffer.capacity == 8_192)
        let immediate = buffer.shrinkIfOversized(device: device, usedBytes: 2_000 * 128, minBytes: minimum)
        #expect(immediate && buffer.capacity == 2_048)
        let idle = buffer.shrinkIfOversized(device: device, usedBytes: 0, minBytes: minimum)
        #expect(idle && buffer.capacity == 256)
        #expect(buffer.byteLength == minimum)
    }
    #endif
}
