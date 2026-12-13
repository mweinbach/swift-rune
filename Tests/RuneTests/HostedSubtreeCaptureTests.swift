import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Isolated subtree rendering on the active device")
struct HostedSubtreeCaptureTests {
    struct State {
        var replies: [String: SubtreeReadback] = [:]
        var count = 0
    }

    private func scene(scale: Float = 1) -> Runtime<State> {
        Runtime(state: State(), viewport: Vec2(120, 80), pixelScale: scale) { _, _ in
            el().sizeFull().bg(Color(r: 1, g: 0, b: 0))
                .child(el().key("wide").absolute(x: 0, y: 0).size(100, 10).bg(.white))
                .child(el().absolute(x: 10, y: 5).size(8, 8).clipSoft(0).opacity(0.2)
                    .child(el().key("card").absolute(x: 0, y: 0).size(20, 10).bg(Color(r: 0, g: 0, b: 1))
                        .child(el().absolute(x: 4, y: 1).size(5, 3).bg(.white))))
                .child(el().absolute(x: 10, y: 5).size(40, 20).bg(Color(r: 0, g: 1, b: 0)))
        }
    }

    private func request(_ runtime: Runtime<State>, keys: [String] = ["card"]) {
        runtime.update { _, tx in
            for key in keys {
                tx.captureSubtree(key) { (state: inout State, value, _) in
                    state.replies[key] = value
                    state.count += 1
                }
            }
        }
    }

    private func checkCard(_ pixels: Pixels, scale: UInt32) {
        let size = pixels.size
        #expect(size.width == 20 * scale && size.height == 10 * scale)
        let rgba = pixels.rgbaBytes()
        func sample(_ x: Int, _ y: Int) -> [UInt8] {
            let i = (Int(size.width) * y + x) * Int(scale) * 4
            return Array(rgba.dropFirst(i).prefix(4))
        }
        #expect(sample(1, 8) == [0, 0, 255, 255])
        #expect(sample(6, 2) == [255, 255, 255, 255])
        #expect(sample(6, 8) == [0, 0, 255, 255])
        #expect(sample(18, 5) == [0, 0, 255, 255])
    }

    @Test func mixedValidOversizeAndMissingKeysSettleIndependently() throws {
        let rt = scene()
        rt.renderFrame(at: 0)
        request(rt, keys: ["card", "missing", "wide"])
        _ = rt.renderFrame(at: 0, gpuSubtrees: true)
        #expect(rt.hasPendingSubtreeCaptures)
        let work = rt.preparePendingSubtreeCaptures(maxDimension: 64)
        #expect(!rt.hasPendingSubtreeCaptures && work.resolved)
        try #require(work.prepared.count == 1)
        let (id, card) = work.prepared[0]
        #expect(card.width == 20 && card.height == 10)
        rt.renderFrame(at: 0)
        #expect(rt.state.count == 2 && rt.state.replies["card"] == nil)
        guard case .failure(let wide)? = rt.state.replies["wide"],
              case .failure(let absent)? = rt.state.replies["missing"] else {
            Issue.record("The invalid requests must fail independently")
            return
        }
        #expect(wide.message.contains("exceeds GPU max texture size 64"))
        #expect(absent.message.contains("no mounted element"))
        let pixels = try rt.captureSubtreePixels("card").get()
        #expect(rt.resolveSubtreeCapture(id, .success(pixels)))
        #expect(!rt.resolveSubtreeCapture(id, .failure(.init("late"))))
        rt.renderFrame(at: 0)
        #expect(rt.state.count == 3)
        checkCard(try #require(rt.state.replies["card"]).get(), scale: 1)
    }

    @Test func cancellationRetiresOnlyTheSelectedCallbacks() throws {
        let rt = scene()
        #expect(!rt.cancelPendingSubtreeCaptures("not yet"))
        rt.renderFrame(at: 0)
        request(rt)
        let submitted = rt.preparePendingSubtreeCaptures(maxDimension: 256)
        let id = try #require(submitted.prepared.first?.0)
        request(rt, keys: ["wide"])
        #expect(rt.cancelPendingSubtreeCaptures("not submitted"))
        #expect(!rt.cancelPendingSubtreeCaptures("late"))
        rt.cancelAllSubtreeCaptures("GPU device lost")
        #expect(!rt.resolveSubtreeCapture(id, .success(Pixels())))
        #expect(rt.state.replies.isEmpty)
        rt.renderFrame(at: 1)
        #expect(rt.state.count == 2)
        guard case .failure(let card)? = rt.state.replies["card"],
              case .failure(let wide)? = rt.state.replies["wide"] else {
            Issue.record("Both cancelled requests need an answer")
            return
        }
        #expect(card.message == "GPU device lost")
        #expect(wide.message == "not submitted")
    }

    private func filtered(ancestor: Bool, gamma: Bool) -> Runtime<Void> {
        let result = Runtime<Void>(state: (), viewport: Vec2(120, 80), pixelScale: 1) { _, _ in
            let card: El<Void> = el().key("card").absolute(x: 20, y: 20).size(60, 40)
                .bg(Color(r: 1, g: 0, b: 0)).brightness(0.5).colorMatrix(.grayscale(1))
                .child(el().absolute(x: 30, y: 10).size(20, 20).bg(.white).brightness(0.8))
            if !ancestor { return el().sizeFull().child(card) }
            return el().sizeFull().child(el().absolute(x: 0, y: 0).size(120, 80)
                .brightness(0.4).colorMatrix(.invert(1)).child(card))
        }
        result.clearColor = .transparent
        result.setSrgbBlend(gamma)
        return result
    }

    @Test func ancestorFiltersAreExcludedAndTheSubtreeKeepsItsOwnFilters() throws {
        for gamma in [false, true] {
            let rt = filtered(ancestor: true, gamma: gamma)
            let plain = filtered(ancestor: false, gamma: gamma)
            let original = rt.renderFrame(at: 0)
            plain.renderFrame(at: 0)
            let capture = try rt.prepareSubtreeCapture("card").get()
            let expected = try plain.prepareSubtreeCapture("card").get()
            #expect(capture.instances == expected.instances)
            let rects = capture.instances.filter { $0.params.y == KIND_RECT }
            try #require(rects.count == 2)
            let a: Float = 0.2126 * 0.5
            let b: Float = 0.4
            for i in 0..<3 {
                #expect(abs(rects[0].fill[i] - (gamma ? a : Color.extendedSrgbDecode(a))) <= 0.002)
                #expect(abs(rects[1].fill[i] - (gamma ? b : Color.extendedSrgbDecode(b))) <= 0.002)
            }
            if gamma {
                let actual = try rt.captureSubtreePixels("card").get().rgbaBytes()
                #expect(try plain.captureSubtreePixels("card").get().rgbaBytes() == actual)
                #expect(abs(Int(actual[4 * (20 * 60 + 10)]) - 27) <= 2)
                #expect(abs(Int(actual[4 * (20 * 60 + 40)]) - 102) <= 2)
            }
            #expect(rt.renderFrame(at: 0).instances == original.instances)
        }
    }

    private func masked(shader: Bool, gamma: Bool) -> Runtime<Void> {
        let spec = ShaderSpec("""
            @fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4f {
                let src = rune_sample_srgb(in.uv);
                return rune_from_srgb(vec4f(in.uv.x, in.uv.y, rune_param(0u), src.a));
            }
            """)
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 120), pixelScale: 2) { _, _ in
            var card: El<Void> = el().key("card").absolute(x: 40, y: 25).size(60, 30)
                .bg(.white).maskLinear(.pi / 2, [(0, 0), (1, 1)])
                .child(el().absolute(x: 10, y: 5).size(20, 15).bg(.black).maskFadeY(0.25, 0.25))
            if shader { card = card.shader(ElementShader(spec).uniformF32(0.75).withClock()) }
            return el().sizeFull()
                .child(el().key("decoy").absolute(x: 0, y: 0).size(20, 20).bg(.white)
                    .maskLinear(.pi, [(0, 1), (1, 0)]))
                .child(card)
        }
        rt.setSrgbBlend(gamma)
        rt.clearColor = .transparent
        return rt
    }

    @Test func captureTranslatesOnlyDescendantShaderAndMaskBindings() throws {
        let rt = masked(shader: true, gamma: true)
        let live = rt.renderFrame(at: 1.5)
        let card = try rt.prepareSubtreeCapture("card").get()
        #expect(card.width == 120 && card.height == 60)
        #expect(card.filters.layerMasks.count == 2)
        #expect(card.filters.layerMasks.contains { $0.boxRect == SIMD4(0, 0, 120, 60) })
        #expect(card.filters.layerMasks.contains { $0.boxRect == SIMD4(20, 10, 40, 30) })
        let shader = try #require(card.elementShaders.first)
        #expect(shader.elementRect == SIMD4(0, 0, 120, 60))
        #expect(shader.logicalSize == SIMD2(60, 30))
        #expect(shader.params.first?.x == 0.75)
        #expect(shader.time == live.elementShaders.first?.time)
        #expect(card.instances.indices.contains(Int(shader.layerInstance)))
        for mask in card.filters.layerMasks { #expect(card.instances.indices.contains(Int(mask.layerInstance))) }
        let after = rt.renderFrame(at: 1.5)
        #expect(after.instances == live.instances)
        #expect(after.filters.layerMasks == live.filters.layerMasks)
        #expect(after.elementShaders == live.elementShaders)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @MainActor @Test func gpuSubtreesMatchTheCorrespondingLiveLayerPixels() throws {
        let gpu = try OffscreenGPURenderer()
        func compare(_ rt: Runtime<Void>, x: Int, y: Int) throws -> [UInt8] {
            let live = try gpu.frame(rt, at: 1.5)
            let before = try gpu.renderOffscreen(live)
            let isolated = try gpu.captureSubtreePixels(rt, key: "card").get()
            let w = Int(isolated.size.width), h = Int(isolated.size.height)
            let actual = isolated.rgbaBytes()
            var crop: [UInt8] = []
            for line in y..<(y + h) {
                let offset = 4 * (line * before.width + x)
                crop.append(contentsOf: before.rgba[offset..<(offset + 4 * w)])
            }
            // The desktop offscreen pass returns straight sRGB on both
            // backends. Compare its actual bytes without a second alpha divide.
            var peak = 0
            for (a, b) in zip(actual, crop) { peak = max(peak, abs(Int(a) - Int(b))) }
            #expect(peak <= 2)
            #expect(actual.count == crop.count)
            #expect(try gpu.renderOffscreen(live).rgba == before.rgba)
            return actual
        }
        for gamma in [true, false] {
            _ = try compare(filtered(ancestor: false, gamma: gamma), x: 20, y: 20)
            let mask = try compare(masked(shader: false, gamma: gamma), x: 80, y: 50)
            #expect(mask[3] < 20 && mask[4 * 119 + 3] > 230)
            let effect = try compare(masked(shader: true, gamma: gamma), x: 80, y: 50)
            let a = 4 * (12 * 120 + 95), b = 4 * (48 * 120 + 95)
            #expect(effect[a] > 180 && effect[b] > 180)
            #expect(abs(Int(effect[a]) - 203) < 6 && abs(Int(effect[a + 3]) - 203) < 6)
            #expect(effect[a + 1] < 70 && effect[b + 1] > 180)
            #expect(abs(Int(effect[a + 2]) - 191) < 6)
        }
    }

    @MainActor @Test func gpuCapturesKeepTheLiveFrameIntactAndAnswerTheTransaction() throws {
        let gpu = try OffscreenGPURenderer()
        for scale: UInt32 in [1, 2] {
            let rt = scene(scale: Float(scale))
            let before = try gpu.renderRuntimeToOffscreen(rt)
            checkCard(try gpu.captureSubtreePixels(rt, key: "card").get(), scale: scale)
            #expect(try gpu.renderRuntimeToOffscreen(rt).rgba == before.rgba)
            request(rt, keys: ["card", "missing"])
            _ = try gpu.renderRuntimeToOffscreen(rt)
            #expect(rt.state.replies.isEmpty)
            _ = try gpu.renderRuntimeToOffscreen(rt)
            #expect(rt.state.count == 2)
            checkCard(try #require(rt.state.replies["card"]).get(), scale: scale)
        }
    }
    #endif

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor @Test func liveGLReadbackOwnsTheFenceAndResolvesOnlyOnce() throws {
        let queue = GLSubtreeReadbackQueue()
        #expect(queue.isEmpty)
        #expect(!queue.poll(lost: true))
        queue.close(current: false, reason: "GPU device lost")
        try withTestGLTarget { renderer, draw in
            let rt = scene()
            _ = try draw(120, 80) { try renderer.draw(renderer.frame(rt, at: 0)) }
            request(rt)
            let frame = renderer.frame(rt, at: 0, asynchronousSubtrees: true)
            #expect(rt.state.count == 0)
            _ = try draw(120, 80) { try renderer.draw(frame) }
            #expect(!renderer.pollSubtreeReadbacks(wait: true))
            #expect(!renderer.hasSubtreeReadbacks)
            rt.renderFrame(at: 0)
            #expect(rt.state.count == 1)
            checkCard(try #require(rt.state.replies["card"]).get(), scale: 1)

            let card = try rt.prepareSubtreeCapture("card").get()
            var replies: [SubtreeReadback] = []
            for _ in 0..<3 { queue.submit(card, on: renderer) { replies.append($0) } }
            #expect(replies.isEmpty && !queue.isEmpty)
            queue.close(current: true, reason: "detached")
            #expect(queue.isEmpty && replies.count == 3)
            #expect(!queue.poll(lost: false))
            for reply in replies {
                guard case .failure(let error) = reply else {
                    Issue.record("A retired GL fence produced an extra success")
                    return
                }
                #expect(error.message == "detached")
            }
        }
    }
    #endif
}
