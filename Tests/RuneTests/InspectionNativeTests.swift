#if os(Linux) || os(Windows) || os(macOS)
import Foundation
import Testing
@testable import Rune

@Suite("Native inspector host")
struct InspectionNativeTests {
    private final class Marker: Compositor {
        typealias State = Int
        var frames: [(time: Float, width: Int, height: Int)] = []
        var marks: [UInt32] = []
        var failure: (any Error)?
        func render(frame: CompositorFrame<Int>) {
            frames.append((frame.dt, frame.pixelSize.width, frame.pixelSize.height))
            do { try frame.drawUI(withEffects: { self.marks.append($0.site.mark) }) }
            catch { failure = error }
        }
    }

    @Test func referenceSurfaceDeliversApplicationAndInspectionCapturesFromOneFrame() throws {
        let runtime = Runtime(state: [Int](), viewport: Vec2(24, 12), pixelScale: 1) { _, _ in
            el().size(24, 12).bg(Color(r: 0, g: 1, b: 0, a: 1))
        }
        let surface = InspectionSurface(runtime)
        runtime.update { _, tx in
            tx.captureFrame { (state: inout [Int], result, _) in
                if case .success(let frame) = result { state.append(Int(frame.width)) }
            }
        }
        let raw = ReceivedPixels()
        runtime.captureRawFrame(SIMD4(1, 2, 8, 6)) { result in raw.set(result) }
        let painted = try surface.draw(at: 0, dt: 0, readback: true)
        let frame = try #require(painted)
        #expect(Array(frame.rgba.prefix(4)) == [0, 255, 0, 255])
        let region = try #require(raw.get()).get()
        #expect(region.width == 8 && region.height == 6)
        #expect(runtime.hasCaptureAnswers)
        _ = try surface.draw(at: 0, dt: 0, readback: false)
        #expect(!runtime.hasCaptureAnswers && runtime.state == [24])
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test func compositedGPUCaptureResizesAndAdvancesOncePerTick() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(32, 20), pixelScale: 1) { _, _ in
            el().size(32, 20).bg(Color(r: 1, g: 0, b: 0, a: 1))
                .child(el().size(6, 4).effect(71_000))
        }
        let marker = Marker()
        var created = 0
        let surface = InspectionSurface(runtime, compositor: AnyCompositor(marker), acquire: {
            created += 1
            return try OffscreenGPURenderer()
        })
        _ = try surface.draw(at: 0, dt: 0, readback: false)
        runtime.setViewport(Vec2(64, 24), pixelScale: 1)
        runtime.srgbBlend = !runtime.srgbBlend
        let raw = ReceivedPixels()
        runtime.captureRawFrame(nil) { result in raw.set(result) }
        let painted = try surface.draw(at: 0.125, dt: 0.125, readback: true)
        let frame = try #require(painted)
        if let failure = marker.failure { throw failure }
        #expect(created == 1)
        #expect(marker.frames.map(\.time) == [0, 0.125])
        #expect(marker.frames.map(\.width) == [32, 64])
        #expect(marker.frames.map(\.height) == [20, 24])
        #expect(marker.marks == [71_000, 71_000])
        let capture = try #require(raw.get()).get()
        #expect(capture.width == 64 && capture.height == 24 && capture.rgba == frame.rgba)
    }
    #endif

    @Test func frameClockPausesAcrossNativeInputCallbacksAndResumesWithoutWallJump() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(120, 80)) { _, _ in el() }
        _ = runtime.frame(at: 1.5)
        let window = InspectionWindow(key: "clock", target: runtime, inputDenied: false, headless: false)
        #expect(window.nativeTime(1.6, at: 12, scale: 2) == 1.6)
        window.clock.set(.virtual)
        try window.clock.queue(0.25)
        #expect(window.nativeTime(2, at: 13, scale: 2) == 1.5)
        #expect(window.clock.pending == 0.25)
        let next = window.nativeTime(2.25, at: 13.125, scale: 2, frame: true)
        #expect(next == 1.75)
        _ = runtime.frame(at: next)
        window.presented(at: 13.125)
        #expect(window.nativeTime(150, at: 100, scale: 2, frame: true) == 1.75)
        window.clock.set(.wall)
        window.nativeAnchor = (110, 1.75)
        #expect(window.nativeTime(200, at: 110.5, scale: 2) == 2.75)
    }

    @Test func hiddenWindowAnswersSnapshotUsingIsolatedFrameAndRestoresHostedQueue() throws {
        let runtime = Runtime(state: false, viewport: Vec2(32, 16), pixelScale: 1) { _, _ in
            el().size(32, 16).bg(Color(r: 1, g: 0, b: 0, a: 1))
        }
        _ = runtime.frame(at: 0)
        runtime.setCaptureHosted(true)
        defer { runtime.setCaptureHosted(false) }
        let session = InspectionSession(headless: false)
        var redraws = 0
        let window = session.attachNative(key: "hidden", runtime: runtime, shared: nil, options: WindowOptions(),
                                          redraw: { redraws += 1 }, resize: { _ in }, foreground: {})
        window.occluded = true
        window.visible = false
        let pixels = ReceivedPixels()
        window.requestCapture(rect: nil) { result in pixels.set(result) }
        #expect(redraws == 1 && runtime.hasPendingFrameCaptures)
        session.poll(at: try #require(session.nextDeadline))
        #expect(window.frame == 1 && window.offscreen && !window.redraw)
        let received = try #require(pixels.get()).get()
        #expect(received.width == 32 && received.height == 16)
        #expect(Array(received.rgba.prefix(4)) == [255, 0, 0, 255])
        #expect(!runtime.hasPendingFrameCaptures)
        #expect(CaptureRegistry.withHost(runtime.runtimeId, create: false) { $0.hosted } == true)
        session.shutdown()
    }
}

private final class ReceivedPixels: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<FramePixels, CaptureError>?
    func set(_ result: Result<FramePixels, CaptureError>) { lock.withLock { stored = result } }
    func get() -> Result<FramePixels, CaptureError>? { lock.withLock { stored } }
}
#endif
