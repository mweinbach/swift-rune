// SPDX-License-Identifier: MIT
import RuneRef
import Testing
@testable import Rune

@Suite("Win32 CPU layered overlay")
struct LayeredOverlayTests {
    private typealias Update = Win32LayeredOverlay.LayeredUpdate
    private let at: (Int32, Int32) = (-1040, 85)
    private var scene: CpuBootScene {
        let fill = RenderInstance(rect: [0,0,16,16], fill: [1,0,0,1], params: [0,KIND_RECT,0,1])
        return CpuBootScene(instances: [fill], size: (128, 64), clear: .zero)
    }

    @Test func boundedDimensionsAndInputKeepTransparentPixelsPassThrough() {
        typealias Overlay = Win32LayeredOverlay
        let huge = Overlay.boundedLayeredSize(logical: (100_000, 100_000), scale: 2)
        #expect(huge.0 <= Overlay.maxLayeredDim && huge.1 <= Overlay.maxLayeredDim)
        #expect(Int(huge.0) * Int(huge.1) * 4 <= Overlay.maxLayeredBytes)
        let small = Overlay.boundedLayeredSize(logical: (.nan, -5), scale: 0)
        #expect(small.0 == 1 && small.1 == 1)
        #expect(Overlay.shouldShrinkSurface(allocated: (3840,2160), wanted: (320,220)))
        #expect(!Overlay.shouldShrinkSurface(allocated: (1000,1000), wanted: (500,500)))
        #expect(Overlay.shouldShrinkSurface(allocated: (.max,.max), wanted: (10,10)))
        #expect(!Overlay.shouldShrinkSurface(allocated: (10,10), wanted: (.max,.max)))
        let regions: [[Float]] = [[10, 10, 110, 50]]
        #expect(Overlay.layeredHitTest(pixelAlpha: 0, fading: false, captured: true, mode: .regions,
                                       regions: regions, point: (20,20)) == .transparentPixel)
        #expect(Overlay.layeredHitTest(pixelAlpha: 1, fading: false, captured: false, mode: .regions,
                                       regions: regions, point: (20,20)) == .client)
        #expect(Overlay.layeredHitTest(pixelAlpha: 1, fading: true, captured: true, mode: .regions,
                                       regions: regions, point: (20,20)) == .passThrough)
    }

    @Test func windowsOnlyWithExplicitCPUAndNoCompositorOrEarlierFailure() {
        let spec = OverlaySpec(name: "layered", size: Vec2(64, 32), makeState: { 0 }) { _, _ in
            el().sizeFull()
        }
        #expect(spec.options.renderer == .gpu)
        #expect(spec.renderer(.cpu).options.renderer == .cpu)
        #expect(spec.options.renderer == .gpu)
        #expect(OverlayBackendChoice.select(windows: true, requested: .gpu, hasCompositor: false) == .gpu)
        #expect(OverlayBackendChoice.select(windows: false, requested: .cpu,
                                            hasCompositor: false) == .gpuPlatformUnsupported)
        #expect(OverlayBackendChoice.select(windows: true, requested: .cpu,
                                            hasCompositor: true) == .gpuCompositorOverride)
        #expect(OverlayBackendChoice.select(windows: true, requested: .cpu, hasCompositor: false,
                                            layeredFailed: true) == .gpuAfterLayeredFailure)
        let cpu = OverlayBackendChoice.select(windows: true, requested: .cpu, hasCompositor: false)
        #expect(cpu == .windowsCpuLayered)
        #expect(cpu.rendererKind == .cpu)
        #expect(OverlayBackendChoice.gpuAfterLayeredFailure.rendererKind == .gpu)
    }

    @Test func initialUploadThenSteadyPaintDamageAndExplicitConfirmation() {
        let engine = LayeredOverlayPainter(threads: 1)
        var calls = [Update]()
        let present: LayeredOverlayPainter.Present = { update, pixels in
            calls.append(update)
            if calls.count == 1 {
                #expect(pixels?.stride == 512)
                #expect(pixels.map { Array($0.pixels.prefix(4)) } == [0, 0, 255, 255])
                #expect(pixels?.pixels.last == 0)
            }
            return true
        }
        #expect(engine.paint(scene, origin: at, alpha: 255, present: present)
                    == .presented(degraded: nil, newlyLogged: false))
        #expect(calls == [Update(dst: at, size: (128,64), blend: .perPixel(alpha: 255))])
        #expect(engine.paint(scene, origin: at, alpha: 255, present: present) == .unchanged(degraded: nil))
        #expect(calls.count == 1)
        var changed = scene
        changed.instances[0].fill = [0,1,0,1]
        _ = engine.paint(changed, origin: at, alpha: 255, present: present)
        #expect(calls.count == 2)
        #expect(calls.last?.dirty == [0, 0, Int32(CpuBootBin.tileW), Int32(CpuBootBin.tileH)])
        _ = engine.paint(changed, origin: at, alpha: 255, force: true, present: present)
        #expect(calls.count == 3 && calls.last?.dirty == nil)
        #expect(engine.hasPresented)
    }

    @Test func fadeUsesStoredPixelsAndHideReleasesTheSurface() {
        let engine = LayeredOverlayPainter(threads: 1)
        var calls = [Update]()
        var hasBuffer = [Bool]()
        let present: LayeredOverlayPainter.Present = { update, pixels in
            calls.append(update)
            hasBuffer.append(pixels != nil)
            return true
        }
        #expect(engine.fade(origin: at, alpha: 90, present: present))
        #expect(calls.isEmpty)
        _ = engine.paint(scene, origin: at, alpha: 255, present: present)
        #expect(engine.fade(origin: (7,8), alpha: 90, present: present))
        #expect(engine.fade(origin: (7,8), alpha: 90, present: present))
        #expect(engine.lastAlpha == 90)
        #expect(calls.last == Update(dst: (7,8), size: (128,64), blend: .perPixel(alpha: 90)))
        var resized = scene
        resized.size = (96,48)
        _ = engine.paint(resized, origin: at, alpha: 90, present: present)
        #expect(calls.last == Update(dst: at, size: (96,48), blend: .perPixel(alpha: 90)))
        engine.hide()
        #expect(engine.target.pixels.isEmpty && engine.lastAlpha == 255)
        #expect(engine.fade(origin: at, alpha: 99, present: present))
        _ = engine.paint(resized, origin: at, alpha: 255, present: present)
        #expect(hasBuffer == [true, false, true, true])
        #expect(calls.last?.dirty == nil)
    }

    @Test func nativeUpdateFailureDistinguishesInitialFallbackFromRetry() {
        let engine = LayeredOverlayPainter(threads: 1)
        #expect(engine.paint(scene, origin: at, alpha: 255) { _,_ in false } == .failed(initial: true))
        #expect(!engine.hasPresented)
        #expect(engine.paint(scene, origin: at, alpha: 255) { update,_ in update.dirty == nil }
                == .presented(degraded: nil, newlyLogged: false))
        #expect(engine.paint(scene, origin: at, alpha: 128) { _,_ in false } == .failed(initial: false))
        #expect(engine.lastAlpha == 255)
        #expect(engine.paint(scene, origin: at, alpha: 255) { update,_ in update.dirty == nil }
                == .presented(degraded: nil, newlyLogged: false))
    }

    @Test func degradedSceneRemainsLiveAndMissingOutlinesHoldTheLastImage() {
        let engine = LayeredOverlayPainter(threads: 1)
        var blocked = scene
        blocked.smoothing = .slug
        var calls = 0
        let present: LayeredOverlayPainter.Present = { _,_ in calls += 1; return true }
        #expect(engine.paint(blocked, origin: at, alpha: 255, present: present)
                == .firstFrameUnavailable(.slugText))
        var degraded = scene
        degraded.nativeSurfaces = true
        #expect(engine.paint(degraded, origin: at, alpha: 255, present: present)
                == .presented(degraded: .nativeSurfaces, newlyLogged: true))
        #expect(engine.surfaceDescription.contains("degraded"))
        let pixels = engine.target.pixels
        #expect(engine.paint(blocked, origin: at, alpha: 255, present: present)
                == .heldPreviousFrame(reason: .slugText, newlyLogged: true))
        #expect(engine.paint(blocked, origin: at, alpha: 255, present: present)
                == .heldPreviousFrame(reason: .slugText, newlyLogged: false))
        #expect(calls == 1 && engine.target.pixels == pixels)
        _ = engine.paint(scene, origin: at, alpha: 255, present: present)
        #expect(engine.activeDegraded == nil)
        #expect(engine.surfaceDescription.contains("ULW_ALPHA"))
        #expect(engine.paint(degraded, origin: at, alpha: 255, force: true, present: present)
                == .presented(degraded: .nativeSurfaces, newlyLogged: false))
    }
}
