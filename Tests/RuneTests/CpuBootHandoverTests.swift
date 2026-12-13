import RuneRef
import Testing
@testable import Rune

@Suite("Exact and temporary CPU presentation")
struct CpuBootHandoverTests {
    private let bounds = SIMD4<Float>(0, 0, 32, 32)
    private var fill: RenderInstance {
        RenderInstance(rect: bounds, fill: [1,0,0,1], params: [0,KIND_RECT,0,1])
    }

    @Test func modifiedLayerRendersItsUnmodifiedChildren() throws {
        let variants: [(Float, NeedsGpu)] = [
            (layerShaderParam, .elementShader), (layerMaskParam, .layerMask),
            (layerMotionBlurParam, .layerMotionBlur), (layerScrollFadeBlurParam, .scrollFadeBlur)
        ]
        let painter = CpuPainter(threads: 1)
        for (tag, reason) in variants {
            var layer = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP)
            layer.params.w = tag
            let scene = CpuBootScene(instances: [layer, fill, .endLayer()], size: (32, 32))
            var target = CpuBootTarget(width: 32, height: 32)
            let backup = scene.degraded(true)
            #expect(reason.isDegradable)
            #expect(backup.needsGpu() == reason)
            #expect(backup.needsGpuCause()?.instance == 0)
            #expect(backup.blockingNeedsGpu() == nil)
            #expect(throws: reason) { _ = try painter.paint(scene, into: &target) }
            #expect(target.pixels.allSatisfy { $0 == 0 })
            _ = try painter.paint(backup, into: &target)
            #expect(Array(target.toRGBA8Tight()[2048..<2052]) == [255, 0, 0, 255])
            #expect(throws: reason) { _ = try painter.paint(backup.degraded(false), into: &target) }
            #expect(throws: reason) { _ = try CpuBoot.paint(scene, into: &target) }
            _ = try CpuBoot.paint(backup, into: &target)
            #expect(Array(target.toRGBA8Tight()[2048..<2052]) == [255, 0, 0, 255])
        }
    }

    @Test func aDegradableModifierDoesNotHideAMissingOutline() throws {
        var layer = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP)
        layer.params.w = layerMaskParam
        let glyph = RenderInstance(rect: bounds, radii: [0,0,0,1], params: [0,KIND_GLYPH,0,1])
        var scene = CpuBootScene(instances: [layer, glyph, .endLayer()], size: (32, 32)).degraded()
        #expect(scene.needsGpu() == .layerMask)
        #expect(scene.blockingNeedsGpuCause()?.reason == .outlineGlyph)
        #expect(scene.blockingNeedsGpuCause()?.instance == 1)
        #expect(!NeedsGpu.outlineGlyph.isDegradable)
        var target = CpuBootTarget(width: 32, height: 32)
        let painter = CpuPainter(threads: 1)
        #expect(throws: NeedsGpu.outlineGlyph) { _ = try painter.paint(scene, into: &target) }
        scene.instances[1].params.y = 25
        #expect(scene.blockingNeedsGpu() == .unknownKind(25))
        #expect(throws: NeedsGpu.unknownKind(25)) { _ = try painter.paint(scene, into: &target) }
        scene.nativeSurfaces = true
        scene.smoothing = .slug
        #expect(scene.needsGpu() == .nativeSurfaces)
        #expect(scene.blockingNeedsGpu() == .slugText)
        #expect(scene.blockingNeedsGpuCause()?.instance == nil)
        #expect(throws: NeedsGpu.slugText) { _ = try CpuBoot.paint(scene, into: &target) }
        #expect(target.pixels.allSatisfy { $0 == 0 })
    }

    @Test func backdropFiltersFollowNestedSubscenes() {
        var scene = CpuBootScene(instances: [fill], size: (32, 32)).degraded()
        scene.nativeSurfaces = true
        let dim = ColorMatrix.brightness(0.5)
        scene.backdropFilters = [
            .init(instance: 10, matrix: dim), .init(instance: 2, matrix: .invert(1)),
            .init(instance: 9, matrix: .identity)
        ]
        let part = scene.part(instances: [fill], size: (20, 20), indexOffset: 4)
            .part(instances: [fill], size: (15, 15), indexOffset: 5)
        #expect(part.backdropFilter(at: 0) == nil)
        #expect(part.backdropFilter(at: 1) == dim)
        #expect(part.backdropFilter(at: UInt32.max) == nil)
        #expect(part.allowsDegraded)
        #expect(!part.nativeSurfaces)
    }

    @Test func changingOnlyTheFilterInvalidatesTheRetainedFrame() throws {
        let backdrop = RenderInstance(rect: bounds, fill: [0,0,0,1], params: [3,KIND_BACKDROP_BLUR,1,1])
        var scene = CpuBootScene(instances: [fill, backdrop], size: (32, 32))
        var target = CpuBootTarget(width: 32, height: 32)
        let painter = CpuPainter(threads: 1)
        let i = (16 * 32 + 16) * 4
        for (m, want) in [(ColorMatrix.identity, [255, 0, 0, 255] as [UInt8]), (.invert(1), [0, 255, 255, 255])] {
            scene.backdropFilters = [.init(instance: 1, matrix: m)]
            let report = try painter.paint(scene, into: &target)
            #expect(report.dirtyTiles > 0)
            #expect(Array(target.toRGBA8Tight()[i..<(i + 4)]) == want)
        }
    }
}
