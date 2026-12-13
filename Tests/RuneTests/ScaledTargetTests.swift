import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Scaled draws into caller-owned textures", .serialized)
struct ScaledTargetTests {
    @Test func rebaseOnlyCompleteScopesAndTheirFilterRecords() throws {
        let marker = RenderInstance(params: SIMD4(0, KIND_LAYER, 0, 0))
        let end = RenderInstance(params: SIMD4(0, KIND_LAYER_END, 0, 0))
        let content = RenderInstance(rect: SIMD4(1, 2, 3, 4), params: SIMD4(0, KIND_RECT, 0, 1))
        var frame = RenderFrame(width: 8, height: 9, srgbBlend: false,
                                instances: [content, marker, content, end, marker, content, end],
                                marks: [11, 12, 13, 14, 15, 16, 17])
        frame.filters.layerMasks = [1, 4].map {
            LayerMaskDraw(layerInstance: $0, boxRect: SIMD4(0, 0, 8, 9), angle: 0, stops: [(0, 0), (1, 1)])
        }
        let paint = ScaledPaint(frame: frame, scale: 2)
        for bad: Range<UInt32> in [0..<3, 2..<4, 3..<6, 5..<5, 6..<7, 0..<8] {
            #expect(throws: SubtreeCaptureError.self) { try paint.prepareScaled(range: bad) }
        }
        let output = try paint.prepareScaled(range: 4..<7, load: .clear(SIMD4(0, 1, 0, 1)))
        #expect(output.instances == [marker, content, end])
        #expect(output.marks == [15, 16, 17])
        #expect(output.filters.layerMasks.map(\.layerInstance) == [0])
        #expect(output.clearColor == SIMD4(0, 1, 0, 1))
        #expect(paint.frame.instances == frame.instances)
        #expect(paint.frame.filters == frame.filters)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    private final class Secondary: Compositor {
        typealias State = Int
        let texture: GpuFrameTexture
        var secondary: (UInt32, UInt32)?
        var scaledMarks: [UInt32] = []
        var windowMarks: [UInt32] = []
        var error: (any Error)?

        init(_ texture: GpuFrameTexture) { self.texture = texture }

        func render(frame: CompositorFrame<Int>) {
            do {
                #if canImport(Metal)
                let target = texture.metalTexture
                #else
                let current = try #require(frame.openGL)
                let target = OpenGLCompositorTarget(framebuffer: texture.glFramebuffer,
                                                    pixelSize: (texture.width, texture.height),
                                                    resolve: current.resolve)
                #endif
                secondary = try frame.drawUIAtScale(3, into: target)
                let paint = try frame.paintAtScale(3).get()
                let slot = try #require(paint.effectSlot(mark: 12345))
                try frame.drawScaledRange(paint, into: target, load: .load, range: slot.index..<(slot.index + 1)) { pass in
                    #expect(slot.index > 0)
                    #expect(pass.site.index == 0)
                    #expect(pass.site.instanceIndex == slot.index)
                    self.scaledMarks.append(pass.site.mark)
                    #expect(throws: CompositorError.recursiveUIDraw) {
                        try frame.drawScaledRange(paint, into: target)
                    }
                }
                #expect(frame.uiDrawCount == 0)
                try frame.drawUI(withEffects: { self.windowMarks.append($0.site.mark) })
            } catch { self.error = error }
        }
    }

    @Test func secondaryAndLivePassOnTheSameDeviceStayIndependent() throws {
        guard let gpu = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(gpu)
        let texture = try device.makeTexture(width: 72, height: 36, format: .rgba8Unorm,
                                              usage: [.renderAttachment, .copySrc])
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(24, 12), pixelScale: 1) { _, _ in
            el().sizeFull().bg(Color(r: 1, g: 0, b: 0))
                .child(el().absolute(x: 2, y: 2).size(5, 5).effect(12345))
                .child(el().absolute(x: 10, y: 2).size(10, 5).bg(Color(r: 0, g: 1, b: 0)))
        }
        let frame = runtime.renderFrame(at: 0)
        let compositor = Secondary(texture)
        let (pixels, draws) = try gpu.renderOffscreen(frame, compositor: AnyCompositor(compositor),
                                                      runtime: runtime, at: 0, dt: 0)
        if let error = compositor.error { throw error }
        #expect(compositor.secondary?.0 == 72 && compositor.secondary?.1 == 36)
        #expect(compositor.scaledMarks == [12345])
        #expect(compositor.windowMarks == [12345])
        #expect(draws == 1 && runtime.pixelScale == 1)
        #expect(pixels.pixel(x: 4, y: 4) == SIMD4(255, 0, 0, 255))
        #expect(pixels.pixel(x: 10, y: 3) == SIMD4(0, 255, 0, 255))
        let scaled = try texture.readRaw()
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let offset = (72 * y + x) * 4
            return Array(scaled[offset..<(offset + 4)])
        }
        #expect(pixel(10, 3) == [255, 0, 0, 255])
        #expect(pixel(48, 13) == [0, 255, 0, 255])
        #expect(pixel(48, 28) == [255, 0, 0, 255])
    }

    @Test func loadPreservesCallerPixelsAndASecondClearCannotReusePriorDamage() throws {
        guard let gpu = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(gpu)
        let texture = try device.makeTexture(width: 16, height: 8, format: .rgba8Unorm,
                                              usage: [.renderAttachment, .copySrc, .copyDst])
        let scene = Runtime<Void>(state: (), viewport: Vec2(8, 4), pixelScale: 1) { _, _ in
            el().sizeFull().child(el().absolute(x: 0, y: 0).size(4, 4).bg(.white))
        }
        _ = scene.renderFrame(at: 0)
        let paint = try scene.paintAtScale(2).get()
        let blue: [UInt8] = [0, 0, 255, 255]
        let command = try GpuFrameCommands(texture)
        try command.upload(Array(repeating: blue, count: 128).flatMap { $0 }, into: texture)
        try command.commit()
        try command.complete(wait: true)
        try gpu.drawScaledTargetRangeWith(paint, into: texture, load: .load)
        let first = try texture.readRaw()
        #expect(Array(first.prefix(4)) == [255, 255, 255, 255])
        #expect(Array(first.suffix(4)) == blue)
        try gpu.drawScaledTargetRangeWith(paint, into: texture, load: .clear(SIMD4(1, 0, 0, 1)))
        let second = try texture.readRaw()
        #expect(Array(second.prefix(4)) == [255, 255, 255, 255])
        #expect(Array(second.suffix(4)) == [255, 0, 0, 255])
        let small = try device.makeTexture(width: 8, height: 4, format: .rgba8Unorm)
        #expect(throws: SubtreeCaptureError.self) { try gpu.drawScaledTargetRangeWith(paint, into: small) }
        let readonly = try device.makeTexture(width: 16, height: 8, format: .rgba8Unorm, usage: [.copySrc])
        #expect(throws: SubtreeCaptureError.self) { try gpu.drawScaledTargetRangeWith(paint, into: readonly) }
    }
    #endif
}
