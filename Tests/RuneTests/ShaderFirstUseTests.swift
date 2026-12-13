import Testing
@testable import Rune

@Suite("Optional shader first use")
struct ShaderFirstUseTests {
    @Test func normalizedBuiltinIDs() {
        #expect(builtinWgslHash("") == "af1349b9f5f9a1a6a0404dea36dcc949")
        #expect(builtinWgslHash("abc") == "6437b3ac38465133ffb63b75273a8db5")
        #expect(builtinWgslHash("ab\r\nfoo\r\n") == builtinWgslHash("ab\nfoo\n"))
        #expect(builtinWgslHash("a\rb") != builtinWgslHash("a\nb"))
    }

    @MainActor @Test func eachOptionalProgramBuildsAndLeavesTheDeviceUsable() throws {
        let gpu: OffscreenGPURenderer
        do { gpu = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let flat = RenderFrame(width: 4, height: 4, instances: [
            RenderInstance(rect: [0, 0, 4, 4], fill: [1, 0, 1, 1], params: [0, KIND_RECT, 0.5, 1])
        ])
        for _ in 0..<2 {
            let times = try gpu.firstUseMs()
            #expect(times.map { $0.0 } == ["backdrop_blur", "layer_blur", "blur_atlas", "video", "alpha"])
            #expect(times.allSatisfy { $0.1 >= 0 && $0.1.isFinite })
            let frame = try gpu.renderOffscreen(flat)
            #expect(frame.pixel(x: 1, y: 1) == [255, 0, 255, 255])
        }
        #if canImport(Metal)
        #expect(gpu.precompiledMisses != nil)
        #else
        #expect(gpu.precompiledMisses == nil)
        #endif
    }
}
