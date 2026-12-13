// crates/rune-render/src/draw/runs.rs
import Testing
@testable import Rune

@Suite("Per-backend draw split budget")
struct SpanRunPolicyTests {
    private let pins: RenderPipelinePins = [.rect, .glyph, .glyphAtlas, .image, .imageFast, .shadow]

    @Test func onlyVulkanUsesTheWidePolicy() {
        for backend in [GpuBackend.dx12, .metal, .gl, .webGpu, .software, .auto] {
            #expect(SpanRunPolicy.forBackend(backend) == .standard)
        }
        #expect(SpanRunPolicy.forBackend(.vulkan) == .vulkanWide)
    }

    @Test func atlasPinsDoNotRelaxTheStandardMinimumRun() {
        let chips = (0..<30).flatMap { _ in [RunKind.rect, .atlasGlyph, .atlasGlyph, .atlasGlyph] }
        #expect(!fewPipelineRuns(chips, span: chips.indices, pinned: pins, lcdPass: false))
        #expect(fewPipelineRuns(chips, span: chips.indices, pinned: pins, lcdPass: false, policy: .vulkanWide))
        var standard: [RunPipeline] = [], wide: [RunPipeline] = []
        emitSpanDraws(chips, span: chips.indices, pinned: pins, lcdPass: false) { _, kind in standard.append(kind) }
        emitSpanDraws(chips, span: chips.indices, pinned: pins, lcdPass: false,
                      policy: .vulkanWide) { _, kind in wide.append(kind) }
        #expect(standard == [.general])
        #expect(wide.count == 60)
    }

    @Test func hybridRunsHonorTheBackendCap() {
        let row = [RunKind.rect] + Array(repeating: RunKind.atlasGlyph, count: 10)
        let rows = [RunKind.rectLarge] + Array(repeating: row, count: 50).flatMap { $0 }
        var standard: [Range<Int>] = [], wide: [Range<Int>] = []
        emitSpanDraws(rows, span: rows.indices, pinned: pins, lcdPass: false) { range, _ in standard.append(range) }
        emitSpanDraws(rows, span: rows.indices, pinned: pins, lcdPass: false,
                      policy: .vulkanWide) { range, _ in wide.append(range) }
        #expect(standard == [0..<2, 2..<551])
        #expect(wide.count == 100)
    }

    @Test func opaqueFlagPreservesFastPremultipliedImageEligibility() {
        var image = RenderInstance(rect: SIMD4(0, 0, 64, 64), fill: SIMD4(repeating: 1),
            params: SIMD4(0, KIND_IMAGE, Float(IMAGE_FLAG_PREMULTIPLIED | IMAGE_FLAG_OPAQUE), 0))
        #expect(isFastImage(image))
        image.params.z += Float(IMAGE_FLAG_NEAREST)
        #expect(!isFastImage(image))
    }
}
