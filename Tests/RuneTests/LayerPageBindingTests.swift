import Testing
import RuneRef
@testable import Rune

@Suite("Isolated layer atlas bindings")
struct LayerPageBindingTests {
    private let bounds = SIMD4<Float>(0, 0, 16, 16)
    private var marker: RenderInstance {
        .beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(opacity: 0.75))
    }
    private func image(_ page: Float) -> RenderInstance {
        RenderInstance(rect: bounds, fill: SIMD4(repeating: 1), params: [page, KIND_IMAGE, 0, 1],
                       uv: [0, 0, 1, 1])
    }
    private func glyph(_ page: Float) -> RenderInstance {
        RenderInstance(rect: bounds, fill: SIMD4(repeating: 1), params: [0, KIND_GLYPH, page, 1])
    }

    @Test func isolatedAndInlineSegmentsResetInheritedPagesWithoutGrowingToThePageIndex() {
        let inline = RenderInstance.beginLayer(bounds: bounds, clip: [0, 0, 16, 16], spec: LayerSpec())
        let hidden = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(opacity: 0))
        let items: [RenderInstance] = [
            image(9), marker, glyph(0), image(1),
            inline, image(2), marker, glyph(3), .endLayer(), glyph(0), .endLayer(),
            hidden, image(4), .endLayer(), glyph(1), .endLayer(), glyph(0), image(1e20)
        ]
        for gl in [false, true] {
            var batches = InstanceBatchTables(glBindings: gl)
            batches.batch(items, counts: [5, 10])
            let storage = batches.heapBytes
            #expect(batches.firstMissingImage == 17)
            let expected: [RenderBatchBind] = [
                .image(9), .image(0), .image(0), .image(1),
                .image(0), .image(2), .image(0), .glyph(2), .image(0), .image(0), .image(0),
                .image(0), .image(4), .image(0), .glyph(0), .image(0), .image(0), .image(.max)
            ]
            for (index, page) in expected.enumerated() {
                #expect(batches.imageBatches.first(where: { $0.0.contains(index) })?.1 == page)
            }
            for _ in 0..<32 { batches.batch(items, counts: [5, 10]) }
            #expect(batches.heapBytes == storage)
            if gl { #expect(batches.packed.last?.w == UInt32.max) }
        }
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test @MainActor func atlasGrowthRemovalAndSameSizeReplacementRebindOnlyReaders() throws {
        let renderer = try OffscreenGPURenderer()
        func at(_ x: Float, _ instance: RenderInstance) -> RenderInstance {
            var next = instance
            next.rect.x = x
            return next
        }
        var frame = RenderFrame(width: 64, height: 16, clearColor: .zero, instances: [
            image(1),
            at(16, marker), at(16, glyph(0)), .endLayer(),
            at(32, marker), at(32, glyph(2)), .endLayer(),
            at(48, marker), at(48, image(2)), .endLayer()
        ])
        func glyphPage(_ coverage: UInt8) -> R8Atlas {
            R8Atlas(width: 16, height: 16, texels: [UInt8](repeating: coverage, count: 256))
        }
        frame.glyphPages = [glyphPage(255), glyphPage(0), glyphPage(100)]
        frame.imagePages = [
            RGBA8Atlas(texels: [0, 0, 0, 255]), RGBA8Atlas(texels: [255, 0, 0, 255]),
            RGBA8Atlas(texels: [0, 255, 0, 255])
        ]
        let first = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 3)
        #expect(first.pixel(x: 8, y: 8).x == 255)
        #expect(first.pixel(x: 24, y: 8).w > 180)
        #expect(first.pixel(x: 40, y: 8).w < 100)
        #expect(first.pixel(x: 56, y: 8).y > 180)
        frame.glyphPages.append(glyphPage(200))
        frame.imagePages.append(RGBA8Atlas(texels: [255, 255, 0, 255]))
        let grown = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 0)
        #expect(grown.rgba == first.rgba)
        frame.glyphPages[2] = glyphPage(255)
        let changedGlyph = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 1)
        #expect(changedGlyph.pixel(x: 40, y: 8).w > 180)
        frame.imagePages[2] = RGBA8Atlas(texels: [0, 0, 255, 255])
        let changedImage = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 1)
        #expect(changedImage.pixel(x: 56, y: 8).z > 180)
        frame.glyphPages.removeLast(2)
        frame.imagePages.removeLast(2)
        let removed = try renderer.renderOffscreen(frame)
        #expect(removed.pixel(x: 56, y: 8).w == 0)
        #expect(removed.pixel(x: 24, y: 8) == first.pixel(x: 24, y: 8))
        frame.glyphPages.append(glyphPage(100))
        frame.imagePages.append(RGBA8Atlas(texels: [0, 255, 0, 255]))
        let restored = try renderer.renderOffscreen(frame)
        #expect(restored.rgba == first.rgba)
    }
    #endif

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test @MainActor func adoptingOutlinesPreservesAllPagesAcrossParkingAndRecovery() throws {
        let outlines = try CpuBootOutlineTests.frame(mode: 0, lcd: false, layer: false).outlines
        func at(_ x: Float, _ instance: RenderInstance) -> RenderInstance {
            var copy = instance
            copy.rect.x = x
            return copy
        }
        func page(_ value: UInt8, rows: Int = 32) -> R8Atlas {
            R8Atlas(width: 16, height: rows, texels: .init(repeating: value, count: rows * 16))
        }
        var frame = RenderFrame(width: 64, height: 16, clearColor: .zero, instances: [
            glyph(0), at(16, marker), at(16, image(2)), .endLayer(),
            at(32, glyph(2)), at(48, image(1))
        ])
        frame.glyphPages = [page(90), page(255), page(210)]
        frame.imagePages = [
            RGBA8Atlas(texels: [0, 0, 0, 255]), RGBA8Atlas(texels: [250, 0, 0, 255]),
            RGBA8Atlas(texels: [0, 255, 0, 255])
        ]
        try withTestGLTarget { gl, capture in
            let first = try capture(64, 16) { try gl.draw(frame) }
            #expect(gl.uberShader == "classic")
            #expect(first.pixel(x: 8, y: 8).w == 90)
            #expect(first.pixel(x: 24, y: 8).y > 180)
            #expect(first.pixel(x: 40, y: 8).w == 210)
            #expect(first.pixel(x: 56, y: 8).x >= 248)
            let initial = gl.gpuResourceUsage()
            // Park the isolated target. The next frame installs the outline
            // variant while also growing the default mask page.
            var parked = frame
            parked.instances = [glyph(0)]
            _ = try capture(64, 16) { try gl.draw(parked) }
            frame.glyphPages[0] = page(90, rows: 256)
            frame.outlines = outlines
            let adopted = try capture(64, 16) { try gl.draw(frame) }
            #expect(adopted.rgba == first.rgba)
            #expect(gl.uberShader == "windfoil (compiled)")
            let after = gl.gpuResourceUsage()
            #expect(after.count(.glyphOutlines) == 1)
            #expect(after.count(.glyphAtlas) == initial.count(.glyphAtlas))
            #expect(after.bytes(.imageAtlas) == initial.bytes(.imageAtlas))
            for _ in 0..<3 {
                #expect(gl.prepareOutlineText(lcd: false).outlines)
                let same = try capture(64, 16) { try gl.draw(frame) }
                #expect(same.rgba == adopted.rgba)
                #expect(gl.layerStats().extraPasses == 0)
            }
            gl.giveBackForWindowRest(all: true)
            let resumed = try capture(64, 16) { try gl.draw(frame) }
            #expect(resumed.rgba == first.rgba)
            #expect(gl.gpuResourceUsage().count(.glyphOutlines) == 1)
        }
    }
    #endif
}
