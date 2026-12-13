import Testing
import RuneRef
@testable import Rune

#if canImport(Metal) && canImport(QuartzCore)
import Metal
#endif

@MainActor
@Suite("Translucent window redraw")
struct WindowBackdropRedrawTests {
    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func glReplacesPreviousGlyphsInsideTheDamageScissor() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let partial = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                             bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { partial.close() }
        let reference = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                               shaderSource: PortableGLRenderer.bundledShader)
        defer { reference.close() }
        try compare { frame in
            let result = try context.withFramebuffer(width: frame.width, height: frame.height) {
                try partial.draw(frame)
            }
            return (result, partial.presentedDamageRects())
        } fresh: { frame in
            try context.withFramebuffer(width: frame.width, height: frame.height) {
                try reference.draw(frame)
            }
        }
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @Test func metalReplacesPreviousGlyphsInsideTheDamageScissor() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let partial = try MetalRenderer(device: device)
        let reference = try MetalRenderer(device: device)
        try compare { frame in
            let result = try partial.renderEngine.renderOffscreen(frame, commandQueue: partial.commandQueue) { target, commands in
                try partial.encodeUI(frame: frame, into: target, commandBuffer: commands, automaticDamage: true).get()
            }
            return (result, partial.presentedDamageRects())
        } fresh: { frame in
            try reference.renderOffscreen(frame)
        }
    }
    #endif

    private func runtime(_ label: String) -> Runtime<String> {
        let runtime = Runtime(state: label, viewport: Vec2(240, 64), pixelScale: 1) { value, cx in
            let alpha: Float = cx.windowBackdrop() == .blur ? 0.75 : 1
            return el().size(240, 64).bg(Color(r: 0.12, g: 0.14, b: 0.18, a: alpha))
                .child(text(value).color(.white))
        }
        runtime.setTransparent(true)
        runtime.setWindowBackdrop(.blur)
        return runtime
    }

    private func compare(
        render: (RenderFrame) throws -> (Frame, [SIMD4<UInt32>]?),
        fresh: (RenderFrame) throws -> Frame
    ) throws {
        let view = runtime("First frame text")
        let initial = view.renderFrame(at: 0)
        #expect(view.clearColor == .transparent)
        let (before, initialDamage) = try render(initial)
        #expect(initialDamage == nil)
        let (held, _) = try render(view.renderFrame(at: 0.1))
        #expect(held.rgba == before.rgba)
        view.update(at: 0.2) { text, _ in text = "Second" }
        let (after, damage) = try render(view.renderFrame(at: 0.2))
        let reference = try fresh(runtime("Second").renderFrame(at: 0.2))
        #expect(before.rgba != after.rgba)
        #expect(after.rgba == reference.rgba)
        if FrameDamage.wholeFrames {
            #expect(damage == nil)
        } else {
            let rects = try #require(damage)
            #expect(!rects.isEmpty)
            #expect(rects.allSatisfy { $0.z * $0.w < 240 * 64 })
        }
    }
}
