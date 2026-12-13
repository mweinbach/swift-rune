// crates/rune-render/src/upload/surfaces_tests.rs
// crates/rune/src/window/surface/presented_surface_tests.rs
import Foundation
import Testing
import RuneRef
@testable import Rune
#if canImport(Metal) && canImport(QuartzCore)
import Metal
#endif

@Suite("Native surface damage and submitted revisions")
struct SurfaceDamagePlanTests {
    private let plain = RenderInstance.beginLayer(bounds: [0, 0, 64, 64], clip: [-1e6, -1e6, 1e6, 1e6])

    @Test func scopeSignaturesFollowMarkerOrderAndRejectIncompleteLists() throws {
        let end = RenderInstance.endLayer()
        let signatures = try #require(PreparedSurfaceDamage.scopes([plain, plain, end, end],
                                                                    before: [4, 2, 3, 1, 0, 2]))
        #expect(signatures.allSatisfy { $0.1 })
        #expect(signatures[0].0 == 0)
        #expect(signatures[1].0 != 0)
        #expect(signatures[2].0 == signatures[3].0)
        #expect(signatures[2].0 != signatures[1].0)
        #expect(signatures[4].0 == 0)
        #expect(signatures[5].0 == signatures[1].0)
        var faded = plain
        faded.fill.w = 0.25
        let changed = try #require(PreparedSurfaceDamage.scopes([faded, plain, end, end], before: [2]))
        #expect(changed[0].0 != signatures[1].0)
        #expect(PreparedSurfaceDamage.scopes([end], before: [0]) == nil)
        #expect(PreparedSurfaceDamage.scopes([plain], before: [0]) == nil)
        #expect(PreparedSurfaceDamage.scopes([plain, end], before: [3]) == nil)
    }

    @Test func onlyChangedDrawsUnderBlurAndTurnNeedAWholeFrame() {
        var blurred = plain
        blurred.params.z = 2
        var bad = plain
        bad.clip.x = .nan
        let turned = plain.turned(angle: 0.2, pivot: [20, 10])
        func plan(_ markers: [RenderInstance], _ changed: [UInt32], blocked: Bool = false) -> PreparedSurfaceDamage {
            PreparedSurfaceDamage.resolve(instances: markers, size: (100, 100), hasDraws: true, blocked: blocked,
                                          changed: changed, active: [[3, 2, 120, 10], [130, 40, 140, 50]],
                                          removed: [[1, 86, 18, 105]])
        }
        let partial = SurfaceDamagePlan.rects([[3, 2, 100, 10], [1, 86, 18, 100]])
        #expect(plan([plain, .endLayer()], [1]).plan == partial)
        #expect(plan([], [0], blocked: true).plan == .whole)
        for layer in [blurred, bad, turned] {
            let markers: [RenderInstance] = [layer, plain, .endLayer(), .endLayer()]
            for i: UInt32 in [1, 2, 3] {
                #expect(plan(markers, [i]).plan == .whole)
            }
            let edge = plan(markers, [7, 4, 0])
            #expect(edge.plan == partial)
            #expect(edge.firstChangedBefore == 0)
            #expect(edge.covered(by: [[0, 0, 100, 10], [0, 80, 27, 100]]))
            #expect(!edge.covered(by: [[0, 0, 100, 10]]))
        }
    }

    @Test func submissionDoesNotClaimAPublishDuringDraw() throws {
        let surface = NativeSurface()
        let draws = [SurfaceDraw(surface: surface, rect: [12, 4, 1, 1])]
        var submitted = PresentedSurfaceRevisions()
        submitted.capture(draws)
        #expect(!submitted.advanced(draws))
        let bytes = try ByteFrame(width: 1, height: 1, format: .rgba, color: .srgb, planes: [Data([0, 255, 0, 255])])
        try surface.pushBytes(bytes, frameId: 1)
        #expect(submitted.advanced(draws))
        submitted.capture(draws)
        #expect(!submitted.advanced(draws))
        #expect(submitted.advanced([]))
        submitted.capture([])
        #expect(!submitted.advanced([]))
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor @Test func managedGLComparesAgainstFreshAfterPatchMoveAndRemoval() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let partial = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                             bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { partial.close() }
        let fresh = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                           shaderSource: PortableGLRenderer.bundledShader)
        defer { fresh.close() }
        try exercise { frame in
            let result = try context.withFramebuffer(width: frame.width, height: frame.height) { try partial.draw(frame) }
            return (result, partial.presentedDamageRects())
        } fresh: { frame in
            try context.withFramebuffer(width: frame.width, height: frame.height) { try fresh.draw(frame) }
        }
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @MainActor @Test func managedMetalComparesAgainstFreshAfterPatchMoveAndRemoval() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let partial = try MetalRenderer(device: device)
        let fresh = try MetalRenderer(device: device)
        try exercise { frame in
            let result = try partial.renderEngine.renderOffscreen(frame, commandQueue: partial.commandQueue) { target, command in
                try partial.encodeUI(frame: frame, into: target, commandBuffer: command, automaticDamage: true).get()
            }
            return (result, partial.presentedDamageRects())
        } fresh: { frame in
            try fresh.renderOffscreen(frame)
        }
    }
    #endif

    @MainActor private func exercise(
        render: (RenderFrame) throws -> (Frame, [SIMD4<UInt32>]?),
        fresh: (RenderFrame) throws -> Frame
    ) throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 120), pixelScale: 1) { _, _ in
            el().size(240, 120).bg(.black)
                .child(el().absolute(x: 33, y: 35).size(4, 4).bg(.white))
        }
        let surface = NativeSurface()
        var pixels = Data(repeating: 255, count: 16 * 16 * 4)
        func bytes() throws -> ByteFrame {
            try ByteFrame(width: 16, height: 16, format: .rgba, color: .srgb, planes: [pixels])
        }
        try surface.pushBytes(bytes(), frameId: 1)
        var placement = SurfaceDraw(surface: surface, fit: .stretch, beforeInstance: 1, rect: [32, 32, 16, 16])
        func compare(_ time: Double, visible: Bool, expectPartial: Bool) throws -> Frame {
            var frame = rt.renderFrame(at: time)
            frame.surfaces = visible ? [placement] : []
            let (actual, damage) = try render(frame)
            let reference = try fresh(frame)
            #expect(actual.rgba == reference.rgba)
            if expectPartial && !FrameDamage.wholeFrames {
                let rects = try #require(damage)
                #expect(!rects.isEmpty)
                #expect(rects.allSatisfy { $0.z * $0.w < 240 * 120 })
            }
            return actual
        }
        let before = try compare(0, visible: true, expectPartial: false)
        _ = try compare(0.1, visible: true, expectPartial: false)
        let start = (6 * 16 + 9) * 4
        pixels[start] = 0
        pixels[start + 1] = 0
        try surface.pushBytesWithDelta(bytes(), delta: .init(predecessorFrameId: 1, dirtyRects: [[9, 6, 1, 1]]),
                                       frameId: 2)
        let changed = try compare(0.2, visible: true, expectPartial: true)
        #expect(before.pixel(x: 41, y: 38) != changed.pixel(x: 41, y: 38))
        placement.rect.x = 80
        let moved = try compare(0.3, visible: true, expectPartial: true)
        #expect(moved.pixel(x: 41, y: 38) != changed.pixel(x: 41, y: 38))
        let removed = try compare(0.4, visible: false, expectPartial: true)
        #expect(removed.pixel(x: 89, y: 38) != moved.pixel(x: 89, y: 38))
    }
}
