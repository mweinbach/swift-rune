import Testing
import Rune
@testable import RunePerfMonitor

private struct PanelHarness {
    var panel = PerfPanelState().withOrigin(0)
    var actions: [PerfAction] = []
    var rtl = false
    var autoCompact = true
    var available: Vec2?
    var closeHint: String?
    var attribution = PerfAttribution(
        spans: [.init("host.tick", durationUs: 320, stage: "runtime")],
        gauges: [.init("host.cache_a", bytes: 6 << 20), .init("host.cache_b", bytes: 3 << 20),
                 .init("host.cache_c", bytes: 1 << 20)])
    var fastPaths: FastPathsReport??

    func makeRuntime(width: Float = 1_100, height: Float = 680, scale: Float = 1) -> Runtime<PanelHarness> {
        Runtime(state: self, viewport: Vec2(width, height), pixelScale: scale) { state, cx in
            var builder = PerfPanel(state.panel).autoCompact(state.autoCompact).attribution(state.attribution)
            if let paths = state.fastPaths { builder = builder.fastPaths(paths) }
            if let size = state.available { builder = builder.viewport(size.x, size.y) }
            if let hint = state.closeHint { builder = builder.closeShortcutHint(hint) }
            let root: El<PanelHarness> = col().wFull().hFull().child(builder.view(cx) { model, action, _ in
                model.actions.append(action)
            })
            return state.rtl ? root.dir(.rtl) : root
        }
    }
}

private extension PerfPanelState {
    func drawnWithStage(at start: Double, seq: UInt64, stage: FrameStage = .paint, workMs: Double = 3) {
        let end = start + workMs / 1_000
        observer.observe(.stage(.init(at: start, stage: stage, boundary: .begin, seq: seq)))
        observer.observe(.stage(.init(at: end, stage: stage, boundary: .end, seq: seq)))
        observer.observeEncoded(at: end, seq: seq, outcome: .drawn, updateMs: workMs * 0.7,
                                encodeMs: workMs * 0.3, inputToFrame: .milliseconds(2))
    }

    func showSeededPanel() -> PerfProcessFeed {
        let feed = PerfProcessFeed.manual().withOrigin(0)
        #expect(feed.pushSample(panelMemory(0, 130, 65)))
        #expect(feed.pushSample(panelMemory(1, 132, 66)))
        _ = show(feed, now: 0, clock: 0)
        drawnWithStage(at: 0.020, seq: 1)
        tick(feed, 0.4)
        return feed
    }
}

@Suite("Headless performance panel layouts")
struct PanelRenderTests {
    @Test func allFourLayoutsAreAccessibleAndEveryControlDispatchesItsOwnAction() throws {
        var harness = PanelHarness()
        harness.attribution.gauges = [.init("host.cache", bytes: 2 << 20)]
        let rt = harness.makeRuntime()
        // Match the scripted headless host. Cycling layouts without a user
        // action should publish the new card before the first click.
        rt.motionNeedsCause = true
        rt.frame(at: 0)
        let hidden = try #require(rt.element(byKey: "perf-panel-hidden"))
        #expect(Array(hidden.rect.suffix(2)) == [0, 0])
        #expect(rt.element(byKey: "perf-bottom-card") == nil && rt.element(byKey: "perf-right-card") == nil)
        let panel = rt.state.panel
        let feed = panel.showSeededPanel()
        var now = 0.0
        for layout in [PerfLayout.bottomTape, .bottomFull, .rightTape, .rightFull] {
            panel.layout = layout
            rt.invalidate()
            now += 1 / 60
            rt.frame(at: now)
            #expect(rt.elements().contains { $0.label == defaultPanelTitle && $0.role == .region },
                    "Missing the panel's accessible region in \(layout)")
            let active = rt.elements().filter { !$0.exiting }
            let keys = active.compactMap(\.key)
            #expect(Set(keys).count == keys.count, "Ambiguous performance panel keys in \(layout)")
            if layout == .bottomFull || layout == .rightFull {
                let prefix = layout == .bottomFull ? "bf" : "rf"
                #expect(active.contains { $0.key == "\(prefix)-mspark" && $0.role == .image })
                #expect(keys.contains("\(prefix)-mspark-tray"))
            }
        }

        panel.layout = .bottomFull
        rt.invalidate()
        now += 1 / 60
        rt.frame(at: now)
        let controls: [(String, PerfAction)] = [
            ("ctl-pause", .control(.freeze)), ("ctl-copy", .copySummary), ("ctl-export", .exportTrace),
            ("bf-flip", .setLayout(.rightFull)), ("perf-bottom-close", .close),
        ]
        for (key, action) in controls {
            rt.state.actions.removeAll()
            let position = try rt.findClickPoint(key)
            rt.pointerDown(at: position, at: now)
            rt.pointerUp(at: position, at: now)
            now += 1 / 60
            rt.frame(at: now)
            #expect(rt.state.actions == [action], "Wrong action from \(key)")
        }
        panel.close()
        #expect(feed.activeLeases == 0)
    }

    @Test func portraitRightDockAlwaysHasARouteBackToThePreferredBottomDensity() throws {
        let panel = PerfPanelState().withOrigin(0).withLayout(.bottomFull)
        let feed = panel.showSeededPanel()
        defer { panel.close() }
        let runtime = PanelHarness(panel: panel).makeRuntime(width: 408, height: 890)
        runtime.motionNeedsCause = true
        var t: Double = 0
        func redraw() {
            runtime.invalidate()
            t += 1 / 60
            runtime.frame(at: t)
        }
        func click(_ key: String) throws -> PerfAction {
            runtime.state.actions.removeAll()
            let point = try runtime.findClickPoint(key)
            runtime.pointerDown(at: point, at: t)
            runtime.pointerUp(at: point, at: t)
            redraw()
            #expect(runtime.state.actions.count == 1)
            return try #require(runtime.state.actions.first)
        }
        redraw()
        let action = try click("bf-flip")
        #expect(action == .setLayout(.rightFull))
        _ = panel.applyAction(action, at: t, feed: feed)
        redraw()
        #expect(runtime.element(byKey: "perf-right-toggle") == nil)
        let card = try #require(runtime.element(byKey: "perf-right-card")?.target)
        let flip = try #require(runtime.element(byKey: "rt-flip")?.target)
        let close = try #require(runtime.element(byKey: "perf-right-close")?.target)
        #expect(flip[0] >= card[0] - 0.5 && flip[0] + flip[2] <= close[0] + 0.5)
        #expect(close[0] + close[2] <= card[0] + card[2] + 0.5)
        #expect(try click("rt-flip") == .setLayout(.bottomFull))

        // Both saved layouts are displayed as the same tape. The memoized
        // callback has to change even though their immediate geometry matches.
        panel.layout = .rightTape
        redraw()
        let compact = try click("rt-flip")
        #expect(compact == .setLayout(.bottomTape))
        _ = panel.applyAction(compact, at: t, feed: feed)
        redraw()
        #expect(runtime.element(byKey: "perf-bottom-tape") != nil)

        panel.layout = .rightTape
        runtime.state.available = Vec2(900, 890)
        redraw()
        #expect(runtime.element(byKey: "perf-right-toggle") != nil)
        #expect(runtime.element(byKey: "rt-flip") == nil)
        runtime.state.available = nil
        runtime.state.autoCompact = false
        panel.layout = .rightFull
        redraw()
        #expect(runtime.element(byKey: "rf-flip") != nil && runtime.element(byKey: "rt-flip") == nil)
    }

    @Test func autoCompactDoesNotChangeSavedPreferenceAndHeightCapsFollowTheViewport() throws {
        let panel = PerfPanelState().withOrigin(0).withLayout(.bottomFull)
        let feed = panel.showSeededPanel()
        defer { panel.close(); #expect(feed.activeLeases == 0) }
        let rt = PanelHarness(panel: panel, available: Vec2(1_000, 320)).makeRuntime(width: 1_000)
        var now = 0.0
        func resize(_ width: Float, _ height: Float) {
            rt.state.available = Vec2(width, height)
            rt.invalidate()
            now += 1 / 60
            rt.frame(at: now)
        }
        func assertCard(_ position: String, _ size: Float, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let card = try #require(rt.element(byKey: "perf-\(position)-card"), sourceLocation: sourceLocation)
            let dim = position == "bottom" ? card.target[3] : card.target[2]
            #expect(abs(dim - size) < 0.5, sourceLocation: sourceLocation)
            #expect(abs(card.radius - cardCornerRadius) < 0.001, sourceLocation: sourceLocation)
        }

        rt.frame(at: now)
        #expect(panel.layout == .bottomFull)
        #expect(rt.element(byKey: "perf-bottom-tape") != nil)
        #expect(rt.element(byKey: "perf-bottom-full") == nil)
        #expect(rt.element(byKey: "perf-bottom-toggle") == nil)
        try assertCard("bottom", bottomTapeHeight)

        resize(420, 360)
        #expect(rt.element(byKey: "perf-bottom-full") != nil)
        #expect(rt.element(byKey: "perf-bottom-toggle") != nil)
        try assertCard("bottom", 166)
        rt.state.autoCompact = false
        resize(1_000, 300)
        try assertCard("bottom", bottomFullMinHeight)
        rt.state.autoCompact = true
        resize(1_000, 0)
        try assertCard("bottom", bottomFullHeight)

        panel.layout = .rightFull
        resize(420, 360)
        #expect(panel.layout == .rightFull)
        #expect(rt.element(byKey: "perf-right-tape") != nil)
        #expect(rt.element(byKey: "perf-right-full") == nil)
        #expect(rt.element(byKey: "perf-right-toggle") == nil)
        try assertCard("right", rightTapeWidth)
        resize(1_100, 680)
        #expect(rt.element(byKey: "perf-right-full") != nil)
        #expect(rt.element(byKey: "perf-right-toggle") != nil)
        try assertCard("right", rightFullMinWidth)
    }

    @Test func heapRowsCacheFooterTooltipsAndMirroredChevronUsePresentedValues() throws {
        let feed = PerfProcessFeed.manual().withOrigin(0)
        for i in 0..<6 {
            #expect(feed.pushSample(panelMemory(Double(i * 10), UInt64(130 + 4 * i), Int64(60 + 2 * i))))
        }
        feed.recordRestReclaim(at: 35, beforeRss: 146 << 20, afterRss: 142 << 20)
        let panel = PerfPanelState().withOrigin(0).withLayout(.bottomTape)
        _ = panel.show(feed, now: 0, clock: 0)
        defer { panel.close() }
        panel.drawnWithStage(at: 0.020, seq: 1)
        panel.tick(feed, 2.1)
        let rt = PanelHarness(panel: panel, closeHint: "Ctrl+Shift+F3").makeRuntime()
        rt.frame(at: 0)
        let card = try #require(rt.element(byKey: "perf-bottom-card"))
        #expect(abs(card.radius - 8) < 0.001)
        #expect(rt.element(byKey: "perf-bottom-close")?.help == "Hide performance monitor (Ctrl+Shift+F3)")
        let tip = try #require(rt.element(byKey: "bt-mem")?.help)
        let expected = ["Heap live", "RSS", "Commit", "-4 MB", "MB/s"]
        for value in expected { #expect(tip.contains(value)) }
        #expect(tip.lowercased().contains("peak"))

        rt.state.closeHint = "   "
        rt.invalidate()
        rt.frame(at: 1 / 60)
        #expect(rt.element(byKey: "perf-bottom-close")?.help == "Hide performance monitor")
        for (index, layout) in [PerfLayout.bottomFull, .rightFull].enumerated() {
            panel.layout = layout
            rt.invalidate()
            rt.frame(at: Double(index + 2) / 60)
            let elements = rt.elements()
            let texts = elements.compactMap(\.text)
            for label in ["Heap", "Native", "GPU", "Alloc", "p50", "p95", "p99.5", "Memo", "Paint", "App"] {
                #expect(texts.contains(label))
            }
            let prefix = layout == .bottomFull ? "bf" : "rf"
            let help = try #require(rt.element(byKey: "\(prefix)-v-gfx")?.help)
            #expect(help.contains("host.cache_a"))
            #expect(rt.element(byKey: "\(prefix)-v-heap")?.help?.contains("Live heap") == true)
            if layout == .bottomFull {
                let tray = try #require(rt.element(byKey: "bf-hist-tray"))
                #expect(abs(tray.target[3] - 104) < 0.5)
            } else {
                let row = try #require(rt.element(byKey: "rf-caches")?.target)
                let item = try #require(rt.element(byKey: "rf-ca")?.target)
                #expect(abs((row[0] + row[2] - 12) - (item[0] + item[2])) < 1.5)
                let parent = try #require(elements.firstIndex { $0.key == "rf-cm" })
                let value = try #require(elements.filter { $0.parentIndex == parent }.dropFirst().first)
                #expect(value.textColor == PerfTheme.dark.textChrome)
                let style = try #require(value.textStyle)
                #expect(abs(style.size - 11) < 0.001)
                #expect(abs(style.weight - 500) < 0.001)
                let tray = try #require(rt.element(byKey: "rf-hist-tray"))
                #expect(abs(tray.target[3] - 72) < 0.5)
            }
        }

        for rtl in [false, true] {
            for layout in [PerfLayout.rightTape, .rightFull] {
                let p = PerfPanelState().withOrigin(0).withLayout(layout)
                _ = p.show(feed, now: 0, clock: 0)
                p.tick(feed, 2.2)
                let dir = PanelHarness(panel: p, rtl: rtl).makeRuntime()
                dir.frame(at: 0)
                let rotation = try #require(dir.presentedPose("perf-right-toggle-glyph")?.rotation)
                let target: Float = rtl == layout.isCompact ? .pi / 2 : -.pi / 2
                #expect(abs(rotation - target) < 0.001, "rtl=\(rtl), layout=\(layout)")
                if !rtl && layout.isCompact {
                    let tray = try #require(dir.element(byKey: "perf-right-card"))
                    #expect(abs(tray.radius - 8) < 0.001)
                    let tip = try #require(dir.element(byKey: "rt-mem")?.help)
                    for value in expected { #expect(tip.contains(value)) }
                }
                p.close()
            }
        }
    }

    @Test func rawFastPathDataRemainsAvailableWithoutRenderingDeveloperCounters() {
        let remount = RemountFastPathsReport(observedSamples: 5, bounded: 3)
        let gpu = FastPathsReport(remount: remount, upload: .init(observedSamples: 2,
            delta: .init(writeCalls: 2, patchedCalls: 1)))
        let cpu = FastPathsReport(remount: remount)
        for layout in [PerfLayout.bottomTape, .bottomFull, .rightTape, .rightFull] {
            let panel = PerfPanelState().withLayout(layout)
            panel.installSeeded(seededPanelData(), fastPaths: gpu)
            let rt = PanelHarness(panel: panel, attribution: .init(), fastPaths: .some(gpu))
                .makeRuntime(width: 1_280, height: 760)
            rt.frame(at: 0)
            #expect(panel.fastPaths == gpu)
            for key in ["bf-fast-paths", "rf-fast-paths", "bf-fpu", "rf-fpu", "bf-fpr", "rf-fpr"] {
                #expect(rt.element(byKey: key) == nil)
            }
            #expect(!rt.elements().contains { $0.text == "Paths" })
            rt.state.fastPaths = .some(cpu)
            rt.invalidate()
            rt.frame(at: 0)
            #expect(rt.element(byKey: "bf-fpu") == nil && rt.element(byKey: "rf-fpu") == nil)
            rt.state.fastPaths = .some(nil)
            rt.invalidate()
            rt.frame(at: 0)
            #expect(rt.element(byKey: "bf-fpu") == nil && rt.element(byKey: "rf-fpu") == nil)
            panel.close()
        }
    }

    @Test func steadyTicksKeepMemosValidAndChartTraysLayerFree() {
        for scale: Float in [1, 1.5] {
            let feed = PerfProcessFeed.manual().withOrigin(0)
            #expect(feed.pushSample(panelMemory(0, 140, 64)))
            #expect(feed.pushSample(panelMemory(1, 140, 64)))
            let panel = PerfPanelState().withOrigin(0).withLayout(.bottomFull)
            _ = panel.show(feed, now: 0, clock: 0)
            panel.drawnWithStage(at: 0.020, seq: 1)
            panel.tick(feed, 0.4)
            let rt = PanelHarness(panel: panel).makeRuntime(scale: scale)
            rt.verifyMemos(.STRICT)
            rt.frame(at: 0)

            let tray = Runtime(state: (), viewport: Vec2(240, 140), pixelScale: scale) { _, cx in
                let view = PerfPanel(panel).context(cx) { _, _, _ in }!
                return col().size(240, 140).px(12).py(12)
                    .rounded(cardCornerRadius).clipRounded(cardCornerRadius)
                    .child(view.chartTray("t-hist", radius: 6, pad: 3,
                                          child: el().wFull().hFull().bg(PerfTheme.dark.barCalm))
                        .wFull().h(96))
            }
            let frame = tray.renderFrame(at: 0)
            #expect(!frame.instances.isEmpty)
            #expect(frame.instances.allSatisfy { $0.params[1] != KIND_LAYER })
            panel.drawnWithStage(at: 1.4, seq: 2)
            panel.tick(feed, 1.5)
            rt.invalidate()
            rt.frame(at: 1 / 60)
            #expect(rt.staleMemoReuses().isEmpty)
            #expect(feed.pushSample(panelMemory(2.5, 176, 80)))
            panel.drawnWithStage(at: 2.6, seq: 3, stage: .layout, workMs: 4.2)
            panel.tick(feed, 2.7)
            rt.invalidate()
            rt.frame(at: 2 / 60)
            #expect(rt.staleMemoReuses().isEmpty)
            panel.close()
        }
    }

    @Test func roundedStageValuesAndOldMemorySamplesInvalidateTheCorrectMemos() {
        func snapshot(_ value: Double, earlyMB: UInt64) -> PanelSnapshot {
            var s = PanelSnapshot()
            s.window.latestInputMs = value
            s.window.latency.meanMs = value
            s.window.meanStages = .init(groupMs: [("host", value), ("view", 0), ("layout", 0), ("text", 0),
                                                 ("paint", 0), ("encodeSubmit", 0), ("pacing", 0), ("other", 0)])
            s.process.status = .available
            s.process.samples = [.init(atMs: 0, residentBytes: earlyMB << 20, heapLiveBytes: 64 << 20),
                                 .init(atMs: 1_000, residentBytes: 140 << 20, heapLiveBytes: 64 << 20)]
            return s
        }
        let panel = PerfPanelState().withLayout(.bottomFull)
        panel.installSeeded(snapshot(0.04, earlyMB: 120))
        let rt = PanelHarness(panel: panel).makeRuntime()
        rt.verifyMemos(.STRICT)
        rt.frame(at: 0)
        for (index, value) in [0.05, 0.15, 0.24].enumerated() {
            panel.installSeeded(snapshot(value, earlyMB: index == 2 ? 150 : 120))
            rt.invalidate()
            rt.frame(at: Double(index + 1) / 60)
            #expect(rt.staleMemoReuses().isEmpty)
        }
        panel.close()
    }
}
