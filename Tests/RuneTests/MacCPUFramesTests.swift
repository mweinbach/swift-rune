#if os(macOS) || os(Linux)
import Foundation
import Testing
@testable import Rune
#if os(macOS)
import AppKit
import QuartzCore
import CoreGraphics
#endif

@Suite("macOS retained CPU window frames")
@MainActor
struct MacCPUFramesTests {
    final class Sink: MacCPUFrameSink {
        var scales: [Double] = []
        var anchors: [ResizeAnchor] = []
        var uploads: [MacCPUUpload] = []
        var releases = 0
        var succeeds = true
        func setScale(_ value: Double) { scales.append(value) }
        func setAnchor(_ anchor: ResizeAnchor) { anchors.append(anchor) }
        func present(_ frame: MacCPUUpload) -> Bool {
            if succeeds { uploads.append(frame) }
            return succeeds
        }
        func teardown() { releases += 1 }
    }

    @Test func validatesBoundedBGRAStorageScaleAndTiming() {
        #expect(MacCPUFrameLayout.bitmapInfo(alpha: true) == 0x2002)
        #expect(MacCPUFrameLayout.bitmapInfo(alpha: false) == 0x2006)
        #expect(MacCPUFrameLayout.frameLength(width: 0, height: 3) == 0)
        #expect(MacCPUFrameLayout.frameLength(width: 8192, height: 8192) == 256 * 1024 * 1024)
        #expect(MacCPUFrameLayout.frameLength(width: 8193, height: 8192) == nil)
        #expect(MacCPUFrameLayout.frameLength(width: .max, height: .max) == nil)
        #expect(MacCPUFrameLayout.frameLength(width: .max / 4, height: .max) == nil)
        for value in [0.0, -1, .nan, .infinity, -.infinity] {
            #expect(MacCPUFrameLayout.validScale(value) == nil)
        }
        #expect(MacCPUFrameLayout.validScale(2.625) == 2.625)
        #expect(CpuFirst.monitorFrameInterval(refreshMilliHz: nil) == 1.0 / 60)
        #expect(CpuFirst.monitorFrameInterval(refreshMilliHz: 0) == 1.0 / 24)
        #expect(CpuFirst.monitorFrameInterval(refreshMilliHz: 144_000) == 1.0 / 144)
        #expect(CpuFirst.monitorFrameInterval(refreshMilliHz: .max) == 1.0 / 480)
        for hidden in [true, false] {
            for idle in [true, false] {
                for trace in [true, false] {
                    let next = MacCPUPacing.next(hidden: hidden, idle: idle, traceFrames: trace)
                    #expect(next == (hidden || (idle && !trace) ? .idle : .backoff))
                }
            }
        }
    }

    @Test func retainsUploadsAcrossDamageAndResizeThenTearsDownOnce() throws {
        let sink = Sink()
        do {
            let frames = MacCPUFrames(sink: sink, alpha: false, scale: 2, anchor: .topLeft)
            #expect(!frames.alpha && frames.last == nil)
            #expect(frames.begin(width: 4, height: 2) == false)
            #expect(frames.target.stride == 16 && frames.target.pixels.count == 32)
            frames.target.pixels = [UInt8](repeating: 0x5a, count: 32)
            #expect(frames.present(nil))
            let first = try #require(sink.uploads.first)
            #expect(first.scale == 2 && !first.alpha && first.bitmapInfo == 0x2006)
            #expect(first.target.pixels == frames.last?.pixels)
            #expect(frames.begin(width: 4, height: 2) == true)
            #expect(!frames.present([]))
            #expect(!frames.present([[10, 10, 20, 20]]))
            #expect(sink.uploads.count == 1)
            frames.target.pixels[0..<4] = [0x10, 0x20, 0x30, 0xff]
            #expect(frames.present([[0, 0, 1, 1]]))
            #expect(sink.uploads.count == 2)
            #expect(sink.uploads[0].target.pixels[0] == 0x5a)
            #expect(sink.uploads[1].target.pixels[0] == 0x10)
            #expect(frames.begin(width: 6, height: 3) == false)
            #expect(frames.target.stride == 24 && frames.target.pixels.count == 72)
            frames.target.pixels = [UInt8](repeating: 0xab, count: 72)
            #expect(frames.present(nil))
            #expect(frames.begin(width: 16384, height: 16384) == nil)
            #expect(frames.last?.pixels == [UInt8](repeating: 0xab, count: 72))
            frames.forget()
            #expect(frames.begin(width: 6, height: 3) == false)
            #expect(frames.begin(width: 0, height: 0) == false)
            #expect(frames.target.stride == 4 && frames.target.pixels.count == 4)
            #expect(sink.releases == 0)
        }
        #expect(sink.releases == 1)
    }

    @Test func synchronizesScaleAnchorAndTransparencyOnlyOnChanges() {
        let sink = Sink()
        let frames = MacCPUFrames(sink: sink, alpha: true, scale: .nan, anchor: .topLeft)
        for scale in [1.0, 0, -2, .nan, .infinity, 2, 2, 1.5] { frames.setScale(scale) }
        for anchor: ResizeAnchor in [.topLeft, .center, .center, .bottomRight] { frames.setAnchor(anchor) }
        #expect(sink.scales == [2.0, 1.5])
        #expect(sink.anchors == [.center, .bottomRight])
        #expect(frames.begin(width: 1, height: 1) == false)
        #expect(frames.present(nil))
        #expect(sink.uploads.first?.bitmapInfo == 0x2002)
        frames.setAlpha(false)
        #expect(frames.last == nil)
        sink.succeeds = false
        #expect(!frames.present(nil))
        #expect(frames.begin(width: 1, height: 1) == false)
        frames.close()
        frames.close()
        #expect(sink.releases == 1)
        #expect(frames.begin(width: 1, height: 1) == nil)
    }

    @Test func cpuPaintResizeBlurFallbackAndUnsupportedScenes() throws {
        let sink = Sink()
        let frames = MacCPUFrames(sink: sink, alpha: false, scale: 2, anchor: .topLeft)
        let window = MacCPUWindow(frames: frames, threads: 1)
        let bounds = SIMD4<Float>(0, 0, 16, 16)
        let box = RenderInstance(rect: bounds, fill: SIMD4(1, 0, 0, 1), params: SIMD4(0, KIND_RECT, 0, 1), clip: NO_CLIP)
        var input = RenderFrame(width: 16, height: 16, srgbBlend: true, instances: [box])
        func paint() throws -> Bool {
            try window.paint(input, smoothing: .classic, compositor: false, atlasResets: 0, force: false)
        }
        #expect(try paint())
        #expect(window.damage == [SIMD4(0, 0, 16, 16)])
        #expect(window.present())
        #expect(Array(sink.uploads[0].target.pixels.prefix(4)) == [0, 0, 255, 255])
        #expect(try paint())
        #expect(window.damage?.isEmpty == true && !window.present())
        let layer = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP, spec: .init(blur: 6))
        input = RenderFrame(width: 32, height: 24, srgbBlend: true, instances: [layer, box, .endLayer()])
        #expect(try paint())
        #expect(window.degraded && window.lastBlocker == .filteredLayer)
        #expect(window.present())
        #expect(sink.uploads.last?.target.width == 32)
        input.instances[1].params.y = 200
        #expect(try !paint())
        #expect(window.lastBlocker == .unknownKind(200))
        #expect(!window.present())
        #expect(sink.uploads.count == 2)
    }

    #if os(macOS)
    @Test func typedAppHostPresentsWithoutCreatingAMetalLayer() throws {
        _ = NSApplication.shared
        let runtime = Runtime(state: false, viewport: Vec2(40, 24)) { changed, cx in
            el().sizeFull().bg(cx.rendererKind() == .cpu && changed ? .white : .black)
        }
        let view = RuneMetalHostView(frame: NSRect(x: 0, y: 0, width: 40, height: 24),
                                     runtime: runtime, renderer: nil, timeScale: 1, respectSystemAppearance: false)
        defer { view.stopTimer() }
        #expect(runtime.rendererKind() == .cpu)
        let root = try #require(view.layer)
        #expect(!(root is CAMetalLayer))
        let imageLayer = try #require(root.sublayers?.first)
        view.requestRender()
        let first = try #require(imageLayer.contents)
        #expect(view.didFireReady)
        runtime.update(at: 0.1) { state, _ in state = true }
        view.requestRender()
        let second = try #require(imageLayer.contents)
        #expect((first as AnyObject) !== (second as AnyObject))
        view.updateResizeAnchor(.bottomRight)
        #expect(imageLayer.contentsGravity == MacOSMetalLayerSurface.contentsGravity(
            for: .bottomRight, geometryFlipped: root.isGeometryFlipped))
    }

    @Test func coreAnimationUsesAnIndependentImageLayerWithoutMetal() throws {
        for alpha in [true, false] {
            let root = CALayer()
            root.bounds = CGRect(x: 0, y: 0, width: 4, height: 3)
            let sink = MacCPULayer(root: root, alpha: alpha, scale: 2, colorSpace: .srgb, anchor: .topLeft)
            let frames = MacCPUFrames(sink: sink, alpha: alpha, scale: 2, anchor: .topLeft)
            #expect(sink.layer.superlayer === root)
            #expect(sink.layer.isOpaque == !alpha)
            #expect(frames.begin(width: 8, height: 6) == false && frames.present(nil))
            let value = try #require(sink.layer.contents)
            let image = value as! CGImage
            #expect(image.width == 8 && image.height == 6 && image.bytesPerRow == 32)
            #expect(image.alphaInfo == (alpha ? .premultipliedFirst : .noneSkipFirst))
            #expect(image.bitmapInfo.contains(.byteOrder32Little))
            #expect(!image.shouldInterpolate)
            root.bounds = CGRect(x: 0, y: 0, width: 14, height: 16)
            frames.setScale(1)
            frames.setAnchor(.bottomRight)
            #expect(frames.begin(width: 14, height: 16) == false && frames.present(nil))
            #expect(sink.layer.frame == root.bounds)
            #expect(sink.layer.contentsScale == 1 && sink.layer.contentsGravity == .bottomRight)
            frames.close()
            #expect(sink.layer.contents == nil && sink.layer.superlayer == nil)
        }
    }
    #endif
}
#endif
