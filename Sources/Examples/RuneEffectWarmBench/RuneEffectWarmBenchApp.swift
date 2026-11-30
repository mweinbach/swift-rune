import Foundation
import Rune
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

/// Port of `crates/rune/examples/effect_warm_bench.rs`:
/// Paired, alternating off-screen benchmark measuring the cost of post-first-frame effect
/// pipeline warming (`EffectWarm` / `PrewarmEffects`) on a plain UI scene with no blur,
/// no `PlusLighter`, and no isolated layers.
public struct EffectWarmMemSample: Sendable, Equatable {
    public var privateMiB: Double
    public var rssMiB: Double
    public var peakMiB: Double

    public init(privateMiB: Double = 0, rssMiB: Double = 0, peakMiB: Double = 0) {
        self.privateMiB = privateMiB
        self.rssMiB = rssMiB
        self.peakMiB = peakMiB
    }
}

public struct EffectWarmSample: Sendable, Equatable {
    public var adapter: String
    public var workerWallMs: Double
    public var workerCpuMs: Double
    public var memory: EffectWarmMemSample
    public var dropMs: Double
    public var framesRendered: Int
    public var warmEnabled: Bool

    public init(
        adapter: String,
        workerWallMs: Double,
        workerCpuMs: Double,
        memory: EffectWarmMemSample,
        dropMs: Double,
        framesRendered: Int,
        warmEnabled: Bool
    ) {
        self.adapter = adapter
        self.workerWallMs = workerWallMs
        self.workerCpuMs = workerCpuMs
        self.memory = memory
        self.dropMs = dropMs
        self.framesRendered = framesRendered
        self.warmEnabled = warmEnabled
    }
}

public struct EffectWarmStats: Sendable, Equatable {
    public var median: Double
    public var p25: Double
    public var p75: Double
    public var min: Double
    public var max: Double
}

public struct EffectWarmPlainUI: Sendable {
    public var tick: Int = 0
    public init(tick: Int = 0) { self.tick = tick }
}

public func effectWarmPlainView(_ s: EffectWarmPlainUI, _ cx: inout Cx<EffectWarmPlainUI>) -> El<EffectWarmPlainUI> {
    let rows: [El<EffectWarmPlainUI>] = (0..<40).map { i in
        let hue = Float((i * 37 + s.tick) % 360)
        return row()
            .wFull()
            .px(16.0)
            .py(6.0)
            .gap(10.0)
            .centerY()
            .child(el().size(24.0, 24.0).rounded(6.0).bg(oklch(0.65, 0.14, hue)))
            .child(text("Plain row \(i + 1) (frame \(s.tick))").color(.white))
    }
    return col()
        .wFull()
        .hFull()
        .bg(oklch(0.16, 0.01, 260.0))
        .children(rows)
}

public func sampleProcessMemory() -> EffectWarmMemSample {
    let mib = 1024.0 * 1024.0
    #if os(macOS) && canImport(Darwin)
    var info = rusage_info_v4()
    let rc = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { raw in
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, raw)
        }
    }
    guard rc == 0 else { return EffectWarmMemSample() }
    return EffectWarmMemSample(
        privateMiB: Double(info.ri_phys_footprint) / mib,
        rssMiB: Double(info.ri_resident_size) / mib,
        peakMiB: Double(info.ri_lifetime_max_phys_footprint) / mib
    )
    #elseif os(Linux)
    guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else {
        return EffectWarmMemSample()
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
    return EffectWarmMemSample(privateMiB: rss, rssMiB: rss, peakMiB: kib("VmHWM:"))
    #else
    return EffectWarmMemSample()
    #endif
}

private func summarize(_ values: [Double]) -> EffectWarmStats {
    guard !values.isEmpty else {
        return EffectWarmStats(median: 0, p25: 0, p75: 0, min: 0, max: 0)
    }
    let sorted = values.sorted()
    let n = sorted.count
    let med = n.isMultiple(of: 2)
        ? 0.5 * (sorted[n / 2 - 1] + sorted[n / 2])
        : sorted[n / 2]
    return EffectWarmStats(
        median: med,
        p25: sorted[n / 4],
        p75: sorted[(3 * n) / 4],
        min: sorted[0],
        max: sorted[n - 1]
    )
}

private func elapsedMs(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Double {
    let dt = (clock.now - start).components
    return Double(dt.seconds) * 1e3 + Double(dt.attoseconds) * 1e-15
}

@main
public enum RuneEffectWarmBenchApp {
    public static let width: Int = 1280
    public static let height: Int = 800
    public static let scale: Float = 2.0
    public static let defaultPairs: Int = 11

    public static func runSample(warm: Bool, frames: Int, settleSleepMs: UInt64 = 50) -> EffectWarmSample {
        let clock = ContinuousClock()
        let logical = Vec2(Float(width) / scale, Float(height) / scale)
        let rt = Runtime<EffectWarmPlainUI>(
            state: EffectWarmPlainUI(tick: 0),
            viewport: logical,
            pixelScale: scale,
            systemDark: true,
            view: effectWarmPlainView
        )
        let link = EffectWarmPace.Link()
        var warmState: EffectWarmState<Int, Int> = .idle

        let adapterDesc: String
        var renderer: OffscreenGPURenderer? = try? OffscreenGPURenderer()
        #if canImport(Metal)
        if let dev = MTLCreateSystemDefaultDevice() {
            adapterDesc = "\(dev.name) (Metal)"
        } else {
            adapterDesc = "CPU fallback"
        }
        #else
        adapterDesc = renderer != nil ? "OffscreenGPU" : "CPU fallback"
        #endif

        func renderTick(_ tick: Int) {
            if tick > 0 {
                rt.update(at: Double(tick) / 60.0) { s, _ in s.tick = tick }
            }
            link.noteFrame()
            let rf = rt.renderFrame(at: Double(tick) / 60.0)
            if let r = renderer {
                _ = try? r.renderOffscreen(rf)
            } else {
                var target = CpuBootTarget(width: rf.width, height: rf.height)
                let painter = CpuPainter(threads: 2)
                _ = try? painter.paint(CpuBootScene(frame: rf), into: &target)
            }
        }

        renderTick(0)
        let wanted = EffectWarmMachine.normalizedWanted(PrewarmEffects(warm))
        let effects = EffectWarmMachine.step(state: &warmState, event: .firstFrameFinished(hasWork: !wanted.isEmpty))

        var workerWallMs: Double = 0
        var workerCpuMs: Double = 0

        if effects.contains(.spawnWorker) {
            _ = EffectWarmMachine.step(state: &warmState, event: .workerSpawned(token: 1))
            let t0 = clock.now
            let cpu0 = ProcessInfo.processInfo.systemUptime
            var compiled = 0
            for flag in [PrewarmEffects.isolation, .plusLighter, .layerBlur, .backdropBlur] where wanted.contains(flag) {
                if link.workerStart(flag) {
                    #if canImport(Metal)
                    if WarmGpuCoordinator.warmSynchronously(emitEvents: false) != nil {
                        compiled += 1
                    }
                    #else
                    compiled += 1
                    #endif
                }
            }
            workerWallMs = elapsedMs(since: t0, clock: clock)
            workerCpuMs = max(0, (ProcessInfo.processInfo.systemUptime - cpu0) * 1e3)
            _ = EffectWarmMachine.step(state: &warmState, event: .workerFinished(compiled))
        }

        let count = max(1, frames)
        if count > 1 {
            for tick in 1..<count {
                renderTick(tick)
            }
            if settleSleepMs > 0 {
                Thread.sleep(forTimeInterval: Double(settleSleepMs) / 1000.0)
            }
        }

        let mem = sampleProcessMemory()
        let dropStart = clock.now
        _ = EffectWarmMachine.step(state: &warmState, event: .shutdown)
        renderer = nil
        let dropMs = elapsedMs(since: dropStart, clock: clock)

        return EffectWarmSample(
            adapter: adapterDesc,
            workerWallMs: workerWallMs,
            workerCpuMs: workerCpuMs,
            memory: mem,
            dropMs: dropMs,
            framesRendered: count,
            warmEnabled: warm
        )
    }

    public static func formatSampleLine(_ s: EffectWarmSample) -> String {
        String(
            format: "SAMPLE adapter=%@|wall=%.4f|cpu=%.4f|priv=%.4f|rss=%.4f|peak=%.4f|drop=%.4f",
            s.adapter,
            s.workerWallMs,
            s.workerCpuMs,
            s.memory.privateMiB,
            s.memory.rssMiB,
            s.memory.peakMiB,
            s.dropMs
        )
    }

    public static func parseSampleLine(_ line: String, warm: Bool, frames: Int) -> EffectWarmSample? {
        guard line.hasPrefix("SAMPLE ") else { return nil }
        let rest = line.dropFirst("SAMPLE ".count)
        var adapter = ""
        var wall = 0.0
        var cpu = 0.0
        var priv = 0.0
        var rss = 0.0
        var peak = 0.0
        var drop = 0.0
        for part in rest.split(separator: "|") {
            if part.hasPrefix("adapter=") { adapter = String(part.dropFirst("adapter=".count)) }
            else if part.hasPrefix("wall="), let v = Double(part.dropFirst("wall=".count)) { wall = v }
            else if part.hasPrefix("cpu="), let v = Double(part.dropFirst("cpu=".count)) { cpu = v }
            else if part.hasPrefix("priv="), let v = Double(part.dropFirst("priv=".count)) { priv = v }
            else if part.hasPrefix("rss="), let v = Double(part.dropFirst("rss=".count)) { rss = v }
            else if part.hasPrefix("peak="), let v = Double(part.dropFirst("peak=".count)) { peak = v }
            else if part.hasPrefix("drop="), let v = Double(part.dropFirst("drop=".count)) { drop = v }
        }
        return EffectWarmSample(
            adapter: adapter,
            workerWallMs: wall,
            workerCpuMs: cpu,
            memory: EffectWarmMemSample(privateMiB: priv, rssMiB: rss, peakMiB: peak),
            dropMs: drop,
            framesRendered: frames,
            warmEnabled: warm
        )
    }

    private static func spawnSample(warm: Bool, frames: Int) -> EffectWarmSample {
        #if os(macOS) || os(Linux) || os(Windows)
        if let exe = CommandLine.arguments.first, FileManager.default.isExecutableFile(atPath: exe) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: exe)
            proc.arguments = ["--sample", warm ? "1" : "0", String(frames)]
            let pipe = Pipe()
            proc.standardOutput = pipe
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if proc.terminationStatus == 0,
                   let stdout = String(data: data, encoding: .utf8),
                   let line = stdout.split(separator: "\n").map(String.init).first(where: { $0.hasPrefix("SAMPLE ") }),
                   let parsed = parseSampleLine(line, warm: warm, frames: frames) {
                    return parsed
                }
            }
        }
        #endif
        return runSample(warm: warm, frames: frames)
    }

    private static func printMetric(_ name: String, unit: String, with: [Double], without: [Double]) {
        let sw = summarize(with)
        let swo = summarize(without)
        let deltas = zip(with, without).map(-)
        let sd = summarize(deltas)
        let padded = name.padding(toLength: 16, withPad: " ", startingAt: 0)
        print(String(
            format: "  %@ with=%.2f [%.2f..%.2f IQR %.2f..%.2f]  without=%.2f [%.2f..%.2f]  delta=%+.2f [%+.2f..%+.2f IQR %+.2f..%+.2f] %@",
            padded,
            sw.median, sw.min, sw.max, sw.p25, sw.p75,
            swo.median, swo.min, swo.max,
            sd.median, sd.min, sd.max, sd.p25, sd.p75,
            unit
        ))
    }

    public static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--sample" {
            let warm = args.count > 1 && args[1] == "1"
            let frames = args.count > 2 ? (Int(args[2]) ?? 60) : 60
            let sample = runSample(warm: warm, frames: frames)
            print(formatSampleLine(sample))
            return
        }

        let pairs = ProcessInfo.processInfo.environment["EFFECT_WARM_PAIRS"]
            .flatMap(Int.init)
            .flatMap { $0 >= 3 ? $0 : nil } ?? defaultPairs

        let warmup = spawnSample(warm: true, frames: 60)
        _ = spawnSample(warm: false, frames: 60)
        print("adapter: \(warmup.adapter) (pairs=\(pairs), fresh process per run, alternating order, outliers kept)")

        for frames in [1, 60] {
            var with: [EffectWarmSample] = []
            var without: [EffectWarmSample] = []
            with.reserveCapacity(pairs)
            without.reserveCapacity(pairs)
            for pair in 0..<pairs {
                if pair.isMultiple(of: 2) {
                    with.append(spawnSample(warm: true, frames: frames))
                    without.append(spawnSample(warm: false, frames: frames))
                } else {
                    without.append(spawnSample(warm: false, frames: frames))
                    with.append(spawnSample(warm: true, frames: frames))
                }
            }
            print("frames=\(frames):")
            printMetric("worker_wall", unit: "ms", with: with.map(\.workerWallMs), without: without.map(\.workerWallMs))
            printMetric("worker_cpu", unit: "ms", with: with.map(\.workerCpuMs), without: without.map(\.workerCpuMs))
            printMetric("settled_private", unit: "MiB", with: with.map(\.memory.privateMiB), without: without.map(\.memory.privateMiB))
            printMetric("settled_rss", unit: "MiB", with: with.map(\.memory.rssMiB), without: without.map(\.memory.rssMiB))
            printMetric("peak_mem", unit: "MiB", with: with.map(\.memory.peakMiB), without: without.map(\.memory.peakMiB))
            printMetric("renderer_drop", unit: "ms", with: with.map(\.dropMs), without: without.map(\.dropMs))
        }
    }
}
