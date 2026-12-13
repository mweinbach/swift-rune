import Foundation
import Rune
import RuneMotion
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(WinSDK)
import WinSDK
#endif
#if canImport(Metal)
import Metal
#endif

/// Port of `crates/rune/examples/cpu_vs_software_gpu_bench.rs`:
/// Paired, alternating off-screen benchmark comparing `CpuPainter` against offscreen GPU
/// rendering (`OffscreenGPURenderer`) across hover, 12,500-instance canvas, scroll, spring,
/// backdrop blur, degraded fallback (`NeedsGpu.filteredLayer` / `.rotatedLayer`), memory,
/// and cold mid-session handover scenarios.
public enum CpuVsGpuHandoverTrigger: String, Sendable, Equatable {
    case none
    case rotate
    case blur
}

public struct CpuVsGpuShellState: Sendable {
    public var hovered: Int
    public var trigger: CpuVsGpuHandoverTrigger

    public init(hovered: Int = 0, trigger: CpuVsGpuHandoverTrigger = .none) {
        self.hovered = hovered
        self.trigger = trigger
    }
}

public struct CpuVsGpuScrollState: Sendable {
    public var backdropBlur: Bool
    public init(backdropBlur: Bool = false) { self.backdropBlur = backdropBlur }
}

public struct CpuVsGpuSpringState: Sendable {
    public var phase: Int
    public init(phase: Int = 0) { self.phase = phase }
}

public struct CpuVsGpuMemSample: Sendable, Equatable {
    public var privateMiB: Double
    public var rssMiB: Double
    public var peakMiB: Double

    public init(privateMiB: Double = 0, rssMiB: Double = 0, peakMiB: Double = 0) {
        self.privateMiB = privateMiB
        self.rssMiB = rssMiB
        self.peakMiB = peakMiB
    }
}

public struct CpuVsGpuScenarioReport: Sendable {
    public var name: String
    public var cpuRenderMedianMs: Double
    public var gpuRenderMedianMs: Double
    public var dirtyTilesMedian: Double
    public var totalTiles: Int
    public var scrollFastHits: Int
    public var scrollFrames: Int
}

public struct CpuVsGpuHandoverReport: Sendable {
    public var kind: String
    public var detectedReason: NeedsGpu
    public var isDegradable: Bool
    public var gpuInitMs: Double
    public var firstFrameMs: Double
    public var totalMs: Double
    public var uiLiveFrames: Int
    public var uiMaxFrameMs: Double
    public var beforePrivateMiB: Double
    public var afterPrivateMiB: Double
}

public func cpuVsGpuShellView(_ s: CpuVsGpuShellState, _ cx: inout Cx<CpuVsGpuShellState>) -> El<CpuVsGpuShellState> {
    let bg = oklch(0.15, 0.01, 260.0)
    let card = oklch(0.20, 0.01, 260.0)
    let border = oklch(0.30, 0.01, 260.0)
    let accent = oklch(0.62, 0.16, 245.0)
    let muted = oklch(0.72, 0.01, 260.0)

    let titlebar: El<CpuVsGpuShellState> = row()
        .wFull().h(40.0).px(16.0).centerY().bg(card).border(1.0, border)
        .child(text("Desktop shell benchmark").color(.white).grow(1.0))
        .child(text("sRGB blend").color(muted))

    let sidebarRows: [El<CpuVsGpuShellState>] = (0..<16).map { i in
        row()
            .key("side-\(i)").wFull().h(32.0).px(10.0).gap(8.0).centerY().rounded(6.0)
            .bg(i == s.hovered ? accent : card)
            .child(el().size(12.0, 12.0).rounded(6.0).bg(oklch(0.68, 0.14, Float(i * 23))))
            .child(text("Workspace item \(i + 1)").color(.white).grow(1.0))
            .child(text("\(3 + i * 5)m").color(muted))
    }
    let sidebar: El<CpuVsGpuShellState> = col().w(260.0).hFull().p(8.0).gap(4.0).bg(card).children(sidebarRows)

    let cards: [El<CpuVsGpuShellState>] = (0..<6).map { i in
        col()
            .key("card-\(i)").wFull().p(14.0).gap(6.0).rounded(8.0)
            .bg(card).border(1.0, border)
            .child(text("Message card \(i + 1)").color(.white))
            .child(
                text("A realistic desktop row with wrapped body copy, rounded cards, borders, and a shadowed composer bar.")
                    .color(muted).wrapText()
            )
    }

    let composer: El<CpuVsGpuShellState> = row()
        .wFull().h(52.0).px(16.0).centerY().rounded(10.0)
        .bg(card).border(1.0, border)
        .shadow(Shadow(y: 4.0, blur: 14.0, color: Color.black.alpha(0.35)))
        .child(text("Ask anything...").color(muted).grow(1.0))
        .child(el().size(28.0, 28.0).rounded(14.0).bg(accent))

    var main: El<CpuVsGpuShellState> = col().grow(1.0).hFull().p(20.0).gap(12.0).children(cards).child(composer)
    switch s.trigger {
    case .none:
        break
    case .rotate:
        main = main.child(el().key("needs-gpu-rotate").size(220.0, 48.0).rounded(8.0).bg(accent).rotate(0.15)
            .child(text("Rotated").color(.white)))
    case .blur:
        main = main.child(el().key("needs-gpu-blur").size(220.0, 48.0).rounded(8.0).bg(accent.alpha(0.85)).blur(8.0))
    }

    return col()
        .wFull().hFull().bg(bg)
        .child(titlebar)
        .child(row().wFull().grow(1.0).child(sidebar).child(main))
}

public func cpuVsGpuScrollView(_ s: CpuVsGpuScrollState, _ cx: inout Cx<CpuVsGpuScrollState>) -> El<CpuVsGpuScrollState> {
    let rows: [El<CpuVsGpuScrollState>] = (0..<200).map { i in
        row()
            .wFull().h(52.0).px(16.0).gap(12.0).centerY().border(1.0, oklch(0.24, 0.01, 260.0))
            .child(el().size(32.0, 32.0).rounded(8.0).bg(oklch(0.66, 0.16, Float((i * 37) % 360))))
            .child(
                col().grow(1.0).gap(2.0)
                    .child(text("Timeline item #\(i + 1)").color(.white))
                    .child(text("Secondary metadata line for scroll benchmark").color(oklch(0.70, 0.01, 260.0)))
            )
            .child(text(String(format: "%02d:%02d", (i / 60) % 24, i % 60)).color(oklch(0.62, 0.01, 260.0)))
    }
    let list: El<CpuVsGpuScrollState> = col()
        .key("scroll-list").wFull().hFull()
        .scroll(ScrollSpec(stickBottom: false))
        .child(col().wFull().children(rows))
    let root: El<CpuVsGpuScrollState> = el().wFull().hFull().bg(oklch(0.14, 0.01, 260.0)).child(list)
    if s.backdropBlur {
        let bar: El<CpuVsGpuScrollState> = el()
            .pin(right: 0.0, bottom: 0.0, left: 0.0)
            .h(60.0)
            .bg(oklch(0.20, 0.02, 260.0).alpha(0.6))
            .backdropBlur(20.0)
        return root.child(bar)
    }
    return root
}

public func cpuVsGpuSpringView(_ s: CpuVsGpuSpringState, _ cx: inout Cx<CpuVsGpuSpringState>) -> El<CpuVsGpuSpringState> {
    let spring = Spring(duration: 0.45, bounce: 0.15)
    let flipped = !s.phase.isMultiple(of: 2)
    let rows: [El<CpuVsGpuSpringState>] = (0..<4).map { r in
        let cols: [El<CpuVsGpuSpringState>] = (0..<6).map { c in
            let idx = r * 6 + c
            let dx: Float = (flipped ? 18.0 : -18.0) * (idx.isMultiple(of: 2) ? 1.0 : -1.0)
            let dy: Float = (flipped ? 12.0 : -12.0) * (r.isMultiple(of: 2) ? 1.0 : -1.0)
            let hue = Float((idx * 15 + (flipped ? 90 : 0)) % 360)
            return col()
                .key("tile-\(idx)").grow(1.0).hFull().p(12.0).gap(6.0).rounded(10.0)
                .bg(oklch(0.28, 0.07, hue)).border(1.0, oklch(0.45, 0.10, hue))
                .offset(dx, dy).motion(spring)
                .child(text("Card \(idx + 1)").color(.white))
                .child(text("Full-window spring").color(oklch(0.82, 0.02, hue)))
        }
        return row().wFull().grow(1.0).gap(12.0).children(cols)
    }
    return col().wFull().hFull().p(20.0).gap(12.0).bg(oklch(0.13, 0.01, 260.0)).children(rows)
}

@main
public enum RuneCpuVsSoftwareGpuBenchApp {
    public static let width: Int = 1280
    public static let height: Int = 800
    public static let scale: Float = 1.0
    public static let frameRounds: Int = 11
    public static let memRounds: Int = 7
    public static let handoverRounds: Int = 7
    public static let canvasCount: Int = 12_500

    public static func painterThreads() -> Int {
        min(6, max(1, ProcessInfo.processInfo.activeProcessorCount))
    }

    public static func sampleMemory() -> CpuVsGpuMemSample {
        let mib = 1024.0 * 1024.0
        #if os(macOS) && canImport(Darwin)
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { raw in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, raw)
            }
        }
        guard rc == 0 else { return CpuVsGpuMemSample() }
        return CpuVsGpuMemSample(
            privateMiB: Double(info.ri_phys_footprint) / mib,
            rssMiB: Double(info.ri_resident_size) / mib,
            peakMiB: Double(info.ri_lifetime_max_phys_footprint) / mib
        )
        #elseif os(Linux)
        guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else {
            return CpuVsGpuMemSample()
        }
        func kib(_ prefix: String) -> Double {
            for line in status.split(separator: "\n") where line.hasPrefix(prefix) {
                let rest = line.dropFirst(prefix.count)
                if let token = rest.split(whereSeparator: \.isWhitespace).first, let val = Double(token) {
                    return val / 1024.0
                }
            }
            return 0
        }
        let rss = kib("VmRSS:")
        return CpuVsGpuMemSample(privateMiB: rss, rssMiB: rss, peakMiB: kib("VmHWM:"))
        #else
        return CpuVsGpuMemSample()
        #endif
    }

    private static func stats(_ values: [Double]) -> (median: Double, min: Double, max: Double) {
        guard !values.isEmpty else { return (0, 0, 0) }
        let sorted = values.sorted()
        return (sorted[sorted.count / 2], sorted[0], sorted[sorted.count - 1])
    }

    private static func elapsedMs(since t0: ContinuousClock.Instant, clock: ContinuousClock) -> Double {
        let dt = (clock.now - t0).components
        return Double(dt.seconds) * 1e3 + Double(dt.attoseconds) * 1e-15
    }

    /// Strips degradable GPU-only layer modifiers (layer blur / arbitrary rotation) for CPU fallback painting.
    public static func makeDegradedScene(from scene: CpuBootScene) -> CpuBootScene {
        var copy = scene
        copy.srgbBlend = true
        copy.nativeSurfaces = false
        copy.compositor = false
        for i in copy.instances.indices {
            if copy.instances[i].params.y == KIND_LAYER {
                copy.instances[i].params.z = 0.0
                copy.instances[i].border.y = 0.0
            }
        }
        return copy
    }

    public static func canvasInstances(frame: Int, count: Int = canvasCount) -> [RenderInstance] {
        let cols = 125
        let rows = max(1, count / cols)
        let cellW = Float(width) / Float(cols)
        let cellH = Float(height) / Float(rows)
        let shift = Float(frame % 7)
        var out: [RenderInstance] = []
        out.reserveCapacity(rows * cols)
        for r in 0..<rows {
            for c in 0..<cols {
                let idx = r * cols + c
                let x = Float(c) * cellW + (shift * 0.5) - 1.5
                let y = Float(r) * cellH + Float((frame + idx) % 3) * 0.5
                let t = Float((idx + frame * 11) % 256) / 255.0
                out.append(RenderInstance(
                    rect: SIMD4<Float>(x, y, max(cellW - 1.5, 2.0), max(cellH - 1.5, 2.0)),
                    radii: SIMD4<Float>(repeating: 2.0),
                    fill: SIMD4<Float>(0.2 + 0.6 * t, 0.35 + 0.4 * (1.0 - t), 0.75, 1.0),
                    params: SIMD4<Float>(0, KIND_RECT, 0, 1)
                ))
            }
        }
        return out
    }

    private static func makeRuntime<S>(_ state: S, view: @escaping (S, inout Cx<S>) -> El<S>) -> Runtime<S> {
        let rt = Runtime<S>(
            state: state,
            viewport: Vec2(Float(width) / scale, Float(height) / scale),
            pixelScale: scale,
            systemDark: true,
            view: view
        )
        rt.srgbBlend = true
        return rt
    }

    public static func benchHover(
        gpu: OffscreenGPURenderer?,
        rounds: Int = frameRounds,
        framesPerRound: Int = 20,
        verbose: Bool = true
    ) throws -> CpuVsGpuScenarioReport {
        let cpuRt = makeRuntime(CpuVsGpuShellState(), view: cpuVsGpuShellView)
        let gpuRt = makeRuntime(CpuVsGpuShellState(), view: cpuVsGpuShellView)
        let painter = CpuPainter(threads: painterThreads())
        var target = CpuBootTarget(width: width, height: height)
        let clock = ContinuousClock()
        var now = 0.0

        for i in 0..<4 {
            now += 1.0 / 60.0
            cpuRt.update(at: now) { s, _ in s.hovered = i % 2 }
            _ = try painter.paint(CpuBootScene(frame: cpuRt.renderFrame(at: now)), into: &target)
            gpuRt.update(at: now) { s, _ in s.hovered = i % 2 }
            let rf = gpuRt.renderFrame(at: now)
            if let gpu { _ = try gpu.renderOffscreen(rf) }
        }

        var cpuR: [Double] = []
        var gpuR: [Double] = []
        var dirty: [Double] = []
        var totalTiles = 0

        for round in 0..<rounds {
            func runCpu(step: Int) throws {
                var r: [Double] = []
                for f in 0..<framesPerRound {
                    now += 1.0 / 60.0
                    cpuRt.update(at: now) { s, _ in s.hovered = (step + f) % 2 }
                    let rf = cpuRt.renderFrame(at: now)
                    let t1 = clock.now
                    let painted = try painter.paint(CpuBootScene(frame: rf), into: &target)
                    r.append(elapsedMs(since: t1, clock: clock))
                    dirty.append(Double(painted.dirtyTiles))
                    totalTiles = painted.tiles
                }
                cpuR.append(stats(r).median)
            }
            func runGpu(step: Int) throws {
                var r: [Double] = []
                for f in 0..<framesPerRound {
                    now += 1.0 / 60.0
                    gpuRt.update(at: now) { s, _ in s.hovered = (step + f) % 2 }
                    let rf = gpuRt.renderFrame(at: now)
                    let t1 = clock.now
                    if let gpu { _ = try gpu.renderOffscreen(rf) }
                    r.append(elapsedMs(since: t1, clock: clock))
                }
                gpuR.append(stats(r).median)
            }
            let step = round * framesPerRound
            if round.isMultiple(of: 2) { try runCpu(step: step); try runGpu(step: step) }
            else { try runGpu(step: step); try runCpu(step: step) }
        }

        let cs = stats(cpuR)
        let gs = stats(gpuR)
        let dirtyMed = stats(dirty).median
        if verbose {
            print(String(
                format: "SCENARIO hover (small-damage, dirty=%.0f/%d tiles): cpu_render_med=%.3f ms (min=%.3f max=%.3f) | gpu_render_med=%.3f ms (min=%.3f max=%.3f) | ratio_gpu_over_cpu=%.2fx",
                dirtyMed, totalTiles, cs.median, cs.min, cs.max, gs.median, gs.min, gs.max, gs.median / max(cs.median, 1e-6)
            ))
        }
        return CpuVsGpuScenarioReport(
            name: "hover",
            cpuRenderMedianMs: cs.median,
            gpuRenderMedianMs: gs.median,
            dirtyTilesMedian: dirtyMed,
            totalTiles: totalTiles,
            scrollFastHits: 0,
            scrollFrames: 0
        )
    }

    public static func benchCanvas(
        gpu: OffscreenGPURenderer?,
        instanceCount: Int = canvasCount,
        rounds: Int = frameRounds,
        framesPerRound: Int = 10,
        verbose: Bool = true
    ) throws -> CpuVsGpuScenarioReport {
        let painter = CpuPainter(threads: painterThreads())
        var target = CpuBootTarget(width: width, height: height)
        let clear = SIMD4<Float>(0.1, 0.1, 0.12, 1.0)
        let clock = ContinuousClock()
        var cpuMs: [Double] = []
        var gpuMs: [Double] = []
        var totalTiles = 0

        for round in 0..<rounds {
            func runCpu(base: Int) throws {
                var times: [Double] = []
                for f in 0..<framesPerRound {
                    let inst = canvasInstances(frame: base + f, count: instanceCount)
                    let scene = CpuBootScene(instances: inst, size: (width, height), clear: clear, srgbBlend: true)
                    let t0 = clock.now
                    let painted = try painter.paint(scene, into: &target)
                    times.append(elapsedMs(since: t0, clock: clock))
                    totalTiles = painted.tiles
                }
                cpuMs.append(stats(times).median)
            }
            func runGpu(base: Int) throws {
                var times: [Double] = []
                for f in 0..<framesPerRound {
                    let inst = canvasInstances(frame: base + f, count: instanceCount)
                    let rf = RenderFrame(width: width, height: height, srgbBlend: true, clearColor: clear, instances: inst)
                    let t0 = clock.now
                    if let gpu { _ = try gpu.renderOffscreen(rf) }
                    times.append(elapsedMs(since: t0, clock: clock))
                }
                gpuMs.append(stats(times).median)
            }
            let base = round * framesPerRound
            if round.isMultiple(of: 2) { try runCpu(base: base); try runGpu(base: base) }
            else { try runGpu(base: base); try runCpu(base: base) }
        }

        let cs = stats(cpuMs)
        let gs = stats(gpuMs)
        if verbose {
            print(String(
                format: "SCENARIO canvas_%d (%d instances): cpu_render_med=%.3f ms (min=%.3f max=%.3f) | gpu_render_med=%.3f ms (min=%.3f max=%.3f) | ratio_gpu_over_cpu=%.2fx",
                instanceCount, instanceCount, cs.median, cs.min, cs.max, gs.median, gs.min, gs.max, gs.median / max(cs.median, 1e-6)
            ))
        }
        return CpuVsGpuScenarioReport(
            name: "canvas_\(instanceCount)",
            cpuRenderMedianMs: cs.median,
            gpuRenderMedianMs: gs.median,
            dirtyTilesMedian: Double(totalTiles),
            totalTiles: totalTiles,
            scrollFastHits: 0,
            scrollFrames: 0
        )
    }

    public static func benchScroll(
        gpu: OffscreenGPURenderer?,
        backdropBlur: Bool,
        label: String,
        rounds: Int = frameRounds,
        framesPerRound: Int = 20,
        verbose: Bool = true
    ) throws -> CpuVsGpuScenarioReport {
        let cpuRt = makeRuntime(CpuVsGpuScrollState(backdropBlur: backdropBlur), view: cpuVsGpuScrollView)
        let gpuRt = makeRuntime(CpuVsGpuScrollState(backdropBlur: backdropBlur), view: cpuVsGpuScrollView)
        let painter = CpuPainter(threads: painterThreads())
        var target = CpuBootTarget(width: width, height: height)
        let clock = ContinuousClock()
        var now = 0.0

        for _ in 0..<4 {
            now += 1.0 / 60.0
            _ = try painter.paint(CpuBootScene(frame: cpuRt.renderFrame(at: now)), into: &target)
            let rf = gpuRt.renderFrame(at: now)
            if let gpu { _ = try gpu.renderOffscreen(rf) }
        }

        var cpuR: [Double] = []
        var gpuR: [Double] = []
        var dirty: [Double] = []
        var scrollHits = 0
        var scrollFrames = 0
        var totalTiles = 0

        for round in 0..<rounds {
            let dir: Float = round.isMultiple(of: 2) ? -16.0 : 16.0
            func runCpu() throws {
                var r: [Double] = []
                for _ in 0..<framesPerRound {
                    now += 1.0 / 60.0
                    cpuRt.wheel(WheelEvent(dx: 0, dy: dir, precise: true), at: Vec2(Float(width) * 0.5, Float(height) * 0.5), now: now)
                    let rf = cpuRt.renderFrame(at: now)
                    let t1 = clock.now
                    let p = try painter.paint(CpuBootScene(frame: rf), into: &target)
                    r.append(elapsedMs(since: t1, clock: clock))
                    scrollFrames += 1
                    if p.scrolled != nil { scrollHits += 1 }
                    dirty.append(Double(p.dirtyTiles))
                    totalTiles = p.tiles
                }
                cpuR.append(stats(r).median)
            }
            func runGpu() throws {
                var r: [Double] = []
                for _ in 0..<framesPerRound {
                    now += 1.0 / 60.0
                    gpuRt.wheel(WheelEvent(dx: 0, dy: dir, precise: true), at: Vec2(Float(width) * 0.5, Float(height) * 0.5), now: now)
                    let rf = gpuRt.renderFrame(at: now)
                    let t1 = clock.now
                    if let gpu { _ = try gpu.renderOffscreen(rf) }
                    r.append(elapsedMs(since: t1, clock: clock))
                }
                gpuR.append(stats(r).median)
            }
            if round.isMultiple(of: 2) { try runCpu(); try runGpu() }
            else { try runGpu(); try runCpu() }
        }

        let cs = stats(cpuR)
        let gs = stats(gpuR)
        let dirtyMed = stats(dirty).median
        if verbose {
            print(String(
                format: "SCENARIO %@ (dirty=%.0f/%d tiles, scroll_fast_path=%d/%d): cpu_render_med=%.3f ms | gpu_render_med=%.3f ms | ratio_gpu_over_cpu=%.2fx",
                label, dirtyMed, totalTiles, scrollHits, scrollFrames, cs.median, gs.median, gs.median / max(cs.median, 1e-6)
            ))
        }
        return CpuVsGpuScenarioReport(
            name: label,
            cpuRenderMedianMs: cs.median,
            gpuRenderMedianMs: gs.median,
            dirtyTilesMedian: dirtyMed,
            totalTiles: totalTiles,
            scrollFastHits: scrollHits,
            scrollFrames: scrollFrames
        )
    }

    public static func benchSpring(
        gpu: OffscreenGPURenderer?,
        rounds: Int = frameRounds,
        framesPerRound: Int = 16,
        verbose: Bool = true
    ) throws -> CpuVsGpuScenarioReport {
        let cpuRt = makeRuntime(CpuVsGpuSpringState(), view: cpuVsGpuSpringView)
        let gpuRt = makeRuntime(CpuVsGpuSpringState(), view: cpuVsGpuSpringView)
        let painter = CpuPainter(threads: painterThreads())
        var target = CpuBootTarget(width: width, height: height)
        let clock = ContinuousClock()
        var now = 0.0

        _ = try painter.paint(CpuBootScene(frame: cpuRt.renderFrame(at: 0)), into: &target)
        let rf0 = gpuRt.renderFrame(at: 0)
        if let gpu { _ = try gpu.renderOffscreen(rf0) }

        var cpuR: [Double] = []
        var gpuR: [Double] = []
        var dirty: [Double] = []
        var totalTiles = 0

        for round in 0..<rounds {
            let phase = round + 1
            func runCpu() throws {
                cpuRt.update(at: now) { s, _ in s.phase = phase }
                var r: [Double] = []
                for _ in 0..<framesPerRound {
                    now += 1.0 / 60.0
                    let rf = cpuRt.renderFrame(at: now)
                    let t1 = clock.now
                    let p = try painter.paint(CpuBootScene(frame: rf), into: &target)
                    r.append(elapsedMs(since: t1, clock: clock))
                    dirty.append(Double(p.dirtyTiles))
                    totalTiles = p.tiles
                }
                cpuR.append(stats(r).median)
            }
            func runGpu() throws {
                gpuRt.update(at: now) { s, _ in s.phase = phase }
                var r: [Double] = []
                for _ in 0..<framesPerRound {
                    now += 1.0 / 60.0
                    let rf = gpuRt.renderFrame(at: now)
                    let t1 = clock.now
                    if let gpu { _ = try gpu.renderOffscreen(rf) }
                    r.append(elapsedMs(since: t1, clock: clock))
                }
                gpuR.append(stats(r).median)
            }
            if round.isMultiple(of: 2) { try runCpu(); try runGpu() }
            else { try runGpu(); try runCpu() }
        }

        let cs = stats(cpuR)
        let gs = stats(gpuR)
        let dirtyMed = stats(dirty).median
        if verbose {
            print(String(
                format: "SCENARIO spring (full-window, dirty=%.0f/%d tiles): cpu_render_med=%.3f ms | gpu_render_med=%.3f ms | ratio_gpu_over_cpu=%.2fx",
                dirtyMed, totalTiles, cs.median, gs.median, gs.median / max(cs.median, 1e-6)
            ))
        }
        return CpuVsGpuScenarioReport(
            name: "spring",
            cpuRenderMedianMs: cs.median,
            gpuRenderMedianMs: gs.median,
            dirtyTilesMedian: dirtyMed,
            totalTiles: totalTiles,
            scrollFastHits: 0,
            scrollFrames: 0
        )
    }

    public static func benchDegradedFallback(
        trigger: CpuVsGpuHandoverTrigger,
        expected: NeedsGpu,
        label: String,
        rounds: Int = frameRounds,
        framesPerRound: Int = 20,
        verbose: Bool = true
    ) throws -> (report: CpuVsGpuScenarioReport, detected: NeedsGpu) {
        let rt = makeRuntime(CpuVsGpuShellState(hovered: 0, trigger: trigger), view: cpuVsGpuShellView)
        let painter = CpuPainter(threads: painterThreads())
        var target = CpuBootTarget(width: width, height: height)
        let clock = ContinuousClock()
        var now = 0.0
        var detected: NeedsGpu = expected

        for i in 0..<2 {
            now += 1.0 / 60.0
            rt.update(at: now) { s, _ in s.hovered = i % 2 }
            let scene = CpuBootScene(frame: rt.renderFrame(at: now))
            if let reason = scene.needsGpu() {
                detected = reason
            }
            let degraded = makeDegradedScene(from: scene)
            _ = try painter.paint(degraded, into: &target)
        }

        var renderRounds: [Double] = []
        var dirty: [Double] = []
        var totalTiles = 0

        for round in 0..<rounds {
            var r: [Double] = []
            for f in 0..<framesPerRound {
                now += 1.0 / 60.0
                rt.update(at: now) { s, _ in s.hovered = (round * framesPerRound + f) % 2 }
                let scene = makeDegradedScene(from: CpuBootScene(frame: rt.renderFrame(at: now)))
                let t1 = clock.now
                let p = try painter.paint(scene, into: &target)
                r.append(elapsedMs(since: t1, clock: clock))
                dirty.append(Double(p.dirtyTiles))
                totalTiles = p.tiles
            }
            renderRounds.append(stats(r).median)
        }

        let rs = stats(renderRounds)
        let dirtyMed = stats(dirty).median
        if verbose {
            print(String(
                format: "SCENARIO %@ (degraded fallback, dirty=%.0f/%d tiles): cpu_render_med=%.3f ms (min=%.3f max=%.3f)",
                label, dirtyMed, totalTiles, rs.median, rs.min, rs.max
            ))
        }
        return (
            CpuVsGpuScenarioReport(
                name: label,
                cpuRenderMedianMs: rs.median,
                gpuRenderMedianMs: 0,
                dirtyTilesMedian: dirtyMed,
                totalTiles: totalTiles,
                scrollFastHits: 0,
                scrollFrames: 0
            ),
            detected
        )
    }

    public static func runHandoverSample(kind: String, warmupFrames: Int = 10) throws -> CpuVsGpuHandoverReport {
        let trigger: CpuVsGpuHandoverTrigger = (kind == "rotate") ? .rotate : .blur
        let rt = makeRuntime(CpuVsGpuShellState(hovered: 0, trigger: .none), view: cpuVsGpuShellView)
        let painter = CpuPainter(threads: painterThreads())
        var target = CpuBootTarget(width: width, height: height)
        let clock = ContinuousClock()
        var now = 0.0

        for i in 0..<warmupFrames {
            now += 1.0 / 60.0
            rt.update(at: now) { s, _ in s.hovered = i % 16 }
            _ = try painter.paint(CpuBootScene(frame: rt.renderFrame(at: now)), into: &target)
        }
        let before = sampleMemory()

        now += 1.0 / 60.0
        rt.update(at: now) { s, _ in s.trigger = trigger }
        let triggerFrame = rt.renderFrame(at: now)
        let triggerScene = CpuBootScene(frame: triggerFrame)
        let detectedReason: NeedsGpu
        do {
            _ = try painter.paint(triggerScene, into: &target)
            detectedReason = (kind == "rotate") ? .rotatedLayer : .filteredLayer
        } catch let why as NeedsGpu {
            detectedReason = why
        }

        let t0 = clock.now
        let gpu = try? OffscreenGPURenderer()
        let t1 = clock.now
        if let gpu {
            _ = try? gpu.renderOffscreen(triggerFrame)
        }
        let t2 = clock.now
        func durationMs(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        }

        // Paint live degraded UI frame while handing over.
        let f0 = clock.now
        now += 1.0 / 60.0
        rt.update(at: now) { s, _ in s.hovered = 1 }
        let degraded = makeDegradedScene(from: CpuBootScene(frame: rt.renderFrame(at: now)))
        _ = try painter.paint(degraded, into: &target)
        let uiMaxMs = elapsedMs(since: f0, clock: clock)
        let after = sampleMemory()

        return CpuVsGpuHandoverReport(
            kind: kind,
            detectedReason: detectedReason,
            isDegradable: detectedReason.isDegradable,
            gpuInitMs: durationMs(t1 - t0),
            firstFrameMs: durationMs(t2 - t1),
            totalMs: durationMs(t2 - t0),
            uiLiveFrames: 1,
            uiMaxFrameMs: uiMaxMs,
            beforePrivateMiB: before.privateMiB,
            afterPrivateMiB: after.privateMiB
        )
    }

    public static func runMemorySample(mode: String, frames: Int = 30) throws -> CpuVsGpuMemSample {
        let rt = makeRuntime(CpuVsGpuShellState(), view: cpuVsGpuShellView)
        var now = 0.0
        if mode == "cpu" {
            let painter = CpuPainter(threads: painterThreads())
            var target = CpuBootTarget(width: width, height: height)
            for i in 0..<frames {
                now += 1.0 / 60.0
                rt.update(at: now) { s, _ in s.hovered = i % 16 }
                _ = try painter.paint(CpuBootScene(frame: rt.renderFrame(at: now)), into: &target)
            }
        } else {
            let gpu = try? OffscreenGPURenderer()
            for i in 0..<frames {
                now += 1.0 / 60.0
                rt.update(at: now) { s, _ in s.hovered = i % 16 }
                let rf = rt.renderFrame(at: now)
                if let gpu { _ = try gpu.renderOffscreen(rf) }
            }
        }
        return sampleMemory()
    }

    public static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--sample-memory" {
            let mode = args.count > 1 ? args[1] : "cpu"
            let mem = try runMemorySample(mode: mode)
            print(String(format: "MEM mode=%@|priv=%.3f|rss=%.3f|peak=%.3f", mode, mem.privateMiB, mem.rssMiB, mem.peakMiB))
            return
        }
        if args.first == "--sample-handover" {
            let kind = args.count > 1 ? args[1] : "blur"
            let rep = try runHandoverSample(kind: kind)
            print(String(
                format: "HANDOVER kind=%@|gpu_create=%.3f|first_frame=%.3f|total=%.3f|before_priv=%.3f|after_priv=%.3f|ui_frames=%d|ui_max_ms=%.3f",
                rep.kind, rep.gpuInitMs, rep.firstFrameMs, rep.totalMs,
                rep.beforePrivateMiB, rep.afterPrivateMiB, rep.uiLiveFrames, rep.uiMaxFrameMs
            ))
            return
        }
        #if DEBUG
        RuneStandardIO.error("cpu_vs_software_gpu_bench: debug build; run with -c release for real numbers\n")
        #endif

        let gpu = try? OffscreenGPURenderer()
        let adapterName: String
        #if canImport(Metal)
        adapterName = MTLCreateSystemDefaultDevice()?.name ?? "none"
        #else
        adapterName = gpu != nil ? "OffscreenGPU" : "CPU"
        #endif
        print("HEADER adapter=\(adapterName) blend=srgb size=\(width)x\(height) scale=\(scale) cpu_threads=\(painterThreads())")
        _ = try benchHover(gpu: gpu)
        _ = try benchCanvas(gpu: gpu)
        _ = try benchScroll(gpu: gpu, backdropBlur: false, label: "scroll", framesPerRound: 20)
        _ = try benchSpring(gpu: gpu)
        _ = try benchScroll(gpu: gpu, backdropBlur: true, label: "backdrop_blur", framesPerRound: 10)
        _ = try benchDegradedFallback(trigger: .blur, expected: .filteredLayer, label: "degraded_blur")
        _ = try benchDegradedFallback(trigger: .rotate, expected: .rotatedLayer, label: "degraded_rotate")
        let blurHandover = try runHandoverSample(kind: "blur")
        let rotateHandover = try runHandoverSample(kind: "rotate")
        print(String(format: "SCENARIO cold_handover_blur: total=%.2f ms ui_max=%.3f ms", blurHandover.totalMs, blurHandover.uiMaxFrameMs))
        print(String(format: "SCENARIO cold_handover_rotate: total=%.2f ms ui_max=%.3f ms", rotateHandover.totalMs, rotateHandover.uiMaxFrameMs))
    }
}
