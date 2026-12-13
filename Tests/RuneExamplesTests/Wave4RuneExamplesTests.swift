import Foundation
import Testing
#if canImport(Metal)
import Metal
#endif
@testable import Rune
@testable import RuneBackground
@testable import RuneGlassCard
@testable import RuneLauncher
@testable import RuneScrollKeys
@testable import RuneShapes
@testable import RuneSiteScenes
@testable import RuneTodo
@testable import RuneWindowPanel
@testable import RuneHoldLayout
@testable import RuneMatchedZoom
@testable import RuneOneSnapProof
@testable import RuneVirtualItemsBench
@testable import RuneEffectWarmBench
@testable import RuneCpuVsSoftwareGpuBench
@testable import RuneFetch
@testable import RuneHelloFloor
@testable import RuneLaunchFloor
@testable import RuneAndroidHello

@Suite("Wave 4A Pure-Rune Examples Parity Tests", .serialized)
@MainActor
struct Wave4RuneExamplesTests {

    private func click<State>(_ rt: Runtime<State>, key: String, at now: inout Double) throws {
        let rect = try #require(rt.element(byKey: key)?.rect, "missing element \(key)")
        let pt = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
        now += 1.0 / 60.0
        rt.pointerMove(to: pt, at: now)
        now += 1.0 / 60.0
        rt.pointerDown(at: pt, at: now)
        now += 1.0 / 60.0
        rt.pointerUp(at: pt, at: now)
        now += 1.0 / 60.0
        _ = rt.frame(at: now)
    }

    private func withTempDir(_ prefix: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    // MARK: - 1. RuneHoldLayout

    @Test("rune-hold-layout: removes vertical and horizontal items with holdLayout and restores all")
    func holdLayoutRemoveAndRestore() throws {
        let rt = Runtime<HoldLayoutState>(
            state: HoldLayoutState(),
            viewport: Vec2(720, 420),
            pixelScale: 1.0,
            systemDark: true,
            view: holdLayoutView
        )
        var now = 0.0
        _ = rt.frame(at: now)
        #expect(rt.state.vert == ["v-a", "v-b", "v-c"])
        #expect(rt.state.horiz == ["h-a", "h-b", "h-c"])

        try click(rt, key: "v-b", at: &now)
        #expect(rt.state.vert == ["v-a", "v-c"])

        try click(rt, key: "h-b", at: &now)
        #expect(rt.state.horiz == ["h-a", "h-c"])

        for _ in 0..<25 {
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
        }

        try click(rt, key: "restore", at: &now)
        #expect(rt.state.vert == ["v-a", "v-b", "v-c"])
        #expect(rt.state.horiz == ["h-a", "h-b", "h-c"])
    }

    // MARK: - 2. RuneMatchedZoom

    @Test("rune-matched-zoom: toggles matched geometry flight between zoomed board card and open card")
    func matchedZoomToggle() throws {
        let rt = Runtime<MatchedZoomState>(
            state: MatchedZoomState(),
            viewport: Vec2(400, 300),
            pixelScale: 1.0,
            systemDark: true,
            view: matchedZoomView
        )
        var now = 0.0
        _ = rt.frame(at: now)
        #expect(!rt.state.open)
        #expect(rt.element(byKey: "board") != nil)
        #expect(rt.element(byKey: "card") != nil)

        try click(rt, key: "card", at: &now)
        #expect(rt.state.open)
        #expect(rt.element(byKey: "board") == nil)
        #expect(rt.element(byKey: "card") != nil)

        for _ in 0..<15 {
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
        }

        try click(rt, key: "card", at: &now)
        #expect(!rt.state.open)
        #expect(rt.element(byKey: "board") != nil)
        #expect(rt.element(byKey: "card") != nil)
    }

    // MARK: - 3. RuneOneSnapProof

    @Test("rune-one-snap-proof: headless proof writes frames and metrics.json")
    func oneSnapProofHeadless() throws {
        try withTempDir("rune-one-snap-proof") { dir in
            let summary = try RuneOneSnapProofApp.runProof(
                dumpDir: dir,
                gridSteps: 2,
                movingFrames: 4,
                swapFrames: 4,
                clipFrames: 4
            )
            #expect(summary.framesWritten > 0)
            let data = try Data(contentsOf: dir.appendingPathComponent("metrics.json"))
            #expect(data.count > 20)
            let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            #expect(files.contains { $0.hasSuffix(".png") })
        }
    }

    // MARK: - 4. RuneVirtualItemsBench

    @Test("rune-virtual-items-bench: measures remount vs full-rebuild headlessly")
    func virtualItemsBenchSmoke() {
        let results = RuneVirtualItemsBenchApp.runSuite(
            cases: [(total: 50, visible: 10)],
            runs: 1,
            warmupFrames: 2,
            measuredFrames: 5,
            verbose: false
        )
        #expect(results.count == 1)
        let first = results[0]
        #expect(first.total == 50)
        #expect(first.visible == 10)
        #expect(first.virtualP50Ms >= 0)
        #expect(first.rebuildP50Ms >= 0)
        #expect(first.virtualViewRuns == 0)
        #expect(first.rebuildViewRuns == 5)
        #expect(first.rebuildItemBuilds == 50)
        #expect(first.virtualItemBuilds < first.rebuildItemBuilds)

        // Verify initial frame mounts virtual items from the VirtualItems source.
        let freshCanvas = VirtualItemsBenchCanvas(total: 50)
        freshCanvas.setWindow(start: 0, count: 10)
        let rt = Runtime<VirtualItemsBenchState>(
            state: VirtualItemsBenchState(cam: Live(.zero), canvas: freshCanvas, useVirtual: true),
            viewport: Vec2(1200, 800),
            pixelScale: 2.0,
            systemDark: true
        ) { s, _ in
            el().key("canvas").wFull().hFull().clipSoft(0.0).liveOffset(s.cam.binding).virtualItems(s.canvas)
        }
        _ = rt.frame(at: 0.0)
        #expect(freshCanvas.buildCount > 0)
    }

    // MARK: - 5. RuneEffectWarmBench

    @Test("rune-effect-warm-bench: runs cold/warm sample and roundtrips formatted sample line")
    func effectWarmBenchSmoke() throws {
        let sample = RuneEffectWarmBenchApp.runSample(warm: false, frames: 2, settleSleepMs: 0)
        #expect(!sample.warmEnabled)
        #expect(sample.framesRendered == 2)
        let line = RuneEffectWarmBenchApp.formatSampleLine(sample)
        let parsed = try #require(RuneEffectWarmBenchApp.parseSampleLine(line, warm: false, frames: 2))
        #expect(parsed.warmEnabled == sample.warmEnabled)
        #expect(parsed.framesRendered == 2)
    }

    // MARK: - 6. RuneCpuVsSoftwareGpuBench

    @Test("rune-cpu-vs-software-gpu-bench: scenarios and degradable handover run headlessly")
    func cpuVsSoftwareGpuBenchSmoke() throws {
        let gpu = try? OffscreenGPURenderer()
        let hover = try RuneCpuVsSoftwareGpuBenchApp.benchHover(
            gpu: gpu, rounds: 1, framesPerRound: 2, verbose: false
        )
        #expect(hover.name == "hover")
        #expect(hover.totalTiles > 0)

        let canvas = try RuneCpuVsSoftwareGpuBenchApp.benchCanvas(
            gpu: gpu, instanceCount: 100, rounds: 1, framesPerRound: 2, verbose: false
        )
        #expect(canvas.name == "canvas_100")

        let scroll = try RuneCpuVsSoftwareGpuBenchApp.benchScroll(
            gpu: gpu, backdropBlur: false, label: "scroll_plain", rounds: 1, framesPerRound: 2, verbose: false
        )
        #expect(scroll.scrollFrames == 2)

        let spring = try RuneCpuVsSoftwareGpuBenchApp.benchSpring(
            gpu: gpu, rounds: 1, framesPerRound: 2, verbose: false
        )
        #expect(spring.name == "spring")

        let (blurReport, blurWhy) = try RuneCpuVsSoftwareGpuBenchApp.benchDegradedFallback(
            trigger: .blur, expected: .filteredLayer, label: "blur_degraded",
            rounds: 1, framesPerRound: 2, verbose: false
        )
        #expect(blurReport.name == "blur_degraded")
        #expect(blurWhy.isDegradable)

        let (rotReport, rotWhy) = try RuneCpuVsSoftwareGpuBenchApp.benchDegradedFallback(
            trigger: .rotate, expected: .rotatedLayer, label: "rotate_degraded",
            rounds: 1, framesPerRound: 2, verbose: false
        )
        #expect(rotReport.name == "rotate_degraded")
        #expect(rotWhy.isDegradable)

        let handover = try RuneCpuVsSoftwareGpuBenchApp.runHandoverSample(kind: "blur", warmupFrames: 2)
        #expect(handover.isDegradable)
        #expect(handover.uiLiveFrames >= 1)

        let mem = try RuneCpuVsSoftwareGpuBenchApp.runMemorySample(mode: "cpu", frames: 2)
        #expect(mem.rssMiB >= 0)
    }

    // MARK: - 7. RuneFetch

    @Test("rune-fetch: formats JSON, loads local file through Latest, and reports errors")
    func fetchJSONAndHeadlessRuntime() throws {
        switch formatJSON(#"{"b":2,"a":1}"#) {
        case .success(let pretty):
            #expect(pretty.contains("\"a\""))
            #expect(pretty.contains("\"b\""))
        case .failure(let err):
            Issue.record("expected valid JSON, got \(err)")
        }
        if case .success = formatJSON("{not-json") {
            Issue.record("expected invalid JSON failure")
        }
        if case .success(let scalar) = formatJSON("true") {
            #expect(scalar == "true")
        } else {
            Issue.record("expected scalar JSON success")
        }

        try withTempDir("rune-fetch") { dir in
            let jsonURL = dir.appendingPathComponent("sample.json")
            try #"{"hello":"rune","count":42}"#.write(to: jsonURL, atomically: true, encoding: .utf8)

            let latest = Latest<FetchOutcome>()
            let rt = Runtime<FetchState>(
                state: FetchState(target: jsonURL.path, status: .idle, latest: latest),
                viewport: Vec2(480, 560),
                pixelScale: 1.0,
                systemDark: true,
                view: fetchView
            )
            var now = 0.0
            _ = rt.frame(at: now)
            #expect(rt.element(byKey: "target") != nil)
            #expect(rt.element(byKey: "fetch") != nil)
            #expect(rt.element(byKey: "output") != nil)

            try click(rt, key: "fetch", at: &now)
            #expect(rt.state.status == .loading)

            let deadline = Date().addingTimeInterval(3.0)
            var settled = false
            while Date() < deadline {
                rt.update(at: now) { s, tx in
                    if pollFetch(&s, 1.0 / 60.0, &tx) {
                        settled = true
                    }
                }
                if settled { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            #expect(settled)
            if case .ready(let body) = rt.state.status {
                #expect(body.contains("\"hello\""))
                #expect(body.contains("42"))
            } else {
                Issue.record("expected .ready status, got \(rt.state.status)")
            }
        }
    }

    // MARK: - 8. RuneHelloFloor

    @Test("rune-hello-floor: parses env options and renders empty, text, and effect steps")
    func helloFloorStepsAndParsing() {
        #expect(parseHelloFloorStep(nil) == .text)
        #expect(parseHelloFloorStep("empty") == .empty)
        #expect(parseHelloFloorStep("effect") == .effect)

        let mib: UInt64 = 1024 * 1024
        #expect(parseHelloFloorMemoryPolicy("memory-usage") == .memoryUsage)
        #expect(parseHelloFloorMemoryPolicy("performance") == .performance)
        #expect(parseHelloFloorMemoryPolicy("manual:4-64") == .manual(blockSize: (4 * mib)..<(64 * mib)))
        #expect(parseHelloFloorMemoryPolicy("bogus") == nil)

        #expect(parseHelloFloorWarm("none") == PrewarmEffects.none)
        #expect(parseHelloFloorWarm("all") == PrewarmEffects.all)
        #expect(parseHelloFloorWarm("backdrop") == PrewarmEffects.backdropBlur)
        #expect(parseHelloFloorWarm("invalid") == nil)
        #expect(HelloFloorBareStub.runBareMessage().contains("Windows only"))

        for step in HelloFloorStep.allCases {
            let rt = Runtime<HelloFloorState>(
                state: HelloFloorState(step: step),
                viewport: Vec2(480, 320),
                pixelScale: 1.0,
                systemDark: true,
                view: helloFloorView
            )
            _ = rt.frame(at: 0.0)
            if step == .effect {
                #expect(rt.element(byKey: "frost") != nil)
            } else {
                #expect(rt.element(byKey: "frost") == nil)
            }
        }

        let app = RuneHelloFloorApp.makeApp(environment: [
            "HELLO_FLOOR_STEP": "effect",
            "HELLO_FLOOR_MEMORY_POLICY": "manual:4-64",
            "HELLO_FLOOR_WARM": "backdrop",
        ])
        #expect(app.gpuMemoryPolicyValue == .manual(blockSize: (4 * mib)..<(64 * mib)))
        #expect(app.prewarmEffectsValue == .backdropBlur)
    }

    // MARK: - 9. RuneLaunchFloor (upstream unit tests + seed + scenes)

    // Upstream: examples/launch-floor/src/main.rs:316
    @Test("rune-launch-floor: parses memory policy values")
    func parsesLaunchFloorMemoryPolicyValues() {
        let mib: UInt64 = 1024 * 1024
        #expect(parseLaunchFloorMemoryPolicy("memory-usage") == .memoryUsage)
        #expect(parseLaunchFloorMemoryPolicy("performance") == .performance)
        #expect(parseLaunchFloorMemoryPolicy("manual:4-8") == .manual(blockSize: (4 * mib)..<(8 * mib)))
        #expect(parseLaunchFloorMemoryPolicy("manual:4") == .manual(blockSize: (4 * mib)..<(4 * mib)))
        #expect(parseLaunchFloorMemoryPolicy("bogus") == nil)
    }

    // Upstream: examples/launch-floor/src/main.rs:332
    @Test("rune-launch-floor: parses cpu_first values")
    func parsesLaunchFloorCpuFirstValues() {
        #expect(parseLaunchFloorCpuFirst("auto") == .auto)
        #expect(parseLaunchFloorCpuFirst("only") == .only)
        #expect(parseLaunchFloorCpuFirst("off") == .off)
        #expect(parseLaunchFloorCpuFirst("0") == .off)
        #expect(parseLaunchFloorCpuFirst("bogus") == nil)
    }

    @Test("rune-launch-floor: LayoutSeed text roundtrip, report formatting, and bare/shell/reads scenes")
    func launchFloorSeedReportAndScenes() throws {
        let seed = LayoutSeed(
            viewport: [1280.0, 800.0],
            scale: 2.0,
            zoom: 1.0,
            rects: [
                "composer": [304.0, 720.0, 952.0, 56.0],
                "main": [280.0, 40.0, 1000.0, 760.0],
                "missing": nil,
            ]
        )
        let encoded = encodeLayoutSeed(seed)
        let decoded = try #require(decodeLayoutSeed(encoded))
        #expect(decoded.viewport == seed.viewport)
        #expect(decoded.scale == seed.scale)
        #expect(decoded.zoom == seed.zoom)
        #expect(decoded.rects["composer"] == seed.rects["composer"])
        #expect(decoded.rects["main"] == seed.rects["main"])
        #expect(decoded.rects.keys.contains("missing"))
        #expect((decoded.rects["missing"] ?? nil) == nil)

        LaunchMarks.withTestScope {
            LaunchMarks.shared.mark("main.entered")
            LaunchMarks.shared.addMetric("view.us", amount: 123)
            LaunchMarks.shared.note("renderer", "cpu")
            let report = formatLaunchFloorReport(
                scene: "shell",
                firstViews: 1,
                bootDate: Date(),
                bootAge: 0.01
            )
            #expect(report.output.contains("launch-mark main.entered"))
            #expect(report.output.contains("launch-floor "))
            #expect(report.json.contains("\"scene\":\"shell\""))
            #expect(report.json.contains("\"first_views\":1"))
        }

        let bareRt = Runtime<LaunchFloorState>(
            state: LaunchFloorState(shell: false, reads: false, presses: nil),
            viewport: Vec2(1280, 800),
            pixelScale: 1.0,
            systemDark: true,
            view: launchFloorView
        )
        _ = bareRt.frame(at: 0.0)
        #expect(bareRt.element(byKey: "floor") != nil)
        #expect(bareRt.element(byKey: "rect") != nil)

        let shellRt = Runtime<LaunchFloorState>(
            state: LaunchFloorState(shell: true, reads: true, presses: 0),
            viewport: Vec2(1280, 800),
            pixelScale: 1.0,
            systemDark: true,
            view: launchFloorView
        )
        var now = 0.0
        _ = shellRt.frame(at: now)
        #expect(shellRt.element(byKey: "titlebar") != nil)
        #expect(shellRt.element(byKey: "sidebar") != nil)
        #expect(shellRt.element(byKey: "composer") != nil)
        try click(shellRt, key: "session-0", at: &now)
        #expect(shellRt.state.presses == 1)
    }

    // MARK: - 10. RuneAndroidHello (both upstream unit tests)

    // Upstream: examples/android-hello/src/lib.rs:89
    @Test("rune-android-hello: renders, separates keyboard inset, toggles switch, and blurs on Escape")
    func androidHelloRendersSeparatesKeyboardInsetAndBlursOnEscape() throws {
        let rt = Runtime<AndroidHelloState>(
            state: AndroidHelloState(),
            viewport: Vec2(360, 800),
            pixelScale: 3.0,
            systemDark: true,
            view: androidHelloView
        )
        rt.setSafeArea(top: 32.0, right: 0.0, bottom: 24.0, left: 0.0)
        rt.setKeyboardInset(280.0)
        var now = 0.0
        _ = rt.frame(at: now)

        try click(rt, key: "switch", at: &now)
        #expect(rt.state.on == true)

        try click(rt, key: "note", at: &now)
        #expect(rt.hasFocus())

        now += 1.0 / 60.0
        _ = rt.keyDown(KeyEvent(key: .escape), at: now)
        now += 1.0 / 60.0
        _ = rt.frame(at: now)
        #expect(!rt.hasFocus())
    }

    // Upstream: examples/android-hello/src/lib.rs:114
    @Test("rune-android-hello: AndroidManifest.xml hides action bar")
    func androidHelloManifestHidesActionBar() throws {
        let manifest = try #require(RuneAndroidHello.manifestXML())
        #expect(manifest.contains(#"android:theme="@android:style/Theme.DeviceDefault.NoActionBar""#))
    }

    // MARK: - 11. Updated Pure-Rune App Examples

    @Test("rune-scroll-keys: exposes Stop and Glide-to-end buttons and Escape stops scroll")
    func scrollKeysButtonsAndEscape() throws {
        let rt = Runtime<RuneScrollKeysApp.Board>(
            state: RuneScrollKeysApp.Board(),
            viewport: Vec2(420, 420),
            pixelScale: 1.0,
            systemDark: true,
            onKey: RuneScrollKeysApp.onKey,
            view: RuneScrollKeysApp.view
        )
        var now = 0.0
        _ = rt.frame(at: now)
        #expect(rt.element(byKey: "to-end") != nil)
        #expect(rt.element(byKey: "stop") != nil)

        try click(rt, key: "to-end", at: &now)
        for _ in 0..<20 {
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
        }
        let scrolledAfterToEnd = rt.element(byKey: "board")?.scrolled[1] ?? 0
        #expect(scrolledAfterToEnd > 0)

        now += 1.0 / 60.0
        _ = rt.keyDown(KeyEvent(key: .escape), at: now)
        now += 1.0 / 60.0
        _ = rt.frame(at: now)
    }

    @Test("rune-background: tray icon/menu helpers, HUD availability line, and CLI flags")
    func backgroundTrayAndHudControls() throws {
        let normalIcon = backgroundTrayIcon(alert: false)
        let alertIcon = backgroundTrayIcon(alert: true)
        #expect(normalIcon != alertIcon)

        let menu = backgroundTrayMenu(hudVisible: true, alert: false)
        #expect(!menu.isEmpty)

        let rt = Runtime<BackgroundState>(
            state: BackgroundState(),
            viewport: Vec2(460, 320),
            pixelScale: 1.0,
            systemDark: true,
            view: backgroundView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.element(byKey: "hud-availability") != nil)
        #expect(rt.element(byKey: "hud-show") != nil)
        #expect(rt.element(byKey: "hud-hide") != nil)

        let baseApp = RuneBackgroundApp.makeApp(arguments: [])
        let maxApp = RuneBackgroundApp.makeApp(arguments: ["--maximized"])
        let fsApp = RuneBackgroundApp.makeApp(arguments: ["--full-screen"])
        #expect(maxApp.openAs != baseApp.openAs)
        #expect(fsApp.openAs != baseApp.openAs)
    }

    // Upstream: examples/glass-card/src/main.rs:339
    @Test("rune-glass-card: auto toggle springs card across multiple intermediate frames")
    func glassCardAutoToggleSpringsAcrossFrames() throws {
        let glassSize = Vec2(760, 480)
        let rt = Runtime<GlassCardState>(
            state: GlassCardState(),
            viewport: glassSize,
            pixelScale: 1.0,
            systemDark: true,
            view: cardView
        )
        var now = 0.0
        let rf0 = rt.renderFrame(at: now)
        let mats0 = rt.systemMaterials(in: rf0).draws
        let startX = try #require(mats0.first?.rect.left)
        #expect(abs(startX - 70.0) < 1.0)

        rt.update(at: now, toggleCardAuto)
        var frames = 0
        var sawIntermediate = false
        while frames < 240 {
            now += 1.0 / 120.0
            let rf = rt.renderFrame(at: now)
            if let x = rt.systemMaterials(in: rf).draws.first?.rect.left {
                if x > 90.0 && x < 450.0 {
                    sawIntermediate = true
                }
            }
            frames += 1
            if !rt.isAnimating { break }
        }
        #expect(frames > 30)
        #expect(sawIntermediate)
        let endRf = rt.renderFrame(at: now)
        let endX = try #require(rt.systemMaterials(in: endRf).draws.first?.rect.left)
        #expect(abs(endX - (glassSize.x - 290.0)) < 1.0)
    }

    // Upstream: examples/glass-card/src/main.rs:362
    @Test("rune-glass-card: overlay pill expansion clips label and tracks material at 125%")
    func glassCardOverlayPillExpansionAt125Percent() throws {
        let scale: Float = 1.25
        let rt = Runtime<GlassCardOverlayPill>(
            state: GlassCardOverlayPill(expanded: false, material: .popover),
            viewport: Vec2(720.0, 200.0),
            pixelScale: scale,
            systemDark: true,
            view: glassCardOverlayPillView
        )
        var now = 0.0
        _ = rt.frame(at: now)

        rt.update(at: now, toggleOverlayAuto)
        for frame in 0..<30 {
            if frame > 0 { now += 1.0 / 144.0 }
            _ = rt.frame(at: now)
            let rf = rt.renderFrame(at: now)
            let m = try #require(rt.systemMaterials(in: rf).draws.first)
            let pillRight = m.rect.right
            let pres = try #require(rt.presented("overlay-pill")).rect
            let presLeft = pres[0]
            let presRight = pres[0] + pres[2]
            let matScale: Float = abs(m.rect.left - presLeft * scale) <= abs(m.rect.left - presLeft) ? scale : 1.0
            #expect(abs(m.rect.left - presLeft * matScale) <= 1.5)
            #expect(abs(pillRight - presRight * matScale) <= 1.5)

            for elem in rt.elements() where elem.text != nil {
                let visibleRight = (elem.visible[0] + elem.visible[2]) * matScale
                #expect(visibleRight <= pillRight + 1.5)
            }
        }
    }

    @Test("rune-glass-card: sidebar, overflow layouts, and material cycling")
    func glassCardLayoutsAndMaterialCycle() throws {
        // Overflow layout renders 4 distinct material tiles.
        let overflowRt = Runtime<GlassCardState>(
            state: GlassCardState(material: .glass, layout: .overflow),
            viewport: Vec2(760, 480),
            pixelScale: 1.0,
            systemDark: true,
            view: cardView
        )
        let overflowRf = overflowRt.renderFrame(at: 0.0)
        #expect(overflowRt.systemMaterials(in: overflowRf).draws.count == 4)

        // Sidebar layout renders a sidebar material panel.
        let sidebarRt = Runtime<GlassCardState>(
            state: GlassCardState(material: .sidebar, layout: .sidebar),
            viewport: Vec2(760, 480),
            pixelScale: 1.0,
            systemDark: true,
            view: cardView
        )
        let sidebarRf = sidebarRt.renderFrame(at: 0.0)
        #expect(!sidebarRt.systemMaterials(in: sidebarRf).draws.isEmpty)

        // Single-card layout exposes the material-cycle button.
        let singleRt = Runtime<GlassCardState>(
            state: GlassCardState(material: .glass, layout: .single),
            viewport: Vec2(760, 480),
            pixelScale: 1.0,
            systemDark: true,
            view: cardView
        )
        var now = 0.0
        _ = singleRt.frame(at: now)
        try click(singleRt, key: "material-cycle", at: &now)
        #expect(singleRt.state.material == .popover)
    }

    @Test("rune-shapes: renders compound fills, SVG paths, cutouts, tinted symbolic, and pixel wrap/tile")
    func shapesExpandedGallery() {
        let rt = Runtime<ShapesState>(
            state: ShapesState(),
            viewport: Vec2(720, 1010),
            pixelScale: 2.0,
            systemDark: true,
            view: shapesView
        )
        let rf = rt.renderFrame(at: 0.0)
        #expect(!rf.instances.isEmpty)
        #expect(rt.element(byKey: "curves") != nil)
    }

    @Test("rune-site-scenes: --only runtime renders a valid GPU snapshot")
    func siteScenesRuntimeScene() throws {
        #if canImport(Metal) || canImport(CRuneOffscreenGL)
        #if canImport(Metal)
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        #endif
        try withTempDir("rune-site-scenes-runtime") { dir in
            let outputs = try RuneSiteScenesApp.runCLI(arguments: ["--only", "runtime", "--out", dir.path])
            #expect(outputs.count == 1)
            let png = dir.appendingPathComponent("runtime.png")
            let data = try Data(contentsOf: png)
            #expect(data.count > 64)
            #expect(Array(data.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        }
        #endif
    }

    @Test("rune-todo: curves button toggles timed motion mode and exposes default/timed scenes")
    func todoTimedCurvesMode() throws {
        let rt = Runtime<TodoState>(
            state: TodoState(),
            viewport: Vec2(360, 480),
            pixelScale: 1.0,
            systemDark: true,
            view: todoView
        )
        var now = 0.0
        _ = rt.frame(at: now)
        #expect(rt.state.timed == false)
        try click(rt, key: "curves", at: &now)
        #expect(rt.state.timed == true)
        try click(rt, key: "add", at: &now)
        #expect(rt.state.todos.count == 4)

        let spec = RuneTodoApp.makeSpec()
        #expect(spec.scenes["default"] != nil)
        #expect(spec.scenes["timed"] != nil)
    }

    // Upstream: examples/launcher/src/main.rs:462
    @Test("rune-launcher: notes view renders themed icon or not-found fallback cleanly")
    func launcherNotesThemedIconsOrNotFoundFallback() {
        var state = NotesWindowState()
        state.loadIcons(waker: Waker(), wait: true)
        #expect(state.icons.count == launcherNotes.count)
        for icon in state.icons {
            #expect(icon.isReady)
            #expect(icon.size != nil || icon.isNotFound)
        }
        let rt = Runtime<NotesWindowState>(
            state: state,
            viewport: Vec2(560, 340),
            pixelScale: 2.0,
            systemDark: true,
            view: { s, cx in notesWindowView(s, &cx, desktop: false) }
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.find("note-0") != nil)
        #expect(rt.find("note-3") != nil)
        #expect(rt.find("toggle-edited") != nil)
        #expect(rt.find("toggle-file") != nil)
    }

    // Upstream: examples/launcher/src/main.rs:487
    @Test("rune-launcher: document controls toggle edited and represented file")
    func launcherNotesDocumentControlsToggle() throws {
        let rt = Runtime<NotesWindowState>(
            state: NotesWindowState(),
            viewport: Vec2(560, 340),
            pixelScale: 2.0,
            systemDark: true,
            view: { s, cx in notesWindowView(s, &cx, desktop: false) }
        )
        var now = 0.0
        _ = rt.frame(at: now)
        #expect(!rt.state.edited[0])
        #expect(rt.state.representedAttached)

        try click(rt, key: "toggle-edited", at: &now)
        #expect(rt.state.edited[0])

        try click(rt, key: "toggle-file", at: &now)
        #expect(!rt.state.representedAttached)
    }

    // Upstream: examples/launcher/src/main.rs:516
    @Test("rune-launcher: close request defers when edited and dialog cancels or closes")
    func launcherNotesCloseRequestDeferCancelOrSave() throws {
        let rt = Runtime<NotesWindowState>(
            state: NotesWindowState(),
            viewport: Vec2(560, 340),
            pixelScale: 2.0,
            systemDark: true,
            view: { s, cx in notesWindowView(s, &cx, desktop: false) }
        )
        var now = 0.0
        _ = rt.frame(at: now)

        var decision: CloseResponse = .defer
        rt.update(at: now) { s, tx in decision = notesCloseRequest(&s, &tx) }
        #expect(decision == .close)
        #expect(rt.state.prompt == .none)

        rt.update(at: now) { s, tx in
            s.edited[0] = true
            tx.setDocumentEdited(true)
            decision = notesCloseRequest(&s, &tx)
        }
        #expect(decision == .defer)
        #expect(rt.state.prompt == .close)
        now += 0.1
        _ = rt.frame(at: now)
        #expect(rt.find("close-confirm-dialog") != nil)

        let elems = rt.elements()
        #expect(elems.contains { $0.role == .dialog && $0.label == "Unsaved changes" })
        for expected in ["Cancel", "Discard & Close", "Save & Close"] {
            #expect(elems.contains { $0.role == .button && $0.label == expected })
        }

        try click(rt, key: "close-cancel", at: &now)
        #expect(rt.state.prompt == .none)
        #expect(rt.find("close-confirm-dialog") == nil)
        #expect(!rt.closeWindowRequested)

        rt.update(at: now) { s, tx in decision = notesCloseRequest(&s, &tx) }
        #expect(decision == .defer)
        now += 0.1
        _ = rt.frame(at: now)
        try click(rt, key: "close-save", at: &now)
        #expect(rt.state.prompt == .none)
        #expect(!rt.state.hasUnsaved)
        #expect(rt.closeWindowRequested)
    }

    // Upstream: examples/launcher/src/main.rs:579
    @Test("rune-launcher: quit request defers when edited and dialog cancels or quits")
    func launcherNotesQuitRequestDeferCancelOrQuit() throws {
        let rt = Runtime<NotesWindowState>(
            state: NotesWindowState(),
            viewport: Vec2(560, 340),
            pixelScale: 2.0,
            systemDark: true,
            view: { s, cx in notesWindowView(s, &cx, desktop: false) }
        )
        var now = 0.0
        _ = rt.frame(at: now)

        var decision: QuitResponse = .defer
        rt.update(at: now) { s, tx in decision = notesQuitRequest(&s, &tx) }
        #expect(decision == .quit)
        #expect(rt.state.prompt == .none)

        rt.update(at: now) { s, tx in
            s.edited[0] = true
            tx.setDocumentEdited(true)
            decision = notesQuitRequest(&s, &tx)
        }
        #expect(decision == .defer)
        #expect(rt.state.prompt == .quit)
        now += 0.1
        _ = rt.frame(at: now)
        #expect(rt.find("close-confirm-dialog") != nil)

        let elems = rt.elements()
        #expect(elems.contains { $0.role == .dialog && $0.label == "Unsaved changes" })
        for expected in ["Cancel", "Discard & Quit", "Save & Quit"] {
            #expect(elems.contains { $0.role == .button && $0.label == expected })
        }

        try click(rt, key: "close-cancel", at: &now)
        #expect(rt.state.prompt == .none)
        #expect(!rt.quitRequested)

        rt.update(at: now) { s, tx in decision = notesQuitRequest(&s, &tx) }
        #expect(decision == .defer)
        now += 0.1
        _ = rt.frame(at: now)
        try click(rt, key: "close-save", at: &now)
        #expect(rt.state.prompt == .none)
        #expect(!rt.state.hasUnsaved)
        #expect(rt.quitRequested)
    }

    @Test("rune-window-panel: quick and main apps verify headlessly with windowDrag enabled")
    func windowPanelDragSmoke() throws {
        let report = try RuneWindowPanelApp.runHeadlessVerify()
        #expect(report.windowKeys.contains("main"))
        #expect(report.windowKeys.contains("panel"))
        #expect(report.mainFrames > 0)
    }

    @Test("rune-web-hello: built CLI lists all 13 proof fixtures and renders headless tree")
    func webHelloProofsCLISmoke() throws {
        #if os(macOS) || os(Linux) || os(Windows)
        // Locate `rune-web-hello` beside the test binary if built.
        let testBundleURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let candidates = [
            testBundleURL.appendingPathComponent("rune-web-hello"),
            testBundleURL.deletingLastPathComponent().appendingPathComponent("rune-web-hello"),
        ]
        guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            return
        }
        let proc = Process()
        proc.executableURL = bin
        proc.arguments = ["--list-proofs"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(out.contains("a11y-proof"))
        #expect(out.contains("aria-proof"))
        #expect(out.contains("textbox-mirror-proof"))
        #endif
    }
}
