import Foundation
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Subtree filter lowering and GPU compositing", .serialized)
struct LayerFilterIntegrationTests {
    @Test("Mask, shutter and backdrop records refer to final marker indices")
    @MainActor
    func markers() throws {
        let runtime = Runtime(state: (), viewport: Vec2(100, 60), pixelScale: 2) { _, _ in
            el().size(100, 60)
                .child(el().key("layer").absolute(x: 10, y: 12).size(40, 20).bg(.white)
                    .maskLinear(.pi / 2, [(0, 0), (1, 1)])
                    .motionBlur(.affine(4, 0, 0.1, 0.2))
                    .backdropBlur(BackdropBlur(3).saturate(1.5)))
        }
        runtime.setSystemReducedTransparency(false)
        let f = runtime.renderFrame(at: 0)
        let mask = try #require(f.layerMasks.first)
        let blur = try #require(f.layerMotionBlurs.first)
        let backdrop = try #require(f.backdropFilters.first)
        #expect(mask.layerInstance < blur.layerInstance)
        #expect(mask.boxRect == SIMD4(20,24,80,40))
        #expect(blur.pivot == SIMD2(60,44))
        #expect(blur.offset == SIMD2(8,0))
        #expect(blur.linear == SIMD4(0.2,-0.1,0.1,0.2))
        #expect(backdrop.matrix == .saturate(1.5))
        for (index, tag, hash) in [(mask.layerInstance, layerMaskParam, mask.stateHash),
                                   (blur.layerInstance, layerMotionBlurParam, blur.stateHash)] {
            let marker = f.instances[Int(index)]
            #expect(marker.params.y == KIND_LAYER && marker.params.w == tag)
            #expect(unpackFloat4ToU64(marker.uv) == hash)
        }
        let b = f.instances[Int(backdrop.instance)]
        #expect(b.params.y == KIND_BACKDROP_BLUR && b.params.z == backdropFilterParam)
        #expect(unpackFloat4ToU64(b.uv) == backdrop.stateHash)
        runtime.reducedMotion = true
        runtime.setSystemReducedTransparency(true)
        let reduced = runtime.renderFrame(at: 1)
        #expect(reduced.layerMotionBlurs.isEmpty)
        #expect(reduced.backdropFilters.isEmpty)
        #expect(reduced.layerMasks.count == 1)
    }

    @Test("Uniform masks reduce to opacity and inherited filters compose from child outward")
    @MainActor
    func colorFilter() throws {
        let runtime = Runtime(state: (), viewport: Vec2(100, 80), pixelScale: 1) { _, _ in
            el().size(100,80).invert(1)
                .child(el().size(40,50).bg(.black).colorMatrix(.brightness(0.5))
                    .maskLinear(0, [(0,0.25),(1,0.25)]))
        }
        runtime.setSrgbBlend(true)
        let frame = runtime.renderFrame(at: 0)
        #expect(frame.layerMasks.isEmpty)
        let fill = try #require(frame.instances.first { $0.params.y == KIND_RECT && $0.rect.z == 40 })
        #expect(abs(fill.fill.w - 0.25) < 1e-6)
        #expect(abs(fill.fill.x - 0.25) < 1e-6)
        #expect(fill.border == .zero)
    }

    @Test("Progressive blur wraps child content and leaves the viewport fill sharp")
    @MainActor
    func scrollFade() throws {
        let fade = ScrollFade(width: 15).blur(2).withEnd(ScrollFade(width: 12).blur(4))
        #expect(fade.style.hasBlur)
        #expect(fade.style.edge(width: fade.width, end: true).0.blur == 4)
        #expect(ScrollFade(width: 10).blur(.nan).style.blur == 0)
        let runtime = Runtime(state: (), viewport: Vec2(120,120), pixelScale: 2) { _, _ in
            col().key("scroll").size(120,120).scroll().bg(.black)
                .scrollFade(fade).child(el().size(120,240).bg(.white))
        }
        runtime.setSystemReducedTransparency(false)
        let f = runtime.renderFrame(at: 0)
        let blur = try #require(f.layerScrollFadeBlurs.first)
        #expect(!blur.edges[1].isActive)
        #expect(blur.edges[3] == ScrollFadeBlurEdge(stripWidthPx: 24, sigmaEdgePx: 8))
        let i = Int(blur.layerInstance)
        #expect(f.instances[..<i].contains { $0.params.y == KIND_RECT })
        #expect(f.instances[i].params.w == layerScrollFadeBlurParam)
        #expect(f.instances[i].fade != .zero)
        #expect(f.instances[(i + 1)...].contains { $0.params.y == KIND_RECT && $0.fade == .zero })
        runtime.setSystemReducedTransparency(true)
        let reduced = runtime.renderFrame(at: 1)
        #expect(reduced.layerScrollFadeBlurs.isEmpty)
        #expect(reduced.instances.contains { $0.fade != .zero })
    }

    private func filteredFrame() throws -> RenderFrame {
        let r = SIMD4<Float>(4,4,16,16), moving = SIMD4<Float>(28,4,8,16)
        let mask = LayerMaskDraw(layerInstance: 0, boxRect: r, angle: .pi/2, stops: [(0,0),(1,1)])
        let motion = try #require(LayerMotionBlurDraw(layerInstance: 4, boxRect: moving, pivot: [32,12],
                                                     offset: [8,0], linear: .zero, maxRadius: 8, smoothShutter: false))
        var m = RenderInstance.beginLayer(bounds: r, clip: NO_CLIP)
        m.params.w = layerMaskParam
        m.uv = packU64ToFloat4(mask.stateHash)
        var b = RenderInstance.beginLayer(bounds: moving, clip: NO_CLIP)
        b.params.w = layerMotionBlurParam
        b.uv = packU64ToFloat4(motion.stateHash)
        let red = RenderInstance(rect: r, fill: [1,0,0,1])
        let blue = RenderInstance(rect: moving, fill: [0,0,1,1])
        var f = RenderFrame(width: 64, height: 32, srgbBlend: true,
                            instances: [m,red,red,.endLayer(),b,blue,.endLayer()])
        f.layerMasks = [mask]
        f.layerMotionBlurs = [motion]
        return f
    }

    @Test("The packet carries optional stop words and filter uniforms before atlas bytes")
    func scenePacket() throws {
        var frame = try filteredFrame()
        frame.fadeStops = SIMD2(300, 60201)
        let packet = try #require(try WebScenePacket(scene: frame, glyphUpdate: .none, imageUpdate: .none,
                                                    sequence: [3,4]))
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: packet.byteCount, alignment: 8)
        defer { bytes.deallocate() }
        packet.write(to: bytes.baseAddress!)
        func word(_ offset: Int) -> UInt32 { bytes.load(fromByteOffset: offset, as: UInt32.self) }
        let base = WebScenePacket.headerSize + frame.instances.count * 128
        #expect(word(12) == 1 | 32 | 256 | 512)
        #expect(word(base) == 3 && word(base + 4) == 4)
        #expect(word(base + 8) == 300 && word(base + 12) == 60201)
        #expect(word(base + 16) == 2)
        #expect(word(base + 20) == 0 && word(base + 24) == 4)
        #expect(word(base + 28) == Float(12).bitPattern)
        #expect(word(base + 188) == 4 && word(base + 192) == 6)
        #expect(packet.byteCount == base + 20 + 2 * 168)
    }

    @Test("The GPU applies a mask once and samples shutter fringes beyond the input rect")
    func nativeGPU() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let f = try renderer.renderOffscreen(filteredFrame())
        for (x, red) in [(4,8), (8,72), (12,135), (19,247)] {
            #expect(abs(Int(f.pixel(x: x, y: 9).x) - red) <= 2)
        }
        for (x, blue) in [(23,0),(24,16),(27,112),(30,207),(32,239),(37,80),(39,16),(40,0)] {
            #expect(abs(Int(f.pixel(x: x, y: 9).z) - blue) <= 2)
        }
    }
}
