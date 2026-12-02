import Foundation
import Testing
@testable import Rune
import RuneRef

@Suite("Phase 4 Live Visual Diff, Multi-Axis Matrix, Inspector & QA Gates")
@MainActor
struct PlaygroundWorkbenchTests {

    private struct DemoState: Sendable {
        var accent: Color = Color.srgb(0.18, 0.48, 0.92)
        var title: String = "Launch"
        var duplicateKeys: Bool = false
        var unlabeledButton: Bool = false
        var lowContrast: Bool = false
        var overlapChrome: Bool = false
    }

    private func demoView(_ state: DemoState, _ cx: inout Cx<DemoState>) -> El<DemoState> {
        let t = Tok.theme(dark: cx.systemDark)
        var root: El<DemoState> = col()
            .key("demo-root")
            .wFull()
            .hFull()
            .bg(t.bg)

        if state.overlapChrome {
            root = root.child(
                row()
                    .key("bad-chrome-btn")
                    .absolute(x: 8, y: 6)
                    .size(48, 22)
                    .bg(state.accent)
                    .role(.button)
                    .label("Overlap")
                    .child(text("X").color(.white))
            )
        }

        var content: El<DemoState> = col()
            .key("demo-body")
            .p(20)
            .gap(12)
            .child(
                row()
                    .key("hero-btn")
                    .size(160, 44)
                    .center()
                    .rounded(8)
                    .bg(state.accent)
                    .role(.button)
                    .label(state.unlabeledButton ? "" : state.title)
                    .child(
                        text(state.title)
                            .key("hero-label")
                            .color(state.lowContrast ? state.accent : .white)
                    )
            )

        if state.duplicateKeys {
            content = content
                .child(el().key("dup-item").size(40, 20).bg(t.card))
                .child(el().key("dup-item").size(40, 20).bg(t.card))
        }

        return root.child(content)
    }

    @Test("VisualDiff compares frames with PSNR, OKLab ΔE heatmap, composites, and click-to-blame")
    func visualDiffAndClickToBlame() throws {
        let rt1 = Runtime<DemoState>(
            state: DemoState(accent: Color.srgb(0.12, 0.42, 0.90)),
            viewport: Vec2(240, 140),
            pixelScale: 1,
            systemDark: true,
            view: demoView
        )
        let (_, frame1) = try rt1.renderFrameOffscreen(at: 0)

        // Identical frame passes with 0% diff and maxΔE == 0.
        let same = VisualDiff.compare(expected: frame1, actual: frame1)
        #expect(same.report.passed)
        #expect(same.report.differingPixels == 0)
        #expect(same.report.maxDeltaE == 0)

        // Mutate button fill color -> diff catches pixels, OKLab ΔE > 0, click-to-blame identifies hero-btn.
        let rt2 = Runtime<DemoState>(
            state: DemoState(accent: Color.srgb(0.92, 0.20, 0.25)),
            viewport: Vec2(240, 140),
            pixelScale: 1,
            systemDark: true,
            view: demoView
        )
        let (scene2, frame2) = try rt2.renderFrameOffscreen(at: 0)

        let diffState = PlaygroundVisualDiffState()
        diffState.pinBaseline(frame1)
        let res = try #require(diffState.updateActual(frame2, scene: scene2))
        #expect(!res.report.passed)
        #expect(res.report.differingPixels > 100)
        #expect(res.report.maxDeltaE > 0.1)
        #expect(res.report.psnr < 40.0)
        #expect(res.magentaFrame.width == 240 && res.heatmapFrame.height == 140)

        // All 5 interactive diff composite modes produce valid frames.
        for mode in VisualDiffMode.allCases {
            diffState.mode = mode
            let comp = try #require(diffState.currentCompositeFrame())
            if mode == .sideBySide {
                #expect(comp.width == 240 * 2 + 2)
            } else {
                #expect(comp.width == 240)
            }
            #expect(comp.height == 140)
        }

        // Click-to-blame inside hero-btn (rect starts at (20, 20), size 160x44).
        let blame = try #require(diffState.blamePixel(
            x: 35,
            y: 32,
            scene: scene2,
            elements: rt2.elements(),
            pixelScale: 1.0
        ))
        #expect(blame.elementKey == "hero-btn" || blame.elementKey == "hero-label")
        #expect(blame.primitiveIndex != nil)
        #expect(blame.deltaE > 0.1)

        // Accept golden writes PNG atomically and clears diff to 0%.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("rune_gold_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let goldenURL = tmpDir.appendingPathComponent("hero.png")
        try diffState.acceptGolden(to: goldenURL)
        #expect(FileManager.default.fileExists(atPath: goldenURL.path))
        #expect(diffState.lastResult?.report.passed == true)
        #expect(diffState.lastResult?.report.differingPixels == 0)
    }

    @Test("Multi-axis visual matrix evaluates Light/Dark × Viewports × LTR/RTL × FontScale with pixel previews and diffs")
    func multiAxisVisualMatrix() throws {
        let host = PlaygroundHost<DemoState>()
        host.story(PlaygroundStory<DemoState>(path: "Buttons/Hero") { state, _, cx in
            self.demoView(state, &cx)
        })

        let axes = PlaygroundMatrixAxes(
            themes: [false, true],
            viewports: [
                ViewportPreset(name: "Compact", size: Vec2(220, 120)),
                ViewportPreset(name: "Wide", size: Vec2(360, 140)),
            ],
            directions: [.ltr, .rtl],
            fontScales: [1.0, 1.25],
            reduceMotions: [false],
            renderPixels: true
        )
        let tiles = host.evaluateVisualMatrix(initialState: { DemoState() }, axes: axes)
        // 1 story * 2 viewports * 2 themes * 2 dirs * 2 scales = 16 tiles
        #expect(tiles.count == 16)
        #expect(tiles.allSatisfy { $0.frame != nil && $0.passed && $0.elementCount > 0 })

        // Passing baselines produces a 0%-diff VisualDiffReport for matching tiles.
        let baselineMap = Dictionary(uniqueKeysWithValues: tiles.compactMap { t in
            t.frame.map { (t.id, $0) }
        })
        var axesWithBaselines = axes
        axesWithBaselines.baselines = baselineMap
        let checked = host.evaluateVisualMatrix(initialState: { DemoState() }, axes: axesWithBaselines)
        #expect(checked.allSatisfy { $0.diffReport?.passed == true && $0.diffReport?.differingPixels == 0 })

        // replaceStories cleanly replaces existing story definitions under a prefix without duplicates.
        host.replaceStories(prefix: "Buttons", with: [
            PlaygroundStory<DemoState>(path: "Buttons/HeroV2") { state, _, cx in self.demoView(state, &cx) }
        ])
        #expect(host.stories.count == 1)
        #expect(host.stories.first?.path == "Buttons/HeroV2")
    }

    @Test("QA Gates catch duplicate keys, missing a11y labels, low WCAG contrast, and macOS chrome overlap")
    func qaGatesDetectRegressionsAndPassCleanUI() {
        // WCAG contrast helper sanity checks.
        let bwRatio = PlaygroundQAGates.contrastRatio(.white, .black)
        #expect(bwRatio > 20.5 && bwRatio <= 21.1)
        let sameRatio = PlaygroundQAGates.contrastRatio(.white, .white)
        #expect(abs(sameRatio - 1.0) < 0.01)

        // 1. Clean UI passes all QA gates.
        let cleanRt = Runtime<DemoState>(
            state: DemoState(),
            viewport: Vec2(320, 200),
            pixelScale: 1,
            systemDark: true,
            view: demoView
        )
        let rec = RewindRecorder(windowSeconds: 10)
        let cleanReport = PlaygroundQAGates.audit(
            runtime: cleanRt,
            playDuration: 0.1,
            hz: 30,
            recorder: rec
        )
        #expect(cleanReport.passed)
        #expect(cleanReport.duplicateKeyCount == 0)
        #expect(cleanReport.a11yIssueCount == 0)
        #expect(cleanReport.contrastIssueCount == 0)
        #expect(cleanReport.chromeOverlapCount == 0)
        #expect(rec.frameCount >= 3)

        // 2. Broken UI triggers duplicate-key, a11y, contrast, and chrome-overlap findings.
        let brokenRt = Runtime<DemoState>(
            state: DemoState(duplicateKeys: true, unlabeledButton: true, lowContrast: true, overlapChrome: true),
            viewport: Vec2(320, 200),
            pixelScale: 1,
            systemDark: true,
            view: demoView
        )
        brokenRt.setTitlebarInset(32)
        let brokenReport = PlaygroundQAGates.audit(
            runtime: brokenRt,
            playDuration: 0.05,
            hz: 30
        )
        #expect(!brokenReport.passed)
        #expect(brokenReport.duplicateKeyCount >= 1)
        #expect(brokenReport.a11yIssueCount >= 1)
        #expect(brokenReport.contrastIssueCount >= 1)
        #expect(brokenReport.chromeOverlapCount >= 1)
    }

    @Test("PlaygroundView renders workbench bar, inspector, matrix, QA gates, and RewindScrubber jump")
    func playgroundWorkbenchIntegration() throws {
        let host = PlaygroundHost<DemoState>()
        host.story(PlaygroundStory<DemoState>(path: "Demo/Hero") { state, _, cx in
            self.demoView(state, &cx)
        })
        let app = App<DemoState>("WorkbenchTest", init: { DemoState() }, view: demoView)
        let rt = app.makeRuntime(viewport: Vec2(960, 600), pixelScale: 1, systemDark: true)
        let live = try #require(
            try PlaygroundAttach.attach(
                runtime: rt,
                host: host,
                scenes: [:],
                makeState: { DemoState() },
                openRequested: true,
                forceAttach: true
            )
        )
        _ = rt.frame(at: 0)

        #expect(rt.element(byKey: "playground-workbench-bar") != nil)
        #expect(rt.element(byKey: "pg-wb-diff") != nil)
        #expect(rt.element(byKey: "pg-wb-matrix") != nil)
        #expect(rt.element(byKey: "pg-wb-inspect") != nil)

        // Universal element inspector captures live ElementInfo rows.
        live.elementInspector.capture(from: rt.elements())
        live.elementInspector.isOpen = true
        #expect(!live.elementInspector.elements.isEmpty)
        #expect(live.elementInspector.hitTest(x: 10, y: 10) != nil)

        // QA card + jump-to-frame scrubber wiring.
        live.rewindRecorder.recordFrame(at: 0.0, elements: [
            RewindElementSnapshot(key: "hero-btn", rect: MotionRect.fromXYWH(20, 20, 160, 44), opacity: 1)
        ])
        live.rewindRecorder.recordFrame(at: 0.016, elements: [
            RewindElementSnapshot(key: "hero-btn", rect: MotionRect.fromXYWH(80, 20, 160, 44), opacity: 1)
        ])
        live.qaReport = PlaygroundQAReport(
            findings: [PlaygroundQAFinding(gate: "motion", severity: .error, element: "hero-btn", frame: 1, detail: "jump 60pt")],
            motionFindingCount: 1,
            duplicateKeyCount: 0,
            a11yIssueCount: 0,
            contrastIssueCount: 0,
            chromeOverlapCount: 0,
            liveOnlyCheckCount: 0,
            frameCount: 2,
            meanFrameMs: 1.2,
            maxFrameMs: 2.0,
            passed: false
        )
        live.jumpToViolationFrame(1)
        #expect(live.rewindScrubber.isOpen)
        #expect(live.rewindScrubber.currentFrameIndex == 1)

        rt.update(at: 0.05) { _, tx in tx.commit() }
        _ = rt.frame(at: 0.05)
        #expect(rt.element(byKey: "playground-inspector-card") != nil)
        #expect(rt.element(byKey: "playground-qa-card") != nil)
        #expect(rt.element(byKey: "pg-qa-rewind-status") != nil)
    }
}
