import Testing
@testable import Rune

@Suite("Native drawable dimensions")
struct WindowDrawableExtentTests {
    @Test func compositingForRequestedTransparencyAndRoundedFrames() {
        for supported: SurfaceCompositeAlphaMode? in [.preMultiplied, .postMultiplied, .inherit, .opaque, nil] {
            for frame in [true, false] {
                let translucent = SurfaceCompositeAlphaMode.window(transparent: true, clientFrame: frame,
                                                                   supported: supported)
                #expect(translucent == (supported ?? .opaque))
                let opaque = SurfaceCompositeAlphaMode.window(transparent: false, clientFrame: frame,
                                                              supported: supported)
                #expect(opaque == (frame && supported == .preMultiplied ? .preMultiplied : .opaque))
            }
        }
    }

    @Test func clampingKeepsBothCoordinatesFromTheLastPresentation() {
        let previous: (UInt32, UInt32) = (1156, 777)
        let limit: UInt32 = 16_384
        func size(_ w: UInt32, _ h: UInt32) -> WindowDrawableExtent {
            WindowDrawableExtent(logical: .zero, scale: 2, measured: (w, h),
                                 current: previous, maxDim: limit)
        }
        #expect(size(1172, 777).logical == Vec2(586, 388.5))
        #expect(size(limit, limit).logical == Vec2(8192, 8192))
        for (width, height) in [(1156, 65527), (1156, UInt32.max - 8), (65527, 777),
                                (limit + 1, 700), (500, 0), (0, 0)] as [(UInt32, UInt32)] {
            let target = size(width, height)
            #expect(target.pixels.0 == previous.0)
            #expect(target.pixels.1 == previous.1)
            #expect(target.logical == Vec2(578, 388.5))
            #expect(target.occluded == (width == 0 || height == 0))
        }
        let attached = WindowDrawableExtent(logical: .zero, scale: 1,
            measured: (1156, 65527), current: (10_000, 600), maxDim: 8192)
        #expect(attached.logical == Vec2(8192, 600))
        let first = WindowDrawableExtent(logical: Vec2(1156, 65527), scale: 1)
        #expect(first.logical == Vec2(1156, Float(limit)))
        #expect(WindowDrawableExtent(logical: .zero, scale: 1).logical == Vec2(1, 1))
    }

    @Test func deviceAttachmentUsesThePresentedPairAndPreservesFractionalCoordinates() {
        var surface = WindowSurfaceGeneration()
        let initial = WindowDrawableExtent(logical: Vec2(314.125, 221.25), scale: 1.5)
        #expect(initial.logical == Vec2(314.125, 221.25))
        let serial = surface.stage(width: Int(initial.pixels.0), height: Int(initial.pixels.1), srgb: false)
        #expect(surface.drawableSize == nil)
        let accepted = surface.presented()
        #expect(accepted)
        _ = surface.stage(width: 400, height: 300, srgb: false)
        let refused = WindowDrawableExtent(logical: .zero, scale: initial.scale, current: surface.drawableSize)
        #expect(refused.occluded)
        #expect(refused.pixels.0 == initial.pixels.0)
        #expect(refused.pixels.1 == initial.pixels.1)
        surface.failed()
        #expect(surface.generation == serial)
        surface.invalidate()
        #expect(surface.drawableSize == nil)
        #expect(surface.stage(width: Int(initial.pixels.0), height: Int(initial.pixels.1), srgb: false) > serial)
    }

    @MainActor @Test func clientResizeSurvivesWrappedAndZeroExtentsAndAPixelScaleChange() {
        let runtime = Runtime(state: 0, viewport: Vec2(800, 600)) { _, _ in el() }
        var dpi: UInt32 = 96
        func send(_ msg: Win32Message) {
            _ = Win32MessageTranslator.dispatch(msg, to: runtime, dpi: &dpi, at: 0)
        }
        send(.size(width: 1024, height: 768))
        #expect(runtime.windowViewport() == Vec2(1024, 768))
        send(.size(width: 900, height: 65527))
        send(.size(width: 0, height: 0))
        #expect(runtime.windowViewport() == Vec2(1024, 768))
        send(.dpiChanged(dpi: 192, suggestedWidth: 65527, suggestedHeight: 1600))
        #expect(runtime.windowViewport() == Vec2(512, 384))
        #expect(runtime.windowScale() == 2)
        send(.size(width: 1600, height: 900))
        #expect(runtime.windowViewport() == Vec2(800, 450))
    }
}
