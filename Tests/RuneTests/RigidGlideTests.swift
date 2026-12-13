import Testing
import RuneMotion
@testable import Rune

@Suite struct RigidGlideTests {
    private let id = NodeId(99)
    private let size = SIMD2<Float>(800, 600)

    @Test func growthTravelHoldsPixelPhaseAndLandsWithoutSettleDrift() {
        var glides = PixelSnap.Glides()
        for (index, y) in [Float(-2427.5), -1592.5, -1380.25, -1167.5].enumerated() {
            let moving = index == 1 || index == 2
            glides.beginFrame(t: Double(index) / 60, size: size)
            let (corr, active) = glides.rigidGlide(
                id, raw: .init(0, y), movingHint: .init(false, moving),
                holdCorrection: .init(false, moving), wakeDirect: true)
            #expect(!active.x)
            #expect(active.y == moving)
            if moving { #expect(abs(corr.y - 0.5) < 1e-4) }
        }
        #expect(!glides.isEasing)
        #expect(!glides.hasAnyActiveRigid())
    }

    @Test func releaseAndSettleOverTravelThenTime() {
        var glides = PixelSnap.Glides()
        func paint(_ y: Float, at time: Double, moving: Bool) -> Float {
            glides.beginFrame(t: time, size: size)
            let raw = SIMD2<Float>(0, y)
            let (corr, active) = glides.rigidGlide(id, raw: raw, movingHint: .init(false, moving), wakeDirect: true)
            #expect(!active.x)
            #expect(corr.x == 0)
            return PixelSnap.rigidShiftPx(raw, correction: corr, gliding: active).y
        }
        #expect(paint(10.35, at: 0, moving: false) == 10)
        #expect(abs(paint(10.75, at: 1 / 120, moving: true) - 10.54) < 1e-3)
        #expect(paint(11.55, at: 2 / 120, moving: true) == 11.55)
        let stop = 3.0 / 120
        #expect(paint(11.55, at: stop, moving: false) == 11.55)
        #expect(glides.isEasing)
        #expect(abs(paint(11.55, at: stop + 0.04, moving: false) - 11.775) < 1e-3)
        #expect(paint(11.55, at: stop + 0.09, moving: false) == 12)
        #expect(!glides.hasAnyActiveRigid())
        #expect(!glides.isEasing)
    }

    @Test func crossingAPixelBoundaryAndSnappingOnlyOneAxis() {
        var glides = PixelSnap.Glides()
        glides.beginFrame(t: 0, size: size)
        glides.settled = true
        let start = SIMD2<Float>(repeating: 10.49)
        let rest = glides.rigidGlide(id, raw: start, movingHint: .init(true, true))
        #expect(!rest.gliding.any)
        glides.beginFrame(t: 1 / 120, size: size)
        let raw = SIMD2<Float>(repeating: 10.51)
        let first = glides.rigidGlide(id, raw: raw, movingHint: .init(true, true))
        #expect(first.gliding == .init(true, true))
        #expect(abs(raw.x + first.correction.x - 10) < 0.1)
        glides.snapRigidX(id)
        #expect(glides.hasActiveRigid(id))
        let yOnly = glides.rigidGlide(id, raw: .init(repeating: 10.91),
                                      movingHint: .init(false, true))
        #expect(yOnly.gliding == .init(false, true))
        #expect(abs(yOnly.correction.y + 0.49 * 0.58) < 1e-3)
        glides.snapRigidY(id)
        #expect(!glides.hasActiveRigid(id))
        #expect(glides.hasActiveOrSnappedRigid(id))
        let xOnly = glides.rigidGlide(id, raw: .init(11.2, 10.95), movingHint: .init(true, false))
        #expect(xOnly.gliding == .init(true, false))
        glides.snapRigid(id)
        let direct = glides.rigidGlide(id, raw: .init(11.45, 10.3), movingHint: .init(true, false))
        #expect(abs(direct.correction.x + 11.45 - 11) < 1e-4)
        glides.remove(id: id)
        #expect(!glides.hasRigidTrack(id))
    }

    @Test func gpuSeedReflowAndInterruption() {
        var glides = PixelSnap.Glides()
        glides.beginFrame(t: 0.2, size: size)
        let xy = SIMD2<Float>(10.2, 20.65)
        glides.seedMovingRigid(id, raw: xy)
        glides.advanceRigidRaw(id, raw: .init(11.25, 21.25))
        glides.settleRigid(id)
        #expect(glides.isEasing)
        glides.beginFrame(t: 0.24, size: size)
        let half = glides.rigidGlide(id, raw: .init(11.25, 21.25), movingHint: .init())
        #expect(abs(half.correction.y + 0.125) < 1e-4)
        glides.beginFrame(t: 0.30, size: size)
        _ = glides.rigidGlide(id, raw: .init(11.25, 21.25), movingHint: .init())
        let reflow = glides.rigidGlide(id, raw: .init(11.25, 30.6), movingHint: .init(),
                                       reflowOnly: .init(false, true), wakeDirect: true)
        #expect(!reflow.gliding.any)
        #expect(!glides.isEasing)
    }

    @Test(arguments: [true, false])
    func cpuAndReducedMotionProduceWholePixelsWithoutSettling(cpu: Bool) {
        var glides = PixelSnap.Glides()
        glides.cpuIntegerRigid = cpu
        glides.reducedMotion = !cpu
        for index in 0..<12 {
            glides.beginFrame(t: Double(index) / 120, size: size)
            let xy = SIMD2<Float>(Float(index) * 0.36, Float(index) * -0.42)
            let result = glides.rigidGlide(id, raw: xy, movingHint: .init(true, true), wakeDirect: true)
            let shift = PixelSnap.rigidShiftPx(xy, correction: result.correction, gliding: result.gliding)
            #expect(shift == shift.rounded(.toNearestOrAwayFromZero))
            #expect(!result.gliding.any)
            #expect(!glides.isEasing)
        }
    }

    @Test func shiftedLayerAndPlainBoxUseTheSameSubpixelTranslation() {
        var glides = PixelSnap.Glides()
        glides.beginFrame(t: 0, size: size)
        let raw = SIMD2<Float>(0.25, -7.35), shift = SIMD2<Float>(0.125, -7.35)
        let edges = SIMD4<Float>(0.25, 2.65, 30.25, 12.65)
        let expected = SIMD4<Float>(0.125, 2.65, 30.125, 12.65)
        let plain = glides.atRest(id: id, r: edges, rigid: raw, parent: nil, shift: shift)
        for index in 0..<4 { #expect(abs(plain.0[index] - expected[index]) < 1e-4) }
        let layer = glides.layer(id: id, r: edges, unscaled: edges, rigid: raw, cached: false, shift: shift)
        let box = glides.snapped(id: id, motion: nil, r: edges, unscaled: edges,
                                 snap: .rigidOnly(raw, shift: shift), layer: layer, scale: 1, parent: nil)
        #expect(box.0 == plain.0)
    }
}
