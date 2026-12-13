import Foundation
import Testing
@testable import Rune

@Suite("Windows video promotion and display alpha")
struct WindowsVideoPromotionTests {
    private let size = SIMD2<UInt32>(640, 360)
    private let at = SIMD2<Int32>(-13, 40)

    @Test func waitForAPrimedVisualThenPunchOnlyAtTheSamePlace() {
        var phase = WindowsVideoPromotion.drawn
        func step(_ still: Bool, _ ready: Bool, _ showing: Bool) -> WindowsVideoPromotion.Effect {
            phase.step(still: still, ready: ready, showing: showing, size: size, at: at)
        }
        #expect(step(false, true, true) == .ask(nil))
        #expect(step(true, false, true) == .ask(nil))
        #expect(!phase.needsFrame(showing: false))
        #expect(step(true, true, false) == .ask(size))
        #expect(phase.needsFrame(showing: true))
        #expect(step(true, true, false) == .ask(size))
        #expect(step(true, true, true) == .show(at))
        #expect(step(true, true, true) == .punch)
        #expect(!phase.needsFrame(showing: true))
        #expect(phase.needsFrame(showing: false))
        #expect(step(true, true, false) == .ask(nil))
        #expect(!phase.wantsPictures)
    }

    @Test func anyChangeWithdrawsTheVisualBeforeTheUIDraw() {
        for ready in [true, false] {
            for still in [true, false] {
                for showing in [true, false] {
                    for sameSize in [true, false] {
                        for sameAt in [true, false] {
                            var phase = WindowsVideoPromotion.layered(size, at)
                            let effect = phase.step(still: still, ready: ready, showing: showing,
                                                    size: sameSize ? size : size &+ 1,
                                                    at: sameAt ? at : at &+ 1)
                            let safe = ready && still && showing && sameSize && sameAt
                            #expect(effect == (safe ? .punch : .ask(nil)))
                            #expect(phase == (safe ? .layered(size, at) : .drawn))
                        }
                    }
                }
            }
        }
    }

    @Test func aSecondDrawAbortsBothPlacingAndLayered() {
        for initial in [WindowsVideoPromotion.placing(size), .layered(size, at)] {
            var phase = initial
            #expect(phase.step(still: true, ready: false, showing: true, size: size, at: at) == .ask(nil))
            #expect(phase == .drawn)
            #expect(phase.step(still: true, ready: true, showing: true, size: size, at: at) == .ask(size))
            #expect(phase.step(still: true, ready: true, showing: true, size: size &+ 1, at: at) == .ask(nil))
        }
    }

    @Test func alphaSwitchIsConsumedOnceAndARefusalDoesNotSpin() {
        var policy = WindowsVideoLayerAlpha()
        #expect(policy.finishFrame(wanted: true, premultiplied: false, fixedAlpha: false, handed: nil) == false)
        #expect(policy.finishFrame(wanted: true, premultiplied: false, fixedAlpha: false, handed: 0) == true)
        #expect(policy.needsFrame)
        #expect(policy.takeAlpha() == true)
        #expect(policy.takeAlpha() == nil)
        policy.failed(premultiplied: true)
        #expect(policy.finishFrame(wanted: true, premultiplied: false, fixedAlpha: false, handed: 1) == false)
        #expect(!policy.needsFrame && policy.refused)
        policy.holdPremultiplied(true)
        #expect(policy.finishFrame(wanted: false, premultiplied: false, fixedAlpha: false, handed: 2) == true)
        #expect(policy.takeAlpha() == true)
    }

    @Test func restingWindowWakesOnceToRestoreOpacity() {
        var policy = WindowsVideoLayerAlpha()
        #expect(policy.finishFrame(wanted: false, premultiplied: true, fixedAlpha: false, handed: 1) == false)
        #expect(policy.opaqueDeadline == 3)
        #expect(policy.opaqueDue(at: 2.99) == false)
        #expect(policy.opaqueDue(at: 3) == true)
        #expect(policy.needsFrame)
        #expect(policy.opaqueDue(at: 4) == false)
        #expect(policy.needsFrame)
        #expect(policy.finishFrame(wanted: false, premultiplied: true, fixedAlpha: false, handed: 5) == true)
        #expect(policy.takeAlpha() == false)
        #expect(!policy.needsFrame)
        policy.failed(premultiplied: false)
        #expect(policy.finishFrame(wanted: false, premultiplied: true, fixedAlpha: false, handed: 6) == false)
        #expect(policy.opaqueDeadline == 8)
    }

    @Test func noIdleWakeWhileHeldTransparentCoveredOrActivelyLayering() {
        for (wanted, fixed, held) in [(true, false, false), (false, true, false), (false, false, true)] {
            var policy = WindowsVideoLayerAlpha()
            policy.finishFrame(wanted: false, premultiplied: true, fixedAlpha: false, handed: 0)
            policy.holdPremultiplied(held)
            for at in [1.0, 3.0, 10.0] {
                #expect(policy.finishFrame(wanted: wanted, premultiplied: true, fixedAlpha: fixed, handed: at) == false)
                #expect(!policy.needsFrame && policy.opaqueDeadline == nil)
            }
        }
        var policy = WindowsVideoLayerAlpha()
        policy.finishFrame(wanted: false, premultiplied: true, fixedAlpha: false, handed: 0)
        policy.release()
        #expect(!policy.opaqueDue(at: 8) && policy.opaqueDeadline == nil)
        #expect(policy.finishFrame(wanted: false, premultiplied: true, fixedAlpha: false, handed: 9) == true)
        policy.holdPremultiplied(true)
        #expect(policy.takeAlpha() == nil)
    }

    @Test func duplicateKeysAreDetectedBeforeTheFirstPlacement() {
        let clip = NativeSurface()
        let a = SurfaceDraw(surface: clip, rect: SIMD4(0, 0, 24, 24))
        let b = SurfaceDraw(surface: clip.filtered(.nearest), rect: SIMD4(30, 0, 24, 24))
        let c = SurfaceDraw(surface: NativeSurface(), rect: SIMD4(60, 0, 24, 24))
        #expect(WindowsVideoLayerGeometry.duplicatedSurfaces([a, c]).isEmpty)
        #expect(WindowsVideoLayerGeometry.duplicatedSurfaces([b, c, a]) == [clip.key])
        #expect(WindowsVideoLayerGeometry.duplicatedSurfaces([a, c, b]) == [clip.key])
    }

    @Test func isolateOnlyClipsInOffscreenPassesEvenOutOfOrder() {
        let bounds = SIMD4<Float>(0, 0, 40, 40)
        let start = RenderInstance.beginLayer(bounds: bounds, clip: bounds)
        let turned = start.turned(angle: 0.4, pivot: [20, 20])
        let transparent = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(opacity: 0.3))
        let clipped = RenderInstance.beginLayer(bounds: bounds, clip: [0.5, 0, 40, 40])
        let draws = [5, 1, 2, 3, 4, 0].map { i in
            SurfaceDraw(surface: NativeSurface(), beforeInstance: UInt32(i), rect: bounds)
        }
        for isolated in [turned, transparent, clipped] {
            let frame = RenderFrame(width: 40, height: 40,
                                    instances: [start, isolated, start, .endLayer(), .endLayer(), .endLayer()],
                                    surfaces: draws)
            #expect(WindowsVideoLayerGeometry.isolatedSurfaces(frame) == [false, false, true, true, true, false])
        }
    }

    @Test func underlayAllowsRoundingAndCaptionsButTracksFractionalMovement() throws {
        let bytes = try ByteFrame(width: 2, height: 2, format: .nv12Video, color: .bt709,
                                  planes: [Data(repeating: 128, count: 4), Data(repeating: 128, count: 2)])
        let picture = NativeSurfaceVideoFrame(id: 1, size: (2, 2), format: .nv12Video, color: .bt709,
                                              orient: .up, source: .bytes(bytes))
        let draw = SurfaceDraw(surface: NativeSurface(), rect: [5.3, 3.9, 32, 32], radii: [6, 6, 0, 0], opacity: 0.5)
        let caption = RenderInstance(rect: [10, 26, 22, 6])
        var frame = RenderFrame(width: 48, height: 48, instances: [caption], surfaces: [draw])
        let first = try #require(WindowsVideoLayerGeometry.underlay(frame, index: 0, picture: picture))
        #expect(first.x == 5 && first.y == 4 && first.width == 32 && first.height == 32)
        #expect(WindowsVideoLayerGeometry.destination(frame, index: 0, picture: picture) == nil)
        let last = WindowsVideoLayerGeometry.Place(draw, picture: picture)
        frame.surfaces[0].rect.x += 0.1
        #expect(WindowsVideoLayerGeometry.underlay(frame, index: 0, picture: picture) == first)
        #expect(WindowsVideoLayerGeometry.Place(frame.surfaces[0], picture: picture) != last)
        frame.surfaces[0].surface = draw.surface.filtered(.nearest)
        #expect(WindowsVideoLayerGeometry.underlay(frame, index: 0, picture: picture) == nil)
    }
}
