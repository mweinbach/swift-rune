import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

@Suite("Phase 2 Hot Shaders, Themes, Images, Fonts & Playground Knobs", .serialized)
struct HotReloadPhase2Tests {
    private struct EmptyState {}

    @Test("HotThemeLoader watches theme.json, updates on valid save, and keeps last-good theme on invalid JSON")
    func hotThemeLoaderValidAndInvalidFallback() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-hot-theme-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let themeURL = dir.appendingPathComponent("theme.json")
        try Data("""
        { "dark": { "accent": "#11aa22" }, "light": { "accent": "#11aa22" } }
        """.utf8).write(to: themeURL)

        final class Results: @unchecked Sendable {
            let lock = NSLock()
            var items: [Result<JsonTheme, HotBuildError>] = []
            func append(_ r: Result<JsonTheme, HotBuildError>) {
                lock.lock(); items.append(r); lock.unlock()
            }
            func snapshot() -> [Result<JsonTheme, HotBuildError>] {
                lock.lock(); defer { lock.unlock() }; return items
            }
        }
        let results = Results()
        let loader = try HotThemeLoader(url: themeURL, dark: true, debounceMs: 20) { r in
            results.append(r)
        }
        defer { loader.stop() }

        #expect(loader.theme != nil)
        #expect(loader.error == nil)

        try await Task.sleep(for: .milliseconds(80))

        // Write invalid JSON -> must report HotBuildError AND keep previous working theme
        try Data("{ invalid json !!!".utf8).write(to: themeURL)
        let errDeadline = Date().addingTimeInterval(2.0)
        while Date() < errDeadline, loader.error == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(loader.error != nil)
        #expect(loader.theme != nil) // last-good theme preserved!

        // Write valid updated JSON -> clears error and updates theme
        try Data("""
        { "dark": { "accent": "#ff2233" }, "light": { "accent": "#ff2233" } }
        """.utf8).write(to: themeURL)
        let okDeadline = Date().addingTimeInterval(2.0)
        while Date() < okDeadline, loader.error != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(loader.error == nil)
        #expect((loader.theme?["accent"]?.r ?? 0) > 0.9)
    }

    @Test("ImageCache.reloadFile updates live Pixels generation in-place and preserves pixels on bad data")
    func imageCacheReloadFileInPlace() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-hot-img-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let imgURL = dir.appendingPathComponent("swatch.png")
        let redFrame = Frame(width: 4, height: 4, rgba: Array(repeating: [255, 0, 0, 255], count: 16).flatMap { $0 })
        try redFrame.writePNG(to: imgURL)

        let cache = ImageCache()
        let handle = cache.url(imgURL.path, sizePt: 4, scale: 1)
        let waitRes = handle.wait(timeout: 2.0)
        if case .failure(let err) = waitRes {
            Issue.record("Initial image load failed: \(err)")
            return
        }
        let genBefore = handle.pixels.generation

        // Replace with blue PNG on disk and reload
        let blueFrame = Frame(width: 4, height: 4, rgba: Array(repeating: [0, 0, 255, 255], count: 16).flatMap { $0 })
        try blueFrame.writePNG(to: imgURL)

        let reloadOk = cache.reloadFile(imgURL)
        switch reloadOk {
        case .success(let count):
            #expect(count == 1)
        case .failure(let err):
            Issue.record("reloadFile failed: \(err)")
        }
        #expect(handle.pixels.generation > genBefore)

        // Corrupt the file on disk -> reloadFile returns failure while keeping last good pixels!
        try Data("not a png".utf8).write(to: imgURL)
        let genGood = handle.pixels.generation
        let reloadBad = cache.reloadFile(imgURL)
        if case .success = reloadBad {
            Issue.record("Expected failure on corrupt PNG")
        }
        #expect(handle.pixels.generation == genGood)
    }

    @Test("GlyphAtlas.resetAll and OutlineStore.reset bump generations and clear caches")
    func glyphAtlasAndOutlineStoreReset() {
        let atlas = GlyphAtlas()
        let gen0 = atlas.generation
        atlas.resetAll()
        #expect(atlas.generation > gen0)

        let outline = OutlineStore()
        let oGen0 = outline.generation
        outline.reset()
        #expect(outline.generation > oGen0)
    }

    #if canImport(Metal)
    @Test("HotPipeline compile-before-swap keeps active Metal PSO on shader syntax error")
    func hotPipelineCompileBeforeSwap() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let hp = HotPipeline(label: "test-hot-shader")

        let goodMSL = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 v_main(uint vid [[vertex_id]]) {
            float2 p = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
            return float4(p, 0.0, 1.0);
        }
        fragment float4 f_main() {
            return float4(1.0, 0.0, 0.0, 1.0);
        }
        """
        let r1 = hp.reloadRender(
            source: goodMSL,
            vertexFunction: "v_main",
            fragmentFunction: "f_main",
            pixelFormat: .bgra8Unorm,
            device: device
        )
        guard case .success(let pso1) = r1 else {
            Issue.record("Expected initial Metal shader compile to succeed")
            return
        }
        #expect(hp.generation == 1)
        #expect(hp.lastError == nil)

        // Broken MSL must fail while preserving pso1!
        let badMSL = "this is not valid metal syntax ;;;"
        let rBad = hp.reloadRender(
            source: badMSL,
            vertexFunction: "v_main",
            fragmentFunction: "f_main",
            pixelFormat: .bgra8Unorm,
            device: device
        )
        if case .success = rBad {
            Issue.record("Expected broken MSL to fail compilation")
        }
        #expect(hp.lastError != nil)
        #expect(hp.generation == 1)
        #expect(hp.renderPipeline === pso1)

        // Fixed MSL swaps in a new pipeline and clears error
        let goodMSL2 = goodMSL.replacingOccurrences(of: "1.0, 0.0, 0.0", with: "0.0, 1.0, 0.0")
        let r2 = hp.reloadRender(
            source: goodMSL2,
            vertexFunction: "v_main",
            fragmentFunction: "f_main",
            pixelFormat: .bgra8Unorm,
            device: device
        )
        guard case .success(let pso2) = r2 else {
            Issue.record("Expected second Metal shader compile to succeed")
            return
        }
        #expect(hp.generation == 2)
        #expect(hp.lastError == nil)
        #expect(hp.renderPipeline === pso2)
    }
    #endif

    @Test("PlaygroundHost.knobs populate PlaygroundLive inspector and drive stage control values")
    func playgroundHostKnobsWiredToLiveStage() throws {
        let host = PlaygroundHost<EmptyState>()
            .knob(.toggle(id: "compact", label: "Compact", defaultValue: false))
            .knob(.slider(id: "pad", label: "Padding", min: 0, max: 32, step: 2, defaultValue: 12))
            .knob(.choice(id: "mode", label: "Mode", options: ["A", "B"], defaultIndex: 1))
            .story(PlaygroundStory<EmptyState>(path: "Demo/Card") { _, controls, _ in
                let isCompact = controls.bool("compact")
                let pad = Int(controls.float("pad"))
                let mode = controls.choiceIndex("mode")
                return text("c=\(isCompact),p=\(pad),m=\(mode)").key("readout")
            })
        host.open()

        let app = App("test", init: { EmptyState() }) { _, _ in el() }.playground(host)
        let rt = app.makeRuntime(viewport: Vec2(1000, 700))
        _ = try PlaygroundAttach.attach(
            runtime: rt,
            host: host,
            scenes: [:],
            sceneOrder: [],
            makeState: { EmptyState() },
            open: nil,
            openRequested: true,
            variant: nil,
            windowed: false
        )
        _ = rt.frame(at: 0.0)

        #expect(rt.element(byKey: "playground-knobs") != nil)
        #expect(rt.element(byKey: "pg-knob-compact") != nil)
        #expect(rt.element(byKey: "readout")?.text == "c=false,p=12,m=1")

        // Click the toggle knob -> stage readout updates live!
        if let toggleEl = rt.element(byKey: "pg-knob-compact") {
            let cx = toggleEl.rect[0] + toggleEl.rect[2] * 0.5
            let cy = toggleEl.rect[1] + toggleEl.rect[3] * 0.5
            rt.pointerMove(to: Vec2(cx, cy), at: 0.1)
            rt.pointerDown(at: Vec2(cx, cy), at: 0.11)
            rt.pointerUp(at: Vec2(cx, cy), at: 0.12)
            _ = rt.frame(at: 0.13)
        }
        #expect(rt.element(byKey: "readout")?.text == "c=true,p=12,m=1")
    }
}
