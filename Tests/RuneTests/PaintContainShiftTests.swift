// crates/rune/src/runtime/paint/shift/contain_tests.rs
import RuneMotion
import Testing
@testable import Rune

@Suite("Horizontal paint containment")
struct PaintContainShiftTests {
    private func state(_ x: Float, y: Float = 0) -> ShiftInheritState {
        ShiftInheritState(dx: x, dy: y, rigid: SIMD2(x, y))
    }

    private func plan(_ old: ShiftInheritState, _ current: ShiftInheritState,
                      flags: PaintContainShift = [], scale: Float = 1) -> ShiftPlan? {
        let bounds = SIMD4<Float>(80, 90, 130, 190)
        let record = ShiftRec(inhBase: 4, origin: SIMD4(old.dx, old.dy, old.rigid.x, old.rigid.y),
                              bounds: bounds, cull: bounds, flags: [.anySeen, .shiftVis], containment: flags)
        return PaintKeep.planShift(rec: PaintRec(), sr: record, previous: old, inh: current,
                                   inhBase: 4, inhFull: 5, pixelScale: scale)
    }

    @Test func explicitOriginAllowsOnlyExactIntegerHorizontalMotion() throws {
        for scale: Float in [1, 1.25, 1.5, 2] {
            let root = PaintContainShift.explicitOrigin(SIMD2(44, 0), parentX: 0,
                                                        outgoingRigidX: 44, scale: scale)
            let result = try #require(plan(state(0), state(-8), flags: root, scale: scale))
            #expect(result.shiftX == -8 * scale && !result.containXShifted)
            #expect(plan(state(0), state(-8, y: 4), flags: root, scale: scale) == nil)
            #expect(plan(state(0), state(0.25), flags: root, scale: scale) == nil)
        }
        var glide = state(-4)
        glide.rigidGlidingX = true
        #expect(plan(state(0), glide, flags: .origin) == nil)
        glide.rigidGlidingX = false
        glide.rigidCorrectionX = 0.1
        #expect(plan(state(0), glide, flags: .origin) == nil)
    }

    @Test func halfQuantumAndNestedContainmentsCannotDriftThroughZero() {
        let origin = PaintContainShift.explicitOrigin(SIMD2(0.4921875, 0), parentX: 0,
                                                      outgoingRigidX: 0.4921875, scale: 1)
        #expect(origin.contains(.unshiftable))
        #expect(!PaintContainShift.preservesPhase(from: 0.4921875, to: -0.5078125, pixels: -1, scale: 1))
        #expect(plan(state(0), state(-1), flags: origin) == nil)
        var recs = [PaintRec(), PaintRec()]
        var shifts = [ShiftRec(containment: .selfOrigin), ShiftRec(containment: .origin)]
        PaintKeep.foldIntoParent(parentHasClip: false, recs: &recs, shift: &shifts, child: 1, parent: 0)
        #expect(shifts[0].containment.contains(.nestedMix))
        #expect(plan(state(0), state(-8), flags: shifts[0].containment) == nil)
        #expect(MemoryLayout<ShiftRec>.stride == 64)
    }

    @Test func selfOriginAndEnteringOriginAdvanceTogether() throws {
        var snap = PixelSnap.Inherit()
        snap.selfOrigin = SIMD2(40, 20)
        snap.containSelf(snap.selfOrigin)
        let root = PaintContainShift.selfOrigin(snap, canSnap: true, gliding: false, lifted: false,
                                                nodeScale: 1, scale: 1.25)
        #expect(root == .selfOrigin)
        var a = state(0), b = state(8)
        a.snapContain = SIMD2(40, 20)
        a.snapSteady = a.snapContain
        b.snapContain = SIMD2(48, 20)
        b.snapSteady = b.snapContain
        let result = try #require(plan(a, b, flags: root, scale: 1.25))
        #expect(result.containXShifted)
        var shifted = a
        result.patchContainment(&shifted, inSelfOrigin: false)
        #expect(shifted.snapContain == b.snapContain && shifted.snapSteady == b.snapSteady)
        #expect(plan(a, b, flags: .origin, scale: 1.25) == nil)
        b.snapContain = a.snapContain
        #expect(plan(a, b, flags: root, scale: 1.25) == nil)
        snap.selfDelta = SIMD2(1, 0)
        #expect(PaintContainShift.selfOrigin(snap, canSnap: true, gliding: false, lifted: false,
                                             nodeScale: 1, scale: 1.25).contains(.unshiftable))
    }

    @Test func layerMustBeSettledAndKeepTheSameVerticalPose() {
        var glides = PixelSnap.Glides()
        var layer = PixelSnap.LayerSnap.none
        layer.to = 1
        glides.now.append(layer)
        glides.beginFrame(t: 1, size: SIMD2(200, 100))
        layer.rigid.x = 8
        layer.shift.x = 8
        glides.now.append(layer)
        #expect(glides.layerHorizontalShiftOK(1, pixels: 8))
        #expect(!glides.layerHorizontalShiftOK(1, pixels: 7))
        glides.now[0].shiftY = 0.5
        #expect(!glides.layerHorizontalShiftOK(1, pixels: 8))
        glides.now[0].shiftY = 0
        glides.now[0].w0 = 0.4
        #expect(!glides.layerHorizontalShiftOK(1, pixels: 8))
    }
}
