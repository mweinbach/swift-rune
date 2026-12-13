import Rune
import Testing
@testable import RunePerfMonitor

struct PerfLayoutHarness {
    var panel: PerfPanelState
    var spans: [PerfSpanEntry] = [.init("app.tick", durationUs: 420, stage: "runtime")]
    var gauges: [PerfByteGauge] = [.init("gpu.logical", bytes: 18_600_000)]

    func build(width: Float = 1280, height: Float = 680) -> Runtime<Self> {
        let runtime = Runtime(state: self, viewport: Vec2(width, height)) { state, cx in
            let view = PerfPanel(state.panel).displayHz(60).theme(.dark).autoCompact(false)
                .attribution(.init(spans: state.spans, gauges: state.gauges))
            return col().wFull().hFull().child(view.view(cx) { _, _, _ in })
        }
        runtime.motionNeedsCause = true
        runtime.frame(at: 0)
        return runtime
    }

    static func seeded(_ layout: PerfLayout = .bottomFull, width: Float = 1280, height: Float = 680,
                       unattributed: Bool = false) -> Runtime<Self> {
        let panel = PerfPanelState().withLayout(layout)
        var snapshot = waterfallFixture()
        if unattributed { snapshot.window.latency.meanMs = 20 }
        panel.installSeeded(snapshot)
        return Self(panel: panel).build(width: width, height: height)
    }
}

private func texts(_ elements: [ElementInfo], in key: String) throws -> [ElementInfo] {
    let root = try #require(elements.firstIndex { $0.key == key })
    return elements.filter { element in
        guard element.text != nil else { return false }
        var current = element.parentIndex
        while let index = current, index >= root {
            if index == root { return true }
            current = elements[index].parentIndex
        }
        return false
    }
}

@Suite("Performance panel typography and fixed geometry")
struct PanelAppearanceTests {
    @Test func sectionBaselinesAndMetricTiers() throws {
        let runtime = PerfLayoutHarness.seeded()
        defer { runtime.state.panel.close() }
        let elements = runtime.elements()
        var baseline: Float?
        for key in ["bf-fhdr-l", "bf-shdr-l", "bf-mhdr-l"] {
            let labels = try texts(elements, in: key)
            #expect(!labels.isEmpty)
            for text in labels {
                let style = try #require(text.textStyle)
                #expect(abs(style.size - 12) < 0.001)
                #expect(abs(style.lineHeight - 16) < 0.001)
                if let baseline { #expect(abs(text.target[1] - baseline) < 0.05, "\(key) \(text.text ?? "")") }
                else { baseline = text.target[1] }
            }
        }
        for key in ["bf-p50", "bf-p95", "bf-p995", "bf-cm", "bf-cp", "bf-ca", "bf-mf-l", "bf-mf-r"] {
            let pair = try texts(elements, in: key)
            try #require(pair.count == 2)
            for (text, weight) in zip(pair, [Float(400), 500]) {
                let style = try #require(text.textStyle)
                #expect(abs(style.size - 11) < 0.001)
                #expect(abs(style.lineHeight - 14) < 0.001)
                #expect(abs(style.weight - weight) < 0.001)
            }
        }
        for key in ["bf-v-heap", "bf-v-native", "bf-v-gfx", "bf-v-alloc"] {
            let pair = try texts(elements, in: key)
            try #require(pair.count == 2)
            #expect(pair[0].textColor == PerfTheme.dark.textMuted)
            for text in pair {
                let style = try #require(text.textStyle)
                #expect(abs(style.size - 10.5) < 0.001)
                #expect(abs(style.lineHeight - 13) < 0.001)
            }
        }
    }

    @Test(arguments: [PerfLayout.bottomFull, .rightFull])
    func widthOfBlameNeverMovesTheRowsOrMemory(_ layout: PerfLayout) throws {
        let rt = PerfLayoutHarness.seeded(layout)
        defer { rt.state.panel.close() }
        let prefix = layout.isRight ? "rf" : "bf"
        func box(_ key: String) throws -> [Float] {
            try #require(rt.element(byKey: "\(prefix)-\(key)")?.target)
        }
        func rows() throws -> [Float] { try (0..<6).map { try box("wf-\($0)")[1] } }
        let knownRows = try rows()
        let blame = try box("hspans")
        let memory = try box("mhdr")
        let long = String(repeating: "tree.🌳-", count: 36)
        for (i, name) in ["", "poll", long, "last"].enumerated() {
            var fixture = waterfallFixture()
            if i % 2 == 0 { fixture.window.latency.meanMs = 20 }
            rt.state.spans = name.isEmpty ? [] : [.init(name, durationUs: 412, stage: "runtime")]
            rt.state.panel.installSeeded(fixture)
            rt.invalidate()
            rt.frame(at: Double(i + 1) / 60)
            let slot = try box("hspans")
            #expect(try rows() == knownRows)
            #expect(try box("mhdr")[1] == memory[1])
            #expect(slot[1] == blame[1] && slot[3] == blame[3])
            #expect(try slot[1] + slot[3] <= box("cr")[1] + 0.5)
            if name.isEmpty { #expect(rt.element(byKey: "\(prefix)-hsp-empty") != nil) }
            else { #expect(rt.element(byKey: "\(prefix)-hsp-0") != nil) }
        }
        var empty = waterfallFixture()
        empty.window.meanStages = nil
        empty.window.latency.meanMs = nil
        rt.state.panel.installSeeded(empty)
        rt.invalidate()
        rt.frame(at: 5 / 60)
        #expect(try box("hspans") == blame)
        #expect(rt.element(byKey: "\(prefix)-wf-empty") != nil)
    }

    @Test func labelsStayInsideNarrowLayouts() throws {
        for (layout, width, key) in [(PerfLayout.bottomFull, Float(556), "bf-shdr-l"), (.rightFull, 508, "rf-qfoot")] {
            let rt = PerfLayoutHarness.seeded(layout, width: width)
            defer { rt.state.panel.close() }
            let area = try #require(rt.element(byKey: key)?.target)
            if layout.isRight {
                let controls = try #require(rt.element(byKey: "perf-controls")?.target)
                #expect(area[0] + area[2] <= controls[0] + 0.5)
            }
            for label in try texts(rt.elements(), in: key) {
                #expect(label.target[0] + label.target[2] <= area[0] + area[2] + 0.5)
            }
        }
        for height: Float in [280, 290, 340, 445, 455, 531, 535, 680] {
            let rt = PerfLayoutHarness.seeded(.rightFull, width: 1040, height: height)
            defer { rt.state.panel.close() }
            if let blame = rt.element(byKey: "rf-hspans")?.target {
                let rule = try #require(rt.element(byKey: "rf-cr")?.target)
                #expect(blame[1] + blame[3] <= rule[1] + 0.5, "height \(height)")
            }
        }
    }

    @Test func tooltipCardsBoundDescriptionsAndDifferentiateBudgets() throws {
        let detail = "Logical GPU textures & buffers"
        func tip(_ text: String) -> String {
            resolveGfxGauge(.gpu, gauges: [.init("gpu.logical", bytes: 16 << 20, detail: text)]).tooltip
        }
        let gpu = tip(detail + " (Metal)")
        #expect(gpu.contains("\n(Metal)") && !gpu.contains(detail))
        #expect(tip(detail).split(separator: "\n").count == 2)
        let atlas = PerfByteGauge("rune.cpu_atlas", bytes: 512 << 10, detail: "Rune CPU atlas — Tile raster cache")
        let cpu = resolveGfxGauge(.cpu, gauges: [atlas]).tooltip
        #expect(cpu.contains("\nTile raster cache") && !cpu.contains("Rune CPU atlas"))
        let huge = String(repeating: "🌿frame.", count: 40)
        let spans = [PerfSpanEntry("  ", durationUs: 9000),
                     PerfSpanEntry(huge, durationUs: 4200, stage: "runtime", sharePct: 68)]
        #expect(rankedSpans(spans, limit: 3).count == 1)
        let host = formatHostSpansTooltip(spans, topSystem: (huge, 3100))
        #expect(host.contains("…") && host.contains("(68%)"))
        #expect(host.split(separator: "\n").allSatisfy { $0.unicodeScalars.count <= 72 })
        let pace = computeDisplayPace(displayHz: 60, count: 240, p95: .init(lowerMs: 3.45, upperExclusiveMs: 3.5))
        let help = pace.tooltip(.active(drawnHz: 120), breaches: 2, capture: .live, workBudgetMs: 5)
        for part in ["Vsync 16.7 ms", "Work 5.0 ms", "2 over 5.0 ms work budget"] {
            #expect(help.contains(part))
        }
        let linux = primaryMemory(.init(residentBytes: 160 << 20, heapLiveBytes: 60 << 20), isWindows: false)
        #expect(formatNativeTooltip(linux).contains("Resident outside live heap"))
        let mac = primaryMemory(.init(footprintBytes: 150 << 20, heapLiveBytes: 75 << 20), isWindows: false)
        #expect(formatNativeTooltip(mac).contains("Process footprint outside live heap"))
        #expect(formatMemoryTooltip(primaryMemory(.init(residentBytes: 1), isWindows: false),
                                    slopeMb: nil, restDropMb: nil).contains("Heap live unavailable"))
        let full = ["pace", "hist-tray", "qfoot", "shdr-l", "avg", "spike", "wf-0", "wf-unattr",
                    "hsp-0", "cm", "cp", "ca", "mhdr-l", "mspark-tray", "msplit", "v-heap", "v-native",
                    "v-gfx", "v-alloc", "mf-l", "mf-r"]
        let tape = ["pace", "quantiles", "stg", "cache", "mem", "heap", "gfx", "alloc"]
        for (layout, prefix, keys) in [(PerfLayout.bottomFull, "bf", full), (.bottomTape, "bt", tape)] {
            let rt = PerfLayoutHarness.seeded(layout, width: 1320, unattributed: true)
            defer { rt.state.panel.close() }
            for key in keys {
                let card = try #require(rt.element(byKey: "\(prefix)-\(key)")?.help, "Missing \(prefix)-\(key)")
                #expect(card.contains("\n"), "Single line \(prefix)-\(key)")
                #expect(card.split(separator: "\n").allSatisfy { $0.unicodeScalars.count <= 72 }, "\(key) \(card)")
            }
        }
    }
}
