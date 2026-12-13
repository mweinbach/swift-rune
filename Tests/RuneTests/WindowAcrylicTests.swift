import Testing
import RuneMotion
@testable import Rune

@Suite("Windows per-element material transitions")
struct WindowAcrylicTests {
    @Test func nativeChildReservesTheLowerCompositionTarget() {
        var inputs = WindowsMaterialInputs()
        #expect(isWindowsMaterialEligible(inputs))
        inputs.hasNativeViews = true
        #expect(!isWindowsMaterialEligible(inputs))
        inputs.hasNativeViews = false
        inputs.compositionTopmost = true
        #expect(!isWindowsMaterialEligible(inputs))
        inputs.compositionTopmost = false
        inputs.windowBackdrop = .acrylic
        #expect(!isWindowsMaterialEligible(inputs))
        inputs.windowBackdrop = .none
        #expect(isWindowsMaterialEligible(inputs))
    }

    @Test func recomposePreservesTheAuthoredTintAndDoesNotPollTwice() throws {
        var commits = 0
        var polls = 0
        let rt = Runtime<Void>(state: (), viewport: Vec2(192, 60), pixelScale: 2) { _, _ in
            commits += 1
            return el().size(192, 60)
                .child(el().absolute(x: 4, y: 6).size(36, 40).rounded(8).systemMaterial(.glass))
                .child(el().absolute(x: 52, y: 6).size(36, 40).bg(.white).systemMaterial(.sidebar))
                .child(el().absolute(x: 100, y: 6).size(36, 40)
                    .bg(Color(r: 0.1, g: 0.3, b: 0.7, a: 0.25)).systemMaterial(.popover))
                .child(el().absolute(x: 148, y: 6).size(36, 40).bg(.white).opacity(0.5).systemMaterial(.glass))
        }
        rt.poll = { _, _, _ in polls += 1; return false }
        rt.clearColor = .transparent
        rt.tracksWindowsMaterials = true
        let fallback = rt.renderFrame(at: 0.25)
        #expect(fallback.materials.map(\.windowsBackdrop) == [true, false, true, true])
        #expect(fallback.materials.map(\.rect.left) == [8, 104, 200, 296])
        let before = (commits, polls)
        #expect(before.0 == 1)
        #expect(before.1 == 1)
        func fills(_ frame: RenderFrame) -> [Float: SIMD4<Float>] {
            var values: [Float: SIMD4<Float>] = [:]
            for item in frame.instances where item.params.y == KIND_RECT && item.rect.z == 72 && item.fill.w > 0 {
                values[item.rect.x] = item.fill
            }
            return values
        }
        let first = fills(fallback)
        #expect(first.count == 4)
        #expect(abs((first[8]?.w ?? 0) - 0.94) < 0.001)
        #expect(first[200]?.w == 0.25)
        rt.windowsAcrylicMaterials = true
        let active = try #require(rt.repaintWindowMaterials())
        #expect(active.materials == fallback.materials)
        #expect(rt.systemMaterials() == fallback.materials)
        var expected = first
        expected.removeValue(forKey: 8)
        #expect(fills(active) == expected)
        rt.windowsAcrylicMaterials = false
        let restored = try #require(rt.repaintWindowMaterials())
        #expect(fills(restored) == first)
        #expect(restored.materials == fallback.materials)
        #expect(commits == before.0)
        #expect(polls == before.1)
    }

    @Test func cpuAndNonWindowsFramesDoNotRequestVisuals() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(80, 60)) { _, _ in
            el().size(80, 60).systemMaterial(.sidebar)
        }
        let plain = rt.renderFrame(at: 0)
        #expect(plain.materials.map(\.windowsBackdrop) == [false])
        rt.tracksWindowsMaterials = true
        rt.setMaxNativeMaterials(0)
        let capped = rt.renderFrame(at: 0.5)
        #expect(capped.materials.isEmpty)
        #expect(capped.instances.contains { $0.params.y == KIND_RECT && $0.fill.w > 0 })
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test @MainActor func aLiveRendererSwitchesOnlyTheBackdropPixels() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(72, 32), pixelScale: 1) { _, _ in
            el().size(72, 32)
                .child(el().absolute(x: 2, y: 2).size(28, 28).systemMaterial(.glass))
                .child(el().absolute(x: 40, y: 2).size(28, 28)
                    .bg(Color(r: 0.7, g: 0.3, b: 0.1, a: 0.5)).systemMaterial(.popover))
        }
        rt.tracksWindowsMaterials = true
        rt.clearColor = .transparent
        try withTestGLTarget { renderer, capture in
            let initial = renderer.frame(rt, at: 0)
            let fallback = try capture(72, 32) { try renderer.draw(initial) }
            rt.windowsAcrylicMaterials = true
            let changed = try #require(renderer.repaintMaterials(rt))
            let active = try capture(72, 32) { try renderer.draw(changed) }
            #expect(abs(Int(fallback.pixel(x: 16, y: 16).w) - 240) <= 1)
            #expect(active.pixel(x: 16, y: 16).w == 0)
            #expect(active.pixel(x: 54, y: 16) == fallback.pixel(x: 54, y: 16))
            #expect(abs(Int(active.pixel(x: 54, y: 16).w) - 128) <= 1)
            rt.windowsAcrylicMaterials = false
            let reverted = try #require(renderer.repaintMaterials(rt))
            let restored = try capture(72, 32) { try renderer.draw(reverted) }
            #expect(restored.pixel(x: 16, y: 16) == fallback.pixel(x: 16, y: 16))
        }
    }
    #endif
}
