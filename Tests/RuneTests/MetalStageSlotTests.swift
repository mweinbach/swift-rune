import Testing
@testable import Rune

@Suite struct MetalStageSlotTests {
    @Test func onlyChangedRasterFieldsAreSetAcrossBundleBoundaries() {
        var hardware = MetalRasterState()
        var next = MetalRasterState()
        #expect(hardware.transition(to: next).isEmpty)
        next.cull = 2
        next.winding = 1
        #expect(hardware.transition(to: next) == [.cull, .winding])
        #expect(hardware.transition(to: next).isEmpty)
        next.fill = 1
        next.clampDepth = true
        #expect(hardware.transition(to: next) == [.fill, .depthClip])
        #expect(hardware.resetDepthClip() == true)
        #expect(hardware.resetDepthClip() == false)
        #expect(hardware.transition(to: next) == [.depthClip])
        #expect(hardware.transition(to: .init()) == .all)
        #expect(hardware.resetDepthClip() == false)
    }

    @Test func invalidationSplitsOffsetOnlyBindsAndUncachedOverflow() {
        var slots = MetalStageSlots()
        #expect(slots.bindBuffer(0, 0x1234, 0) == true)
        #expect(slots.bindBuffer(0, 0x1234, 0) == false)
        #expect(slots.bindBuffer(0, 0x1234, 16) == true)
        #expect(slots.bindBuffer(0, 0x1234, 16) == false)
        #expect(slots.bindBuffer(0, 0x4567, 16) == true)
        #expect(slots.bindBuffer(15, 0x4567, 16) == true)
        #expect(slots.bindTexture(7, 0x89ab) == true)
        #expect(slots.bindSampler(3, 0xcdef) == true)
        slots.invalidateBuffer(0)
        #expect(slots.bindBuffer(15, 0x4567, 16) == false)
        #expect(slots.bindTexture(7, 0x89ab) == false)
        #expect(slots.bindSampler(3, 0xcdef) == false)
        #expect(slots.bindBuffer(0, 0x4567, 16) == true)
        for _ in 0..<2 {
            #expect(slots.bindBuffer(16, 0x4567, 16) == true)
            #expect(slots.bindTexture(8, 0x89ab) == true)
            #expect(slots.bindSampler(4, 0xcdef) == true)
        }
        slots.reset()
        #expect(slots.bindBuffer(0, 0x4567, 16) == true)
        #expect(slots.bindTexture(7, 0x89ab) == true)
        #expect(slots.bindSampler(3, 0xcdef) == true)
    }
}
