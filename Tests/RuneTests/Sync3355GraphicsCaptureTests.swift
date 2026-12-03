import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

/// Ports `frame/capture_tests.rs` (`a06ef8f49`) and `runtime/paint/build/subtree_tests.rs`
/// (`ed5a47449`, `e42bc2609`).
@Suite("Sync3355 graphics: frame + subtree capture (a06ef8f49, ed5a47449)", .serialized)
@MainActor
struct Sync3355GraphicsCaptureTests {
    private static let red = Color(r: 1, g: 0, b: 0, a: 1)
    private static let green = Color(r: 0, g: 1, b: 0, a: 1)
    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)

    private func pixel(_ rgba: [UInt8], _ w: UInt32, _ x: UInt32, _ y: UInt32) -> [UInt8] {
        let i = Int((y * w + x) * 4)
        return Array(rgba[i..<(i + 4)])
    }

    // MARK: - frame/capture_tests.rs

    @Test("FramePixels.toPNG round-trips and rejects invalid buffers")
    func framePixelsToPNG() throws {
        let rgba: [UInt8] = [
            255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
            255, 255, 0, 128, 0, 255, 255, 64, 10, 20, 30, 0,
        ]
        let px = FramePixels(width: 3, height: 2, scale: 2, rgba: rgba)
        let png = try #require(px.toPNG())
        #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(FramePixels(width: 0, height: 2, scale: 1, rgba: []).toPNG() == nil)
        #expect(FramePixels(width: 2, height: 2, scale: 1, rgba: [UInt8](repeating: 0, count: 8)).toPNG() == nil)
    }

    @Test("cropRect rounds out, clamps, and rejects empty or non-finite rects")
    func cropRect() {
        func crop(_ r: SIMD4<Float>?, _ s: Float, _ size: (UInt32, UInt32)) -> Result<SIMD4<UInt32>, CaptureError> {
            FrameCapture.cropRect(r, scale: s, size: size)
        }
        #expect(crop(nil, 2, (160, 80)) == .success(SIMD4(0, 0, 160, 80)))
        #expect(crop(nil, 1, (0, 80)) == .failure(.emptyRect))
        #expect(crop(SIMD4(1.2, 2.4, 3.1, 4.2), 2, (100, 100)) == .success(SIMD4(2, 4, 7, 10)))
        #expect(crop(SIMD4(-10, 5, 20, 200), 2, (30, 40)) == .success(SIMD4(0, 10, 20, 30)))
        #expect(crop(SIMD4(50, 0, 10, 10), 2, (80, 80)) == .failure(.emptyRect))
        #expect(crop(SIMD4(0, 0, 0, 10), 1, (80, 80)) == .failure(.emptyRect))
        #expect(crop(SIMD4(0, 0, -5, 10), 1, (80, 80)) == .failure(.emptyRect))
        #expect(crop(SIMD4(.nan, 0, 10, 10), 1, (80, 80)) == .failure(.emptyRect))
        #expect(crop(SIMD4(0, 0, .infinity, 10), 1, (80, 80)) == .failure(.emptyRect))
        #expect(crop(SIMD4(0, 0, 10, 10), 0, (80, 80)) == .failure(.emptyRect))
    }

    @Test("decodeRegionToStraightRGBA handles every supported format and row padding")
    func decodeRegionFormats() throws {
        var bgra = [UInt8](repeating: 0, count: 32)
        bgra.replaceSubrange(0..<4, with: [0, 0, 255, 255])
        bgra.replaceSubrange(4..<8, with: [0, 100, 0, 128])
        bgra.replaceSubrange(16..<20, with: [99, 88, 77, 0])
        bgra.replaceSubrange(20..<24, with: [255, 0, 0, 255])
        let decoded = try FrameCapture.decodeRegionToStraightRGBA(bgra, rowBytes: 16, region: SIMD4(0, 0, 2, 2), format: .bgra8Unorm).get()
        #expect(Array(decoded[0..<4]) == [255, 0, 0, 255])
        #expect(decoded[4] == 0)
        #expect(abs(Int(decoded[5]) - 199) <= 1)
        #expect(decoded[7] == 128)
        #expect(Array(decoded[8..<12]) == [0, 0, 0, 0])
        #expect(Array(decoded[12..<16]) == [0, 0, 255, 255])

        let sub = try FrameCapture.decodeRegionToStraightRGBA(bgra, rowBytes: 16, region: SIMD4(1, 1, 1, 1), format: .bgra8Unorm).get()
        #expect(sub == [0, 0, 255, 255])

        // sRGB targets unpremultiply in linear light.
        let premul = UInt8((FrameCapture.srgbEncode(0.25) * 255).rounded())
        let srgbOut = try FrameCapture.decodeRegionToStraightRGBA([0, 0, premul, 128], rowBytes: 4, region: SIMD4(0, 0, 1, 1), format: .bgra8UnormSrgb).get()
        let expected = Int((FrameCapture.srgbEncode(0.5) * 255).rounded())
        #expect(abs(Int(srgbOut[0]) - expected) <= 2)
        #expect(srgbOut[3] == 128)

        // Rgba16Float: linear premultiplied (0.5, 0, 0.25, 0.5) -> straight (1, 0, 0.5, 0.5).
        let halves: [UInt16] = [0x3800, 0x0000, 0x3400, 0x3800]
        var f16: [UInt8] = []
        for h in halves { f16.append(UInt8(h & 0xff)); f16.append(UInt8(h >> 8)) }
        let f16Out = try FrameCapture.decodeRegionToStraightRGBA(f16, rowBytes: 8, region: SIMD4(0, 0, 1, 1), format: .rgba16Float).get()
        #expect(f16Out[0] == 255)
        #expect(f16Out[1] == 0)
        #expect(abs(Int(f16Out[2]) - expected) <= 2)
        #expect(f16Out[3] == 128)

        // Rgb10a2Unorm: r=1023, g=0, b=512, a=3.
        let packed: UInt32 = 1023 | (512 << 20) | (3 << 30)
        let bytes = [UInt8(packed & 0xff), UInt8((packed >> 8) & 0xff), UInt8((packed >> 16) & 0xff), UInt8(packed >> 24)]
        let r10 = try FrameCapture.decodeRegionToStraightRGBA(bytes, rowBytes: 4, region: SIMD4(0, 0, 1, 1), format: .rgb10a2Unorm).get()
        #expect(r10[0] == 255)
        #expect(r10[1] == 0)
        #expect(abs(Int(r10[2]) - 128) <= 1)
        #expect(r10[3] == 255)

        #expect(FrameCapture.halfToFloat(0x0001) == Float(pow(2.0, -24.0)))
        #expect(FrameCapture.halfToFloat(0x3C00) == 1)
    }

    struct CaptureState {
        var showOverlay = true
        var results: [(Int, Result<FramePixels, CaptureError>)] = []
    }

    private func captureRuntime(scale: Float, overlay: Bool = true) -> Runtime<CaptureState> {
        Runtime(state: CaptureState(showOverlay: overlay), viewport: Vec2(80, 40), pixelScale: scale) { s, _ in
            var root: El<CaptureState> = row().wFull().hFull()
                .child(el().w(40).h(40).bg(Self.red))
                .child(el().w(40).h(40).bg(Self.blue))
            if s.showOverlay {
                root = root.child(el().absolute(x: 0, y: 0).w(80).h(40).bg(Self.green))
            }
            return root
        }
    }

    @Test("Headless capture hides an overlay in the same tx, crops, and answers several requests")
    func runtimeCPUCapture() throws {
        let rt = captureRuntime(scale: 2)
        rt.renderFrame(at: 0)

        rt.update { s, tx in
            tx.instant()
            s.showOverlay = false
            tx.captureFrame { (s: inout CaptureState, res, tx) in
                s.results.append((1, res))
                tx.captureFrameRect(SIMD4(0, 0, 10, 10)) { (s: inout CaptureState, res, _) in s.results.append((4, res)) }
            }
            tx.captureFrameRect(SIMD4(40, 0, 40, 40)) { (s: inout CaptureState, res, _) in s.results.append((2, res)) }
            tx.captureFrameRect(x: 500, y: 0, width: 10, height: 10) { (s: inout CaptureState, res, _) in s.results.append((3, res)) }
        }
        #expect(rt.hasPendingFrameCaptures)

        // Frame 1 renders without the overlay and answers 1, 2, 3; callbacks wait for the next frame.
        rt.renderFrame(at: 1.0 / 60.0)
        #expect(!rt.hasPendingFrameCaptures)
        #expect(rt.state.results.isEmpty, "callbacks deliver on the next frame, not during render")

        // Frame 2 delivers 1, 2, 3 (the first queues 4, answered after this frame builds).
        rt.renderFrame(at: 2.0 / 60.0)
        #expect(rt.state.results.map(\.0) == [1, 2, 3])

        let full = try rt.state.results[0].1.get()
        #expect(full.width == 160 && full.height == 80 && full.scale == 2)
        #expect(full.rgba.count == 160 * 80 * 4)
        #expect(pixel(full.rgba, 160, 20, 40) == [255, 0, 0, 255], "left half red without the hidden overlay")
        #expect(pixel(full.rgba, 160, 120, 40) == [0, 0, 255, 255], "right half blue")
        #expect(full.toPNG() != nil)

        let crop = try rt.state.results[1].1.get()
        #expect(crop.width == 80 && crop.height == 80 && crop.scale == 2)
        #expect(pixel(crop.rgba, 80, 40, 40) == [0, 0, 255, 255])

        if case .failure(let e) = rt.state.results[2].1 { #expect(e == .emptyRect) } else { Issue.record("expected emptyRect") }

        // Chained capture (#4) delivers on frame 3.
        rt.renderFrame(at: 3.0 / 60.0)
        #expect(rt.state.results.count == 4)
        let chained = try rt.state.results[3].1.get()
        #expect(chained.width == 20 && chained.height == 20)
        #expect(Array(chained.rgba[0..<4]) == [255, 0, 0, 255])
    }

    @Test("cancelFrameCaptures answers pending and in-flight captures once and stops requeue loops")
    func cancelFrameCaptures() {
        let rt = captureRuntime(scale: 1, overlay: false)
        rt.setCaptureHosted(true)
        defer { rt.setCaptureHosted(false) }
        rt.renderFrame(at: 0)

        rt.update { _, tx in tx.captureFrame { (s: inout CaptureState, res, _) in s.results.append((1, res)) } }
        let inflight = rt.takeFrameCaptures()
        #expect(inflight.count == 1)
        rt.update { _, tx in tx.captureFrame { (s: inout CaptureState, res, _) in s.results.append((2, res)) } }

        rt.cancelFrameCaptures(.windowClosed)
        #expect(rt.state.results.count == 2)
        #expect(rt.state.results.map(\.0) == [1, 2])
        for (_, r) in rt.state.results {
            if case .failure(let e) = r { #expect(e == .windowClosed) } else { Issue.record("expected windowClosed") }
        }

        // A late answer from the cancelled in-flight readback must not fire callback #1 again.
        rt.answerFrameCapture(id: inflight[0].id, result: .success(FramePixels(width: 1, height: 1, scale: 1, rgba: [1, 2, 3, 255])))
        rt.renderFrame(at: 1.0 / 60.0)
        #expect(rt.state.results.count == 2)

        // A callback that keeps capturing during teardown terminates cleanly.
        func requeue(_ s: inout CaptureState, _ res: Result<FramePixels, CaptureError>, _ tx: inout Tx) {
            s.results.append((99, res))
            tx.captureFrame(requeue)
        }
        rt.update { _, tx in tx.captureFrame(requeue) }
        rt.cancelFrameCaptures(.deviceLost)
        #expect(!rt.hasPendingFrameCaptures)
        #expect(rt.state.results.filter { $0.0 == 99 }.count >= 1)
    }

    #if canImport(Metal)
    @Test("Metal readback batch decodes an offscreen texture and rejects framebuffer-only targets")
    func metalReadbackBatch() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 4, height: 2, mipmapped: false)
        desc.usage = [.shaderRead, .renderTarget]
        desc.storageMode = .shared
        let tex = try #require(device.makeTexture(descriptor: desc))
        var px = [UInt8](repeating: 0, count: 4 * 2 * 4)
        for i in 0..<8 { px.replaceSubrange((i * 4)..<(i * 4 + 4), with: i < 2 ? [0, 0, 255, 255] : [255, 0, 0, 255]) }
        tex.replace(region: MTLRegionMake2D(0, 0, 4, 2), mipmapLevel: 0, withBytes: px, bytesPerRow: 16)
        let cb = try #require(queue.makeCommandBuffer())
        var immediate: [(UInt64, Result<FramePixels, CaptureError>)] = []
        let batch = try #require(MetalFrameCaptureBatch.encode(
            commandBuffer: cb, texture: tex, scale: 1,
            requests: [PendingFrameCapture(id: 1, rect: nil), PendingFrameCapture(id: 2, rect: SIMD4(2, 1, 1, 1)),
                       PendingFrameCapture(id: 3, rect: SIMD4(50, 0, 1, 1))]) { immediate.append(($0, $1)) })
        cb.commit()
        cb.waitUntilCompleted()
        #expect(immediate.count == 1 && immediate[0].0 == 3)
        let answers = batch.decode()
        #expect(answers.map(\.0) == [1, 2])
        let full = try answers[0].1.get()
        #expect(full.width == 4 && full.height == 2)
        #expect(Array(full.rgba[0..<4]) == [255, 0, 0, 255])
        #expect(Array(full.rgba[8..<12]) == [0, 0, 255, 255])
        #expect(try answers[1].1.get().rgba == [0, 0, 255, 255])
    }
    #endif

    // MARK: - runtime/paint/build/subtree_tests.rs

    private func isolatedSceneRuntime(scale: Float) -> Runtime<Void> {
        Runtime<Void>(state: (), viewport: Vec2(200, 120), pixelScale: scale) { _, _ in
            el().wFull().hFull().bg(Self.red)
                .child(el().absolute(x: 0, y: 0).size(200, 120).bg(Self.red))
                .child(
                    el().key("card").absolute(x: 50, y: 30).size(60, 40).rounded(12).bg(Self.blue)
                        .child(el().absolute(x: 20, y: 15).size(20, 10).bg(.white))
                )
                .child(el().key("occluder").absolute(x: 45, y: 25).size(70, 50).bg(Self.green))
        }
    }

    private func assertIsolatedCard(_ pixels: Pixels, scale: UInt32) {
        let (w, h) = pixels.size
        #expect(w == 60 * scale && h == 40 * scale)
        let checked: Bool? = pixels.withRGBA { w, h, rgba in
            #expect(rgba.count == Int(w * h * 4))
            #expect(pixel(rgba, w, 0, 0) == [0, 0, 0, 0], "top-left corner transparent")
            #expect(pixel(rgba, w, w - 1, 0) == [0, 0, 0, 0], "top-right corner transparent")
            #expect(pixel(rgba, w, 0, h - 1) == [0, 0, 0, 0], "bottom-left corner transparent")
            #expect(pixel(rgba, w, w - 1, h - 1) == [0, 0, 0, 0], "bottom-right corner transparent")
            #expect(pixel(rgba, w, 10 * scale, 20 * scale) == [0, 0, 255, 255], "card interior pure blue")
            #expect(pixel(rgba, w, 30 * scale, 20 * scale) == [255, 255, 255, 255], "child badge white")
            var leaked = false
            var i = 0
            while i < rgba.count {
                if rgba[i + 3] > 0 {
                    let redOnly = rgba[i] > 16 && rgba[i + 1] < 8 && rgba[i + 2] < 8
                    let greenOnly = rgba[i + 1] > 16 && rgba[i] < 8 && rgba[i + 2] < 8
                    if redOnly || greenOnly { leaked = true }
                }
                i += 4
            }
            #expect(!leaked, "background or sibling overlay leaked into the isolated capture")
            return true
        }
        #expect(checked == true)
    }

    @Test("Subtree capture isolates the keyed element at 1x and 2x without touching the live frame")
    func subtreeIsolatesKeyedElement() throws {
        for scale: Float in [1, 2] {
            let rt = isolatedSceneRuntime(scale: scale)
            let before = rt.renderFrame(at: 0).instances
            let pixels = try rt.captureSubtreePixels("card").get()
            assertIsolatedCard(pixels, scale: UInt32(scale))
            #expect(rt.renderFrame(at: 0).instances.count == before.count, "live frame instances stay intact")
        }
    }

    @Test("CpuPainter.captureSubtree matches the runtime capture")
    func cpuPainterCaptureSubtree() throws {
        let rt = isolatedSceneRuntime(scale: 1)
        let frame = rt.renderFrame(at: 0)
        let painter = CpuPainter(threads: 2)
        var window = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try painter.paint(CpuBootScene(frame: frame), into: &window)
        let pixels = try painter.captureSubtree(rt, key: "card").get()
        assertIsolatedCard(pixels, scale: 1)
        var again = window
        _ = try painter.paint(CpuBootScene(frame: frame), into: &again)
        #expect(again.pixels == window.pixels, "retained window buffer is undisturbed")
    }

    @Test("Subtree capture errors before the first frame, for missing keys, and for zero size")
    func subtreeCaptureErrors() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
            el().wFull().hFull().child(el().key("empty").size(0, 0)).child(el().key("ok").size(10, 10).bg(Self.blue))
        }
        if case .success = rt.captureSubtreePixels("ok") { Issue.record("capture before the first frame must fail") }
        rt.renderFrame(at: 0)
        if case .failure(let e) = rt.captureSubtreePixels("missing") { #expect(e.message.contains("no mounted element")) } else { Issue.record("missing key must fail") }
        if case .failure(let e) = rt.captureSubtreePixels("empty") { #expect(e.message.contains("zero size")) } else { Issue.record("zero size must fail") }
        let okSize = (try? rt.captureSubtreePixels("ok").get())?.size
        #expect(okSize?.width == 10 && okSize?.height == 10)
    }

    struct SubtreeState {
        var ok: Result<Pixels, SubtreeCaptureError>?
        var err: Result<Pixels, SubtreeCaptureError>?
    }

    @Test("Tx.captureSubtree delivers pixels and errors on the next frame")
    func txCaptureSubtree() throws {
        let rt = Runtime(state: SubtreeState(), viewport: Vec2(200, 120), pixelScale: 2) { _, _ in
            el().wFull().hFull().bg(Self.red)
                .child(el().key("card").absolute(x: 50, y: 30).size(60, 40).rounded(12).bg(Self.blue)
                    .child(el().absolute(x: 20, y: 15).size(20, 10).bg(.white)))
                .child(el().absolute(x: 45, y: 25).size(70, 50).bg(Self.green))
        }
        rt.renderFrame(at: 0)
        rt.update { _, tx in
            tx.captureSubtree("card") { (s: inout SubtreeState, res, _) in s.ok = res }
            tx.captureSubtree("nonexistent") { (s: inout SubtreeState, res, _) in s.err = res }
        }
        rt.renderFrame(at: 0)
        #expect(rt.state.ok == nil)
        rt.renderFrame(at: 0)
        let ok = try #require(rt.state.ok)
        assertIsolatedCard(try ok.get(), scale: 2)
        let err = try #require(rt.state.err)
        if case .success = err { Issue.record("missing key must deliver an error") }
    }

    @Test("Subtree capture ignores ancestor clip and ancestor opacity")
    func subtreeIgnoresAncestorClipAndOpacity() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            el().wFull().hFull().bg(Self.red).child(
                el().absolute(x: 20, y: 20).size(10, 10).clipSoft(0).opacity(0.25)
                    .child(el().key("item").size(40, 30).bg(Self.blue))
            )
        }
        rt.renderFrame(at: 0)
        let pixels = try rt.captureSubtreePixels("item").get()
        #expect(pixels.size.width == 40 && pixels.size.height == 30)
        _ = pixels.withRGBA { w, _, rgba in
            #expect(pixel(rgba, w, 35, 25) == [0, 0, 255, 255])
            #expect(pixel(rgba, w, 0, 0) == [0, 0, 255, 255])
        }
    }

    @Test("Subtree capture keeps the element's own translucency as straight alpha")
    func subtreeKeepsOwnOpacity() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(80, 80), pixelScale: 1) { _, _ in
            el().wFull().hFull().bg(Self.red)
                .child(el().key("translucent").absolute(x: 10, y: 10).size(20, 20).bg(Color(r: 0, g: 0, b: 1, a: 0.5)))
        }
        rt.renderFrame(at: 0)
        let pixels = try rt.captureSubtreePixels("translucent").get()
        #expect(pixels.size.width == 20 && pixels.size.height == 20)
        _ = pixels.withRGBA { w, _, rgba in
            let p = pixel(rgba, w, 10, 10)
            #expect(p[0] == 0, "no red bleed")
            #expect(p[1] == 0, "no green bleed")
            #expect(p[2] >= 250, "straight-alpha blue stays near 255, got \(p)")
            #expect(abs(Int(p[3]) - 128) <= 2, "alpha ~128, got \(p)")
        }
    }
}

