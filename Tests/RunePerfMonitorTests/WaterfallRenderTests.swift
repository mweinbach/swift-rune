import Testing
import Rune
@testable import RunePerfMonitor

func waterfallFixture() -> PanelSnapshot {
    let pace = LatencyMetrics(count: 240, minimumSamples: 200, budgetMs: 1_000 / 165,
                              breaches: 42, verdict: .breach, p50: .init(lowerMs: 11.4, upperExclusiveMs: 11.45),
                              p95: .init(lowerMs: 17, upperExclusiveMs: 17.05),
                              p99: .init(lowerMs: 19.8, upperExclusiveMs: 19.85),
                              p995: .init(lowerMs: 21.4, upperExclusiveMs: 21.45), meanMs: 17, maxMs: 24)
    var window = WindowMetrics(revision: 1, readiness: .ready, activity: .active(drawnHz: 60),
                               latency: pace, ceilMs: 24, meanAllocBytes: 148 * 1024,
                               inputToFrameP95Ms: 24.6, latestInputMs: 24.6, dominantBreachStage: .view,
                               eligibleStageFrames: 240)
    window.meanStages = .init(groupMs: [("host", 0), ("view", 5), ("layout", 0), ("text", 5),
                                        ("paint", 5), ("encodeSubmit", 2), ("pacing", 0), ("other", 0)])
    window.caches = .init(memo: .init(hits: 480, misses: 520), paint: .init(hits: 520, misses: 480),
                          app: .init(hits: 660, misses: 340))
    window.drawnFrameCount = 1
    window.frames = [.init(seq: 1, atMs: 0, workMs: 17, inputToFrameMs: 24.6, uiAllocBytes: 148 * 1024)]
    let samples = [
        MemoryPoint(residentBytes: 220 << 20, residentPeakBytes: 260 << 20, privateCommitBytes: 200 << 20,
                    anonymousResidentBytes: 118 << 20, heapLiveBytes: 31 << 20),
        MemoryPoint(atMs: 1_000, residentBytes: 247 << 20, residentPeakBytes: 260 << 20,
                    privateCommitBytes: 233 << 20, anonymousResidentBytes: 120 << 20, heapLiveBytes: 32 << 20),
    ]
    let process = ProcessMetrics(revision: 1, status: .available, samples: samples, rssSlopeBytesPerSec: 1.4 * 1_048_576,
                                 lastRestReclaimAtMs: 500, lastRestDropBytes: 14_680_064)
    return .init(window: window, process: process)
}

private struct WaterfallHarness {
    var panel: PerfPanelState
    var renderer: RendererKind?
    var exportBusy = false
    var theme = PerfTheme.dark
    var logical: UInt64 = 18_600_000
    var second = false
    var firstActions: [PerfAction] = []
    var secondActions: [PerfAction] = []

    static func make(_ layout: PerfLayout = .bottomFull, width: Float = 1_280) -> Runtime<Self> {
        let panel = PerfPanelState().withLayout(layout)
        panel.installSeeded(waterfallFixture())
        let rt = Runtime(state: Self(panel: panel), viewport: Vec2(width, 680)) { state, cx in
            let attr = PerfAttribution(
                spans: [.init("view.large_diff_tree", durationUs: 4_450, stage: "view", sharePct: 26),
                        .init("text.shape_paragraphs", durationUs: 4_100, stage: "text", sharePct: 24),
                        .init("paint.walk_full", durationUs: 3_850, stage: "paint", sharePct: 23)],
                gauges: [.init("gpu.logical", bytes: state.logical), .init("gpu.evictable", bytes: 15_200_000),
                         .init("rune.cpu_atlas", bytes: 520 * 1024)])
            var builder = PerfPanel(state.panel).displayHz(165).viewport(width, 680).attribution(attr)
                .theme(state.theme).exportBusy(state.exportBusy)
            if let renderer = state.renderer { builder = builder.renderer(renderer) }
            // Capture a value so a stale onAction closure really does deliver to the wrong list.
            let second = state.second
            return col().wFull().hFull().child(builder.view(cx) { model, action, _ in
                if second { model.secondActions.append(action) }
                else { model.firstActions.append(action) }
            })
        }
        rt.motionNeedsCause = true
        rt.frame(at: 0)
        return rt
    }
}

@Suite("Performance panel budget waterfall layouts")
struct WaterfallRenderTests {
    @Test func controlPositionsStayFixedAndAHostSpanFitsWithoutCrowdingTheFooter() throws {
        let rt = WaterfallHarness.make()
        defer { rt.state.panel.close() }
        func change(_ layout: PerfLayout, _ step: Double) {
            rt.state.panel.layout = layout
            rt.invalidate()
            rt.frame(at: step / 60)
        }
        func box(_ key: String) throws -> [Float] { try #require(rt.element(byKey: key)).target }
        func labels(_ values: [String]) {
            let shown = Set(rt.elements().filter { !$0.exiting }.compactMap(\.text))
            for value in values { #expect(shown.contains(value), "Missing \(value) from \(rt.state.panel.layout)") }
            #expect(!shown.contains("Paths"))
        }
        #expect(abs(try box("perf-bottom-card")[3] - 166) < 0.5)
        labels(["58/165 Hz", "· 42 over", "GPU", "p50", "p95", "p99.5", "Runtime", "View", "Layout",
                "Text", "Paint", "Encode", "↳", "view.large_diff_tree", "Memo", "App", "Heap", "Native", "Alloc"])
        #expect(rt.element(byKey: "bf-wf-hairline") != nil)
        #expect(rt.element(byKey: "bf-hsp-0") != nil && rt.element(byKey: "bf-hsp-1") == nil)
        #expect(rt.element(byKey: "bf-renderer")?.help == "GPU renderer")
        let elements = rt.elements()
        let chip = try #require(elements.firstIndex { $0.key == "bf-renderer" })
        #expect(elements.filter { $0.parentIndex == chip }.count == 1)
        let dock = ["perf-bottom-toggle", "perf-bottom-close"]
        let fullX = try (["ctl-pause", "ctl-export"] + dock).map { try box($0)[0] }
        change(.bottomTape, 1)
        #expect(abs(try box("perf-bottom-card")[3] - 36) < 0.5)
        #expect(rt.element(byKey: "bt-tape-chart") == nil && rt.element(byKey: "bt-tray") == nil)
        labels(["58/165 Hz", "· 42 over", "p50", "p95", "p99.5", "17.0 ms · View +2",
                "view.large_diff_tree", "Memo", "Paint", "Heap", "GPU", "+1.4/s"])
        let tapeX = try (["bt-freeze", "bt-export"] + dock).map { try box($0)[0] }
        for (x, other) in zip(fullX, tapeX) { #expect(abs(x - other) < 0.5) }
        rt.state.renderer = .cpu
        change(.bottomTape, 2)
        labels(["CPU", "CPU atlas"])
        #expect(rt.element(byKey: "bt-renderer")?.help == "CPU renderer")
        rt.state.renderer = nil
        change(.bottomTape, 3)
        #expect(rt.element(byKey: "bt-renderer")?.help == "GPU renderer")
        change(.rightFull, 4)
        for key in ["rf-hsp-0", "rf-hsp-1", "rf-hsp-2", "rf-wf-hairline", "rf-renderer"] {
            #expect(rt.element(byKey: key) != nil, "Missing \(key)")
        }
        let header = try box("rf-mhdr")
        let gap = try box("rf-mspark-tray")[1] - header[1] - header[3]
        #expect((0...10).contains(gap))

        var sparse = waterfallFixture()
        sparse.window.latency.meanMs = 10
        sparse.window.meanStages = .init(groupMs: [("host", 0.2), ("view", 0.3), ("layout", 0.1), ("text", 0.1),
                                                   ("paint", 0.2), ("encodeSubmit", 0.1), ("pacing", 0), ("other", 0)])
        rt.state.panel.installSeeded(sparse)
        change(.bottomFull, 5)
        let span = try box("bf-hsp-0")
        let divider = try box("bf-cr")
        #expect(span[1] + span[3] <= divider[1] + 0.5)
        change(.rightTape, 6)
        labels(["Unattr"])
    }

    @Test(arguments: [Float(480), 620, 880, 1_140])
    func compactTelemetryNeverDisplacesTheRendererOrControls(_ width: Float) throws {
        let rt = WaterfallHarness.make(.bottomTape, width: width)
        defer { rt.state.panel.close() }
        let boxes = try ["bt-telemetry", "bt-renderer", "bt-freeze", "perf-bottom-close"].map { key in
            try #require(rt.element(byKey: key)).target
        }
        for (left, right) in zip(boxes, boxes.dropFirst()) {
            #expect(left[0] + left[2] <= right[0] + 0.5)
        }
        #expect(boxes[3][0] + boxes[3][2] <= width + 0.5)
        #expect(rt.element(byKey: "bt-tray") == nil)
    }

    @Test func memoryPaneMemoDependsOnItsOwnDataAndControls() throws {
        let rt = WaterfallHarness.make()
        defer { rt.state.panel.close() }
        var step = 0.0
        func update() throws -> ElementMemo {
            step += 1
            rt.invalidate()
            rt.frame(at: step / 60)
            return try #require(rt.element(byKey: "bf-memory")?.memo)
        }
        let initial = try #require(rt.element(byKey: "bf-memory")?.memo)
        var data = waterfallFixture()
        data.window.revision += 1
        data.window.latency.count += 1
        rt.state.panel.installSeeded(data)
        #expect(try update() == initial)
        data.process.revision += 1
        data.process.samples[1].heapLiveBytes = 40 << 20
        rt.state.panel.installSeeded(data)
        let process = try update()
        #expect(process != initial)
        rt.state.exportBusy = true
        let busy = try update()
        #expect(busy != process)
        #expect(rt.element(byKey: "ctl-export")?.disabled == true)
        rt.state.theme = .light
        let theme = try update()
        #expect(theme != busy)
        rt.state.logical += 1 << 20
        let gauge = try update()
        #expect(gauge != theme)
        rt.state.renderer = .cpu
        let cpu = try update()
        #expect(cpu != gauge)
        rt.state.panel.close()
        rt.state.panel = PerfPanelState().withLayout(.bottomFull)
        rt.state.panel.installSeeded(data)
        #expect(try update() != cpu)
    }

    @Test func memoizedButtonsDispatchToCurrentClosure() throws {
        let rt = WaterfallHarness.make()
        defer { rt.state.panel.close() }
        var now = 0.0
        func click(_ key: String) throws {
            let point = try rt.findClickPoint(key)
            rt.pointerDown(at: point, at: now)
            rt.pointerUp(at: point, at: now)
            now += 1 / 60
            rt.frame(at: now)
        }
        let keys = ["bf-frame", "bf-stages", "perf-bottom-controls"]
        let memos = try keys.map { key in try #require(rt.element(byKey: key)?.memo) }
        try click("ctl-copy")
        #expect(rt.state.firstActions == [.copySummary] && rt.state.secondActions.isEmpty)
        rt.state.firstActions.removeAll()
        rt.state.second = true
        rt.invalidate()
        now += 1 / 60
        rt.frame(at: now)
        #expect(rt.staleMemoReuses().isEmpty)
        for (key, memo) in zip(keys, memos) { #expect(rt.element(byKey: key)?.memo == memo) }
        let actions: [(String, PerfAction)] = [
            ("ctl-copy", .copySummary), ("bf-spike", .setStageMode(.spike)), ("ctl-pause", .control(.freeze)),
        ]
        for (key, expected) in actions {
            rt.state.secondActions.removeAll()
            try click(key)
            #expect(rt.state.firstActions.isEmpty)
            #expect(rt.state.secondActions == [expected])
        }
    }
}
