import Foundation
import Rune
import RuneKit
import RunePerf

/// Headless benchmark for large and ordinary `Markdown` documents
/// (`crates/rune-kit/examples/markdown_large_bench/main.rs`).
public struct MarkdownLargeBenchState: Sendable {
    public var doc: String?

    public init(doc: String? = nil) {
        self.doc = doc
    }
}

public struct MarkdownLargeBenchRow: Sendable, Equatable {
    public let benchCase: String
    public let bytes: Int
    public let firstFrameMs: Double
    public let liveHeapMiB: Double
    public let nodes: Int
    public let cachedLayouts: Int
    public let shapedFirstFrame: UInt32
    public let scrollMedianMs: Double
    public let scrollP95Ms: Double
    public let scrollMaxMs: Double
    public let jumpEndMs: Double
}

@main
public enum RuneKitMarkdownLargeBenchApp {
    public static func view(_ s: MarkdownLargeBenchState, _ cx: inout Cx<MarkdownLargeBenchState>) -> El<MarkdownLargeBenchState> {
        let k = Kit.neutral(dark: cx.systemDark)
        if let md = s.doc {
            return col()
                .key("viewer")
                .wFull()
                .hFull()
                .scroll(stickBottom: false)
                .child(MarkdownView<MarkdownLargeBenchState>(md).selectable(true).build(k))
        }
        return col()
            .key("start-page")
            .wFull()
            .hFull()
            .center()
            .child(text("Open a Markdown file").key("title"))
            .child(el().key("hint").child(text("Press Ctrl+O to open")))
    }

    private static func heapLiveBytes() -> Int64 {
        if let counted = ProcessCountingAllocator.shared.heap() {
            return counted.liveBytes
        }
        #if canImport(Darwin)
        return Int64(ProcessSampler.sampleMallocZoneStats().sizeInUse)
        #else
        return Int64(ProcessSampler.sampleUsage().residentBytes)
        #endif
    }

    private static func mib(_ bytes: Int64) -> Double {
        Double(bytes) / (1024.0 * 1024.0)
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
    }

    public static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        let idx = Int((Double(sorted.count - 1) * p).rounded())
        return sorted[min(max(idx, 0), sorted.count - 1)]
    }

    private static func settle(_ rt: Runtime<MarkdownLargeBenchState>, clock: inout Double) {
        for _ in 0..<60 {
            clock += 1.0 / 60.0
            _ = rt.frame(at: clock)
            if rt.settled {
                break
            }
        }
    }

    public static func runCase(
        _ benchCase: String,
        markdown: String,
        scrollFrames: Int = 60
    ) -> MarkdownLargeBenchRow {
        let bytes = markdown.utf8.count
        let rt = Runtime(
            state: MarkdownLargeBenchState(doc: nil),
            viewport: Vec2(900.0, 700.0),
            pixelScale: 1.0,
            systemDark: true,
            view: view
        )
        var now = 0.0
        _ = rt.frame(at: now)
        settle(rt, clock: &now)
        let baseline = heapLiveBytes()

        // 1. First frame with the document mounted and shown.
        let tOpen = ContinuousClock.now
        now += 1.0 / 60.0
        rt.update(at: now) { s, _ in s.doc = markdown }
        _ = rt.frame(at: now)
        let firstFrameMs = elapsedMs(since: tOpen)
        let liveHeapMiB = mib(heapLiveBytes() - baseline)
        let stats = rt.stats
        let nodes = stats.layoutNodes
        let cachedLayouts = rt.textSystem.cachedLayoutCount
        let shapedFirstFrame = stats.shaped

        // Let any initial frame work settle before measuring scroll.
        for _ in 0..<3 {
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
        }

        // 2. Fast scroll sweep across the document (default 60 wheel frames).
        var scrollMs: [Double] = []
        scrollMs.reserveCapacity(max(0, scrollFrames))
        for _ in 0..<max(0, scrollFrames) {
            let t0 = ContinuousClock.now
            now += 1.0 / 60.0
            rt.wheel(WheelEvent(dx: 0, dy: -480.0), at: Vec2(450.0, 350.0), now: now)
            _ = rt.frame(at: now)
            scrollMs.append(elapsedMs(since: t0))
        }
        scrollMs.sort()
        let scrollMedianMs = percentile(scrollMs, 0.50)
        let scrollP95Ms = percentile(scrollMs, 0.95)
        let scrollMaxMs = scrollMs.last ?? 0.0

        // 3. Return to top, settle, then jump straight to the end of the document.
        now += 1.0 / 60.0
        rt.update(at: now) { _, tx in tx.scrollToInstant("viewer", x: 0.0, y: 0.0) }
        for _ in 0..<3 {
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
        }
        let tJump = ContinuousClock.now
        now += 1.0 / 60.0
        rt.update(at: now) { _, tx in
            tx.instant()
            tx.scrollToBottom("viewer")
        }
        _ = rt.frame(at: now)
        let jumpEndMs = elapsedMs(since: tJump)

        // Release document and rest cleanly before any subsequent case.
        now += 1.0 / 60.0
        rt.update(at: now) { s, _ in s.doc = nil }
        _ = rt.frame(at: now)
        settle(rt, clock: &now)
        rt.rest(at: now)

        return MarkdownLargeBenchRow(
            benchCase: benchCase,
            bytes: bytes,
            firstFrameMs: firstFrameMs,
            liveHeapMiB: liveHeapMiB,
            nodes: nodes,
            cachedLayouts: cachedLayouts,
            shapedFirstFrame: shapedFirstFrame,
            scrollMedianMs: scrollMedianMs,
            scrollP95Ms: scrollP95Ms,
            scrollMaxMs: scrollMaxMs,
            jumpEndMs: jumpEndMs
        )
    }

    public static func formatRow(_ r: MarkdownLargeBenchRow, json: Bool) -> String {
        if json {
            return String(
                format: "{\"case\":\"%@\",\"bytes\":%d,\"first_frame_ms\":%.3f,\"live_heap_mib\":%.3f,\"nodes\":%d,\"cached_layouts\":%d,\"shaped_first_frame\":%u,\"scroll_median_ms\":%.3f,\"scroll_p95_ms\":%.3f,\"scroll_max_ms\":%.3f,\"jump_end_ms\":%.3f}",
                r.benchCase,
                r.bytes,
                r.firstFrameMs,
                r.liveHeapMiB,
                r.nodes,
                r.cachedLayouts,
                r.shapedFirstFrame,
                r.scrollMedianMs,
                r.scrollP95Ms,
                r.scrollMaxMs,
                r.jumpEndMs
            )
        }
        return String(
            format: "BENCH case=%@ bytes=%d first_frame_ms=%.3f live_heap_mib=%.2f nodes=%d cached_layouts=%d shaped=%u scroll_med_ms=%.3f scroll_p95_ms=%.3f scroll_max_ms=%.3f jump_end_ms=%.3f",
            r.benchCase,
            r.bytes,
            r.firstFrameMs,
            r.liveHeapMiB,
            r.nodes,
            r.cachedLayouts,
            r.shapedFirstFrame,
            r.scrollMedianMs,
            r.scrollP95Ms,
            r.scrollMaxMs,
            r.jumpEndMs
        )
    }

    public static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        #if DEBUG
        if !args.contains("--allow-debug") {
            FileHandle.standardError.write(Data("markdown_large_bench: build with -c release (refusing debug build; pass --allow-debug to override)\n".utf8))
            exit(2)
        }
        #endif

        var caseArg = "all"
        var json = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--case":
                if i + 1 < args.count {
                    caseArg = args[i + 1]
                    i += 1
                }
            case "--json":
                json = true
            default:
                break
            }
            i += 1
        }

        var rows: [MarkdownLargeBenchRow] = []
        if caseArg == "all" || caseArg == "chat" {
            rows.append(runCase("chat_10block", markdown: MarkdownLargeBenchFixture.generateChatMessage()))
        }
        if caseArg == "all" || caseArg == "large" {
            rows.append(runCase("large_950kb", markdown: MarkdownLargeBenchFixture.generateLargeGuide()))
        }

        for r in rows {
            print(formatRow(r, json: json))
        }
    }
}
