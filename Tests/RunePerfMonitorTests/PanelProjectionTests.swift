import Foundation
import Rune
import Testing
@testable import RunePerfMonitor

@Suite("Performance panel projection and reports")
struct PanelProjectionTests {
    @Test func ceilingRisesImmediatelyAndUsesHysteresis() {
        var state = CeilState(budgetMs: 5)
        #expect(state.rungMs == 8)
        for bad in [Float.nan, .infinity, -4, 0] {
            stepCeil(&state, .sample(rawRung: bad, now: 0.01))
            #expect(state.rungMs == 8)
        }
        stepCeil(&state, .sample(rawRung: 32, now: 0.1))
        #expect(state.rungMs == 32)
        for now in [0.2, 1.999] {
            stepCeil(&state, .sample(rawRung: 8, now: now))
            #expect(state.rungMs == 32)
        }
        stepCeil(&state, .sample(rawRung: 8, now: 2))
        #expect(state.rungMs == 8)
        stepCeil(&state, .sample(rawRung: 48, now: 2.1))
        stepCeil(&state, .frozen)
        #expect(state.rungMs == 48)
        stepCeil(&state, .clear(baseCeil: 8))
        #expect(state.rungMs == 8)
        stepCeil(&state, .clear(baseCeil: .nan))
        #expect(state.rungMs == baseCeilMs)
        #expect(baseCeilForBudget(.greatestFiniteMagnitude).isFinite)
    }

    @Test func wrapsRingAndCollapsesCollinearPoints() throws {
        var ring = LiveRing()
        #expect(ring.isEmpty)
        for i in 0..<(plotCapacity + 25) {
            ring.push(.init(workMs: Float(i) * 0.1, p995Ms: 2, allocBytes: UInt64(i) * 100))
        }
        #expect(ring.count == plotCapacity)
        #expect(try #require(ring.getOldest(0)).workMs == 2.5)
        #expect(ring.getOldest(plotCapacity) == nil)
        #expect(ring.iterTail(3).count == 3)
        #expect(ring.maxAllocBytes == UInt64(plotCapacity + 24) * 100)
        var copy = LiveRing()
        ring.copyInto(&copy)
        #expect(copy.toArray() == Array(ring))
        copy.push(.init(workMs: 1, p995Ms: 2))
        #expect(copy.first == ring[1])
        #expect(ring.last != copy.last)
        copy.clear()
        copy.copyInto(&ring)
        #expect(ring.toArray().isEmpty)
        let grid = PixelGrid(spanPt: 300, scale: 2)
        #expect((1...plotCapacity).contains(grid.visible))
        #expect(grid.slotPos(0, count: 10) < grid.slotPos(9, count: 10))
        let bad = PixelGrid(spanPt: .nan, scale: .infinity)
        #expect(bad.spanPx.isFinite && bad.barPt.isFinite)
        var points = [Vec2]()
        for point in [Vec2(0, 10), Vec2(5, 10), Vec2(12, 10), Vec2(18, 4)] {
            pushCollinearPt(&points, x: point.x, y: point.y)
        }
        #expect(points == [Vec2(0, 10), Vec2(12, 10), Vec2(18, 4)])
    }

    @Test func layoutCyclesAndTemporarilyCompactsAtExactBoundaries() {
        let initial = PerfPanelState().layout
        #expect(initial == .bottomTape && initial.isBottom && initial.isCompact)
        #expect(initial.next == .bottomFull)
        #expect(initial.next.next == .rightTape)
        #expect(initial.next.next.next == .rightFull)
        #expect(initial.next.next.next.next == initial)
        for layout in PerfLayout.allCases {
            #expect(layout.toggleCompact.toggleCompact == layout)
            #expect(layout.toggleEdge.toggleEdge == layout)
            #expect(layout.toggleCompact.isCompact != layout.isCompact)
            #expect(layout.toggleCompact.isBottom == layout.isBottom)
            #expect(layout.toggleEdge.isBottom != layout.isBottom)
            #expect(layout.toggleEdge.isCompact == layout.isCompact)
        }
        for bad in [nil, 0, -10, Float.nan, .infinity] {
            #expect(bottomFullHeight(bad) == bottomFullHeight)
        }
        let caps: [(Float, Float)] = [(300, 156), (325, 156), (340, 163), (345, 165), (346, 166), (360, 166), (466, 166), (467, 166), (680, 166)]
        for (height, expected) in caps { #expect(bottomFullHeight(height) == expected) }
        #expect(PerfLayout.bottomTape.isForcedCompact(width: 1_000, height: 320))
        #expect(PerfLayout.bottomFull.effectiveForViewport(width: 1_000, height: 339) == .bottomTape)
        #expect(PerfLayout.bottomFull.effectiveForViewport(width: 1_000, height: 340) == .bottomFull)
        #expect(!PerfLayout.bottomFull.isForcedCompact(width: 1_000, height: .nan))
        #expect(!PerfLayout.bottomFull.isForcedCompact(width: 1_000, height: 0))
        #expect(rightFullWidth(420) < rightAutoTapeWidth)
        #expect(PerfLayout.rightFull.effectiveForViewport(width: 420, height: 360) == .rightTape)
        #expect(PerfLayout.rightFull.isForcedCompact(width: 507, height: 600))
        #expect(PerfLayout.rightFull.effectiveForViewport(width: 508, height: 600) == .rightFull)
    }

    @Test func formatKeysFollowExactlyWhatUsersSee() {
        let samples: [Double?] = [nil, .nan, -0.0, 0, 0.04, 0.05, 0.15, 0.24, 0.25, 0.35,
                                  0.015, 1.25, 2.675, 0.001, .greatestFiniteMagnitude]
        for a in samples {
            for b in samples {
                #expect((format1(a) == format1(b)) == (format1Key(a) == format1Key(b)))
                #expect((format2(a) == format2(b)) == (format2Key(a) == format2Key(b)))
                #expect((formatAllocMean(a) == formatAllocMean(b)) == (formatAllocMeanKey(a) == formatAllocMeanKey(b)))
            }
        }
        #expect(formatBytesMbKey(nil) != formatBytesMbKey(0))
        #expect(formatBytesMbKey(140 << 20) == formatBytesMbKey((140 << 20) + 128))
        let counts = CacheCounts(hits: 90, misses: 10)
        #expect(formatCachePct(counts).1 == formatCachePctKey(counts).1)
        #expect(format1(0.25) == "0.2")
        #expect(format2(2.675) == "2.67")
        #expect(format1(-0.001) == "0.0")
        #expect(format2(-0.0001) == "0.00")
        #expect(formatSignedRate(-0.01, twoDecimals: false) == "0.0 MB/s")
        #expect(formatSignedRate(1.25, twoDecimals: true) == "+1.25 MB/s")
        #expect(formatBinShort(.init(lowerMs: -0.0, upperExclusiveMs: 0.05), budgetMs: 5) == "0.0")
        #expect(formatBinShort(.init(lowerMs: 4.96, upperExclusiveMs: 5), budgetMs: 5) == "4.96")
        #expect(formatBinShort(.init(lowerMs: 4.996, upperExclusiveMs: 5), budgetMs: 5) == "4.99")
        #expect(formatRestDropMb(0) == "0 MB")
        #expect(formatRestDropMb(4) == "-4 MB")
        #expect(formatRestDropMb(-3) == "+3 MB")
        #expect(formatRestDropMb(.min) == "+9223372036854775808 MB")
    }

    @Test func lowDrawRateAndRepeatedUnchangedFramesCountAsPhantomWake() throws {
        let monitor = try WindowMonitor()
        monitor.setVisible(true)
        monitor.observeEncoded(at: 0, seq: 0, outcome: .unchanged, updateMs: nil, encodeMs: nil)
        monitor.draw(500_000, 1, 1, 0.5)
        monitor.draw(1_500_000, 2, 1, 0.5)
        for i in 0...25 {
            monitor.observeEncoded(at: 1 + Double(i) * 0.05, seq: UInt64(i + 10),
                                   outcome: .unchanged, updateMs: nil, encodeMs: nil)
        }
        guard case .phantomWake = monitor.snapshot(at: 2.25).activity else {
            Issue.record("Expected a phantom wake")
            return
        }
    }

    @Test func memoryPercentagesUsePairedCounters() {
        let mac = MemoryPoint(footprintBytes: 150 << 20, footprintPeakBytes: 180 << 20,
                              residentBytes: 210 << 20, residentPeakBytes: 250 << 20, heapLiveBytes: 75 << 20)
        let pm = primaryMemory(mac, isWindows: false)
        #expect(pm.kind == .footprint && pm.peakBytes == 180 << 20)
        #expect(memoryBreakdown(pm)?.heapPct == 50)
        let win = MemoryPoint(residentBytes: 160 << 20, residentPeakBytes: 200 << 20,
                              privateCommitBytes: 140 << 20, anonymousResidentBytes: 120 << 20, heapLiveBytes: 60 << 20)
        let privateWs = primaryMemory(win, isWindows: true)
        #expect(privateWs.kind == .privateWs && privateWs.sharedBytes == 40 << 20)
        #expect(privateWs.peakLabel == "RSS peak")
        #expect(memoryBreakdown(privateWs)?.heapPct == 50)
    }

    @Test func footerPrioritizesRestThenTheAvailablePlatformCounter() {
        var sample = MemoryPoint(residentBytes: 160 << 20, residentPeakBytes: 200 << 20,
                                 privateCommitBytes: 140 << 20, anonymousResidentBytes: 120 << 20,
                                 heapLiveBytes: 60 << 20)
        func values(_ primary: PrimaryMemory, _ rest: Int64? = nil) -> [String] {
            let footer = buildMemoryFooter(primary, restDropMb: rest)
            return [footer.leftLabel, footer.leftValue, footer.rightLabel, footer.rightValue]
        }
        let windows = primaryMemory(sample, isWindows: true)
        #expect(values(windows, 14) == ["RSS", "160 MB", "Rest", "-14 MB"])
        #expect(values(windows) == ["RSS", "160 MB", "Commit", "140 MB"])
        sample.privateCommitBytes = nil
        let linux = primaryMemory(sample, isWindows: false)
        #expect(values(linux) == ["Peak", "200 MB", "Anon", "120 MB"])
        var snapshot = PanelSnapshot()
        snapshot.process = .init(status: .available, samples: [sample])
        let summary = formatSummaryText(snapshot, isWindows: false)
        #expect(summary.contains("anon rss 120 MB") && summary.contains("| shared ~40 MB"))
        let mac = primaryMemory(.init(footprintBytes: 150 << 20, footprintPeakBytes: 180 << 20,
                                      residentBytes: 210 << 20, anonymousResidentBytes: 180 << 20,
                                      heapLiveBytes: 75 << 20), isWindows: false)
        #expect(values(mac, 6) == ["Peak", "180 MB", "Rest", "-6 MB"])
        #expect(values(mac) == ["Peak", "180 MB", "RSS", "210 MB"])
        #expect(mac.sharedBytes == nil && !formatMemoryTooltip(mac, slopeMb: nil, restDropMb: nil).contains("Shared "))
        sample.heapLiveBytes = 140 << 20
        let trimmed = primaryMemory(sample, isWindows: true)
        #expect(formatMemoryTooltip(trimmed, slopeMb: nil, restDropMb: nil).contains("trimmed/paged out"))
    }

    @Test func graphicsGaugePrefersExactKeysAndKeepsFallbackDetails() {
        let gauges: [PerfByteGauge] = [
            .init("custom.gpu_cache", bytes: 2 << 20), .init("gpu.logical", bytes: 18_600_000),
            .init("gpu.evictable", bytes: 15_200_000), .init("rune.cpu_atlas", bytes: 520 * 1024),
            .init("app.extra", bytes: 128, detail: "queue"),
        ]
        let gpu = resolveGfxGauge(.gpu, gauges: gauges)
        #expect(gpu.label == "GPU" && gpu.hasValue && gpu.value == "17.7 MB")
        for detail in ["evictable", "app.extra", "queue", "custom.gpu_cache"] {
            #expect(gpu.tooltip.contains(detail))
        }
        let cpu = resolveGfxGauge(.cpu, gauges: gauges)
        #expect(cpu.label == "CPU atlas" && cpu.value == "520 KB")
        #expect(!cpu.tooltip.contains("evictable"))
        let software = resolveGfxGauge(.gpu, gauges: [.init("rune.cpu_atlas", bytes: 640 * 1024)])
        #expect(software.label == "CPU atlas" && software.value == "640 KB")
        #expect(!resolveGfxGauge(.gpu, gauges: []).hasValue)
    }

    @Test func tapeTooltipsDistinguishFootprintResidentAndPrivateWorkingSet() {
        let sample = MemoryPoint(residentBytes: 160 << 20, residentPeakBytes: 200 << 20,
                                 privateCommitBytes: 140 << 20, anonymousResidentBytes: 120 << 20,
                                 heapLiveBytes: 60 << 20)
        let windows = formatMemoryTooltip(primaryMemory(sample, isWindows: true), slopeMb: 0.5, restDropMb: 4)
        for phrase in ["Private WS 120 MB (Task Manager)", "Heap live 60 MB (50%)",
                       "Non-heap private 60 MB (50%: alloc, GPU, stacks)", "RSS 160 MB (≈ 40 MB shared WS)",
                       "RSS peak 200 MB", "Commit 140 MB", "RSS slope +0.5 MB/s", "RSS rest -4 MB"] {
            #expect(windows.contains(phrase))
        }
        let linux = formatMemoryTooltip(primaryMemory(sample, isWindows: false), slopeMb: -0.2, restDropMb: 0)
        for phrase in ["RSS 160 MB", "Peak 200 MB", "Commit 140 MB", "Anon RSS 120 MB", "Shared 40 MB",
                       "Heap live 60 MB (38%)", "Slope -0.2 MB/s"] {
            #expect(linux.contains(phrase))
        }
        #expect(!linux.contains("Rest "))
        let footprint = MemoryPoint(footprintBytes: 150 << 20, footprintPeakBytes: 180 << 20,
                                    residentBytes: 210 << 20, heapLiveBytes: 75 << 20)
        let mac = formatMemoryTooltip(primaryMemory(footprint, isWindows: false), slopeMb: nil, restDropMb: -3)
        for phrase in ["Footprint 150 MB", "Peak 180 MB", "RSS 210 MB", "Heap live 75 MB (50%)",
                       "RSS rest +3 MB"] {
            #expect(mac.contains(phrase))
        }
    }

    @Test func fastPathsExcludeUnclassifiedVisitsAndUnprovenWrites() {
        let empty = RemountFastPathsReport(observedSamples: 5)
        #expect(formatRemountFastPath(empty) == ("0/0", false))
        #expect(!formatRemountFastPathHelp(empty).contains("%"))
        let active = RemountFastPathsReport(observedSamples: 12, bounded: 6, blockers: .init(boundaryStyle: 2))
        #expect(formatRemountFastPath(active) == ("6/8 (75%)", false))
        #expect(formatRemountFastPathHelp(active).contains("6/8 classified (75.0%"))
        #expect(formatRemountFastPathHelp(active).contains("style 2"))
        let nc = UploadFastPathsReport(observedSamples: 34, delta: .init(writeCalls: 34, patchedCalls: 4))
        #expect(formatUploadFastPath(nc) == ("0h/0f · 30nc+4p", false))
        let ncHelp = formatUploadFastPathHelp(nc)
        #expect(!ncHelp.contains("of 0 candidates") && !ncHelp.contains("fallbacks:"))
        #expect(ncHelp.contains("non-candidate 30 no-proof, 4 patched (0.0% of write calls)"))
        #expect(formatUploadFastPath(.init()).0 == "0h/0f · 0nc")
        #expect(!formatUploadFastPathHelp(.init()).contains("%"))
        let mixed = UploadFastPathsReport(observedSamples: 40,
                                          delta: .init(writeCalls: 40, patchedCalls: 5, prefixHits: 18,
                                                       prefixFallbacks: 2, rejectReasons: .init(layerOrEffectActive: 2)))
        #expect(formatUploadFastPath(mixed) == ("18h/2f (90%) · 15nc+5p", false))
        let help = formatUploadFastPathHelp(mixed)
        #expect(help.contains("90.0% of 20 candidates"))
        #expect(help.contains("45.0% of write calls"))
        #expect(help.contains("fallbacks: layer/effect 2"))
    }

    @Test func fastPathsPublishOnCadenceFreezeImmediatelyAndKeepSummarySchema() throws {
        let feed = PerfProcessFeed.manual(), panel = PerfPanelState().withLayout(.bottomFull)
        feed.pushSample(panelMemory(0, 120, 50))
        #expect(panel.fastPaths == nil)
        #expect(panel.show(feed, now: 0, clock: 0).changed)
        #expect(panel.fastPaths == nil)
        func push(_ at: Double, _ seq: UInt64, _ bounded: UInt64, _ hits: UInt64) {
            let upload = UploadFastPathSnapshot(writeCalls: seq, prefixHits: hits)
                .withProducer(deviceEpoch: 1, statsEpoch: 1)
            panel.observer.observe(.fastPaths(.init(gateEpoch: 1, seq: seq,
                                                   remount: .init(producerID: 7, bounded: bounded), upload: upload)))
            panel.draw(at: at, seq, 2)
        }
        push(0.05, 1, 10, 4)
        push(0.1, 2, 13, 5)
        #expect(!panel.tick(feed, 0.1).changed && panel.fastPaths == nil)
        #expect(panel.tick(feed, 0.25).changed)
        #expect(panel.fastPaths?.remount.bounded == 3)
        #expect(panel.fastPaths?.upload?.prefixHits == 1)
        push(0.4, 3, 19, 6)
        #expect(!panel.tick(feed, 0.4).changed)
        #expect(panel.fastPaths?.remount.bounded == 3)
        panel.control(.freeze, at: 0.45, feed: feed)
        #expect(panel.fastPaths?.remount.bounded == 9)
        let summary = formatSummaryJSON(try #require(panel.snapshot))
        #expect(summary.contains(summarySchemaVersion))
        #expect(!summary.contains("fastPaths"))
    }

    @Test func summaryTextAndJSONMatchRustFixtures() throws {
        // FNV-1a over the UTF-8 wire formats from rune-perf-monitor.
        func checksum(_ text: String) -> UInt64 {
            text.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        }
        var snap = PanelSnapshot()
        snap.process.status = .waiting
        #expect(checksum(formatSummaryText(snap)) == 0x6bbce22b18e70388)
        #expect(checksum(formatSummaryJSON(snap)) == 0xc3623c0160da0c4e)
        snap.window.revision = 55
        snap.window.capture = .frozen
        snap.window.activity = .phantomWake(unchangedHz: 22.4)
        snap.window.meanAllocBytes = 2_097_152
        snap.window.dominantBreachStage = .systemFontFallback
        snap.window.eligibleStageFrames = 95
        snap.window.latency = .init(count: 120, minimumSamples: 100, breaches: 4, verdict: .breach,
                                    p50: .init(lowerMs: 0.01, upperExclusiveMs: 0.08),
                                    p995: .init(lowerMs: 20), meanMs: 2.675, maxMs: 20.4)
        snap.window.caches.memo = .init(hits: 31, misses: 17)
        snap.window.caches.paint = .init(hits: 111, misses: 1)
        snap.window.meanStages = .init(groupMs: [("host", 1.25), ("view", 0), ("layout", 1), ("text", 0),
                                                 ("paint", .nan), ("encodeSubmit", 1), ("pacing", 0), ("other", 2)])
        let memory = MemoryPoint(residentBytes: 160 << 20, residentPeakBytes: 200 << 20, privateCommitBytes: 140 << 20,
                                 anonymousResidentBytes: 120 << 20, heapLiveBytes: 60 << 20)
        snap.process = .init(revision: 12, status: .available, samples: [memory],
                             rssSlopeBytesPerSec: 1_310_720, lastRestDropBytes: -3_145_728)
        let attr = PerfAttribution(spans: [.init("host\n\"sync\"", durationUs: 1_234, stage: "runtime", sharePct: 99.25),
                                           .init("io", durationUs: 22_257)],
                                   gauges: [.init("pins 🦋", bytes: 4_096, detail: "cached → pins"), .init("empty", bytes: 0)])
        let text = formatSummaryText(snap, title: "β\t🍀", attribution: attr, isWindows: false)
        let json = formatSummaryJSON(snap, title: "β\t🍀", attribution: attr, isWindows: false)
        #expect(text.contains(" | commit 140 MB | shared ~40 MB | heap 60 MB"))
        #expect(checksum(text) == 0x002ce6b81ad5926d)
        #expect(checksum(json) == 0xe9420fc9714eb010)
        let parsed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(parsed["schema"] as? String == summarySchemaVersion)
        #expect(parsed["title"] as? String == "β\t🍀")
        #expect((parsed["spans"] as? [[String: Any]])?.first?["name"] as? String == "host\n\"sync\"")
        let windows = formatSummaryText(snap, isWindows: true)
        #expect(windows.contains("private ws 120 MB | rss 160 MB | rssPeak 200 MB | sharedWs ~40 MB | commit 140 MB"))
        #expect(windows.contains("nonHeapPrivate 60 MB (50%)"))
    }
}
