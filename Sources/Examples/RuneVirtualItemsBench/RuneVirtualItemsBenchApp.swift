import Foundation
import Rune
import RunePerf

/// Port of `crates/rune/examples/virtual_items_bench.rs`:
/// Paired alternating headless benchmark comparing `El.virtualItems` window shifts against
/// full `view` rebuilds on 200-node and 10,000-node canvases.
public struct VirtualItemsBenchResult: Sendable {
    public let total: Int
    public let visible: Int
    public let virtualP50Ms: Double
    public let virtualP95Ms: Double
    public let virtualViewRuns: Int
    public let virtualItemBuilds: Int
    public let rebuildP50Ms: Double
    public let rebuildP95Ms: Double
    public let rebuildViewRuns: Int
    public let rebuildItemBuilds: Int
}

public final class VirtualItemsBenchNode: @unchecked Sendable {
    public let key: String
    public let x: Float
    public let y: Float
    public let title: String
    public let progress: LiveText

    init(key: String, x: Float, y: Float, title: String, progress: LiveText) {
        self.key = key
        self.x = x
        self.y = y
        self.title = title
        self.progress = progress
    }
}

public struct VirtualItemsBenchState: Sendable {
    public var cam: Live<Vec2>
    public var canvas: VirtualItemsBenchCanvas
    public var useVirtual: Bool

    public init(cam: Live<Vec2>, canvas: VirtualItemsBenchCanvas, useVirtual: Bool) {
        self.cam = cam
        self.canvas = canvas
        self.useVirtual = useVirtual
    }
}

public final class VirtualItemsBenchCanvas: VirtualItems, @unchecked Sendable {
    public typealias State = VirtualItemsBenchState

    private let lock = NSLock()
    public let nodes: [VirtualItemsBenchNode]
    private var windowIndices: [Int] = []
    private var buildCountStorage: Int = 0
    private var viewCountStorage: Int = 0

    public init(total: Int) {
        let cols = max(1, Int(ceil(sqrt(Double(total)))))
        self.nodes = (0..<total).map { i in
            VirtualItemsBenchNode(
                key: "node-\(i)",
                x: Float(i % cols) * 150.0,
                y: Float(i / cols) * 90.0,
                title: String(format: "Node #%05d", i),
                progress: LiveText("\(i % 100)%")
            )
        }
    }

    public var count: Int {
        lock.withLock { windowIndices.count }
    }

    public func key(at index: Int) -> String {
        lock.withLock {
            let idx = windowIndices[min(max(0, index), max(0, windowIndices.count - 1))]
            return nodes[idx].key
        }
    }

    public func estimatedHeight(at index: Int) -> Float {
        74.0
    }

    public func build(at index: Int) -> El<VirtualItemsBenchState> {
        let nodeIndex = lock.withLock { windowIndices[min(max(0, index), max(0, windowIndices.count - 1))] }
        return buildNode(nodeIndex)
    }

    public func setWindow(start: Int, count: Int) {
        let n = max(1, nodes.count)
        let win = (0..<count).map { (start + $0) % n }
        lock.withLock { windowIndices = win }
    }

    public func currentWindow() -> [Int] {
        lock.withLock { windowIndices }
    }

    public func resetCounters() {
        lock.withLock {
            buildCountStorage = 0
            viewCountStorage = 0
        }
    }

    public func recordView() {
        lock.withLock { viewCountStorage += 1 }
    }

    public var buildCount: Int { lock.withLock { buildCountStorage } }
    public var viewCount: Int { lock.withLock { viewCountStorage } }

    public func buildNode(_ idx: Int) -> El<VirtualItemsBenchState> {
        lock.withLock { buildCountStorage += 1 }
        let node = nodes[idx]
        return col()
            .key(node.key)
            .size(136.0, 74.0)
            .absolute(x: node.x, y: node.y)
            .p(8.0)
            .gap(4.0)
            .rounded(6.0)
            .bg(Color(r: 0.14, g: 0.16, b: 0.20, a: 1.0))
            .border(1.0, Color(r: 0.28, g: 0.32, b: 0.38, a: 1.0))
            .child(text(node.title).font(TextStyle(size: 12.0, weight: 600.0)).color(.white))
            .child(
                liveText(node.progress)
                    .font(TextStyle(size: 11.0, weight: 400.0))
                    .color(Color(r: 0.7, g: 0.8, b: 0.9, a: 1.0))
            )
    }
}

private func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}

private func p95(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let idx = Int((Double(sorted.count - 1) * 0.95).rounded())
    return sorted[min(max(0, idx), sorted.count - 1)]
}

@main
public enum RuneVirtualItemsBenchApp {
    public static func runOne(
        total: Int,
        visible: Int,
        useVirtual: Bool,
        warmupFrames: Int = 20,
        measuredFrames: Int = 120
    ) -> (p50: Double, p95: Double, views: Int, builds: Int) {
        let canvas = VirtualItemsBenchCanvas(total: total)
        canvas.setWindow(start: 0, count: visible)
        let rt = Runtime<VirtualItemsBenchState>(
            state: VirtualItemsBenchState(cam: Live(.zero), canvas: canvas, useVirtual: useVirtual),
            viewport: Vec2(1200.0, 800.0),
            pixelScale: 2.0,
            systemDark: true
        ) { s, _ in
            s.canvas.recordView()
            let base: El<VirtualItemsBenchState> = el()
                .key("canvas")
                .wFull()
                .hFull()
                .clipSoft(0.0)
                .liveOffset(s.cam.binding)
            if s.useVirtual {
                return base.virtualItems(s.canvas)
            } else {
                let kids = s.canvas.currentWindow().map { s.canvas.buildNode($0) }
                return base.children(kids)
            }
        }

        var now = 0.0
        for f in 0..<warmupFrames {
            rt.state.cam.set(Vec2(-Float(f) * 20.0, 0.0))
            canvas.setWindow(start: (f * 4) % total, count: visible)
            if !useVirtual {
                rt.markNeedsCommit()
            }
            now += 1.0 / 120.0
            _ = rt.frame(at: now)
        }

        canvas.resetCounters()
        let clock = ContinuousClock()
        var timesMs: [Double] = []
        timesMs.reserveCapacity(measuredFrames)
        for f in 0..<measuredFrames {
            let start = ((warmupFrames + f) * 4) % total
            rt.state.cam.set(Vec2(-Float(warmupFrames + f) * 20.0, 0.0))
            canvas.nodes[(start + visible / 2) % total].progress.set("\((f * 3) % 100)%")
            canvas.setWindow(start: start, count: visible)
            if !useVirtual {
                rt.markNeedsCommit()
            }
            now += 1.0 / 120.0
            let t0 = clock.now
            _ = rt.frame(at: now)
            let dt = (clock.now - t0).components
            let ms = Double(dt.seconds) * 1e3 + Double(dt.attoseconds) * 1e-15
            timesMs.append(ms)
        }
        return (median(timesMs), p95(timesMs), canvas.viewCount, canvas.buildCount)
    }

    public static func runSuite(
        cases: [(total: Int, visible: Int)] = [(200, 40), (10_000, 60)],
        runs: Int = 5,
        warmupFrames: Int = 20,
        measuredFrames: Int = 120,
        verbose: Bool = true
    ) -> [VirtualItemsBenchResult] {
        var results: [VirtualItemsBenchResult] = []
        for (total, visible) in cases {
            var rP50: [Double] = []
            var rP95: [Double] = []
            var fP50: [Double] = []
            var fP95: [Double] = []
            var rViews = 0
            var rBuilds = 0
            var fViews = 0
            var fBuilds = 0

            for run in 0..<runs {
                let order = run.isMultiple(of: 2) ? [true, false] : [false, true]
                for useVirtual in order {
                    let res = runOne(
                        total: total,
                        visible: visible,
                        useVirtual: useVirtual,
                        warmupFrames: warmupFrames,
                        measuredFrames: measuredFrames
                    )
                    if useVirtual {
                        rP50.append(res.p50)
                        rP95.append(res.p95)
                        rViews = res.views
                        rBuilds = res.builds
                    } else {
                        fP50.append(res.p50)
                        fP95.append(res.p95)
                        fViews = res.views
                        fBuilds = res.builds
                    }
                }
            }

            let rp50 = median(rP50)
            let rp95 = median(rP95)
            let fp50 = median(fP50)
            let fp95 = median(fP95)

            if verbose {
                let usage = RunePerf.sampleUsage()
                print("canvas=\(total) visible=\(visible) (\(runs) paired alternating runs x \(measuredFrames) frames, rss=\(usage.residentBytes / (1024 * 1024)) MiB):")
                print(String(format: "  virtual_items remount: p50=%.3f ms  p95=%.3f ms  view_runs=%d  item_builds=%d", rp50, rp95, rViews, rBuilds))
                print(String(format: "  full view rebuild:     p50=%.3f ms  p95=%.3f ms  view_runs=%d  item_builds=%d", fp50, fp95, fViews, fBuilds))
                print(String(format: "  speedup: %.2fx (p50), %.2fx (p95)", fp50 / max(rp50, 1e-9), fp95 / max(rp95, 1e-9)))
            }

            results.append(VirtualItemsBenchResult(
                total: total,
                visible: visible,
                virtualP50Ms: rp50,
                virtualP95Ms: rp95,
                virtualViewRuns: rViews,
                virtualItemBuilds: rBuilds,
                rebuildP50Ms: fp50,
                rebuildP95Ms: fp95,
                rebuildViewRuns: fViews,
                rebuildItemBuilds: fBuilds
            ))
        }
        return results
    }

    public static func main() {
        #if DEBUG
        RuneStandardIO.error("virtual_items_bench: debug build; run with -c release for real numbers\n")
        #endif
        _ = runSuite()
    }
}
