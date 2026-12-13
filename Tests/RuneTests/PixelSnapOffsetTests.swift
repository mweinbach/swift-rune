import Testing
@testable import Rune

@Suite("Independent paint offset snapping")
struct PixelSnapOffsetTests {
    @Test("Offset rounding can be turned off without disabling the entire subtree")
    func builder() {
        let original: El<Int> = el().pixelSnap().hairline()
        let reel = original.pixelSnapOffset(false)
        let copy = reel.pixelSnapOffset()
        #expect(original.pixelSnapEnabled)
        #expect(original.pixelSnapOffsetEnabled)
        #expect(reel.pixelSnapEnabled)
        #expect(!reel.pixelSnapOffsetEnabled)
        #expect(copy.pixelSnapOffsetEnabled)
        #expect(!reel.pixelSnap(false).pixelSnapEnabled)
    }

    @Test("A cancelling reel keeps the parent's live and resting snap deltas")
    func liveAndRest() {
        let scale: Float = 1.1
        var inherited = PixelSnap.Inherit()
        inherited.offsetSnap = SIMD2(0.3, -0.25)
        inherited.offsetSnapNow = SIMD2(-0.1, 0.25)
        var input = PixelSnap.NodeRigidInput(canSnap: true)
        input.offsetNow = SIMD2(0, -10.25)
        input.offsetTarget = SIMD2(0, -16)
        input.offsetAnimating = true
        let normal = PixelSnap.resolveNodeRigid(input, snap: &inherited, scale: scale)
        #expect(normal.ownOffsetSnapped)
        #expect(!normal.preservesOffset)
        #expect(normal.offDRest.y == -0.25 + PixelSnap.offsetDeltaPx(-16, scale: scale))
        #expect(normal.offDNow.y == 0.25 + PixelSnap.offsetDeltaPx(-10.25, scale: scale))

        input.snapOffset = false
        let reel = PixelSnap.resolveNodeRigid(input, snap: &inherited, scale: scale)
        #expect(!reel.ownOffsetSnapped)
        #expect(reel.preservesOffset)
        #expect(!reel.unSnappedOffset(hasOffset: true))
        #expect(reel.offDRest == inherited.offsetSnap)
        #expect(reel.offDNow == inherited.offsetSnapNow)
        #expect(reel.parentOffShift == SIMD2(-0.4, 0.5))
        var child = PixelSnap.Inherit()
        reel.handDown(to: &child, cover: false)
        #expect(child.offsetSnap == inherited.offsetSnap)
        #expect(child.offsetSnapNow == inherited.offsetSnapNow)
        reel.handDown(to: &child, cover: true)
        #expect(child.offsetSnap == .zero)
        #expect(child.offsetSnapNow == nil)
    }

    @Test("Scaled, layered, flight and disabled grids keep their ordinary text shift")
    func transformedGrid() {
        for mode in 0..<6 {
            var inherited = PixelSnap.Inherit()
            var input = PixelSnap.NodeRigidInput(canSnap: true)
            input.snapOffset = false
            input.offsetNow = SIMD2(0, -16)
            switch mode {
            case 0: input.unscaled = false
            case 1: input.inheritedUnitScale = false
            case 2: input.isFlight = true
            case 3: input.snapDisabled = true
            case 4: input.canSnap = false
            default: inherited.layer = 2
            }
            let resolved = PixelSnap.resolveNodeRigid(input, snap: &inherited, scale: 1.1)
            #expect(!resolved.ownOffsetSnapped)
            #expect(!resolved.preservesOffset)
            #expect(resolved.unSnappedOffset(hasOffset: true))
            #expect(!resolved.unSnappedOffset(hasOffset: false))
        }
    }
}
