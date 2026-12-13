// crates/rune/examples/streaming_commit_bench.rs
import Foundation
import Rune
import RunePerf

/// Measures commit time with a streaming final message in a pinned virtual list.
/// Use a release build for timings. For allocation checks, build the benchmark
/// with `--sanitize address` or install an application counting allocator.
@main
enum StreamingCommitBench {
    static let rowCount = 3_000
    static let frameCount = 480

    struct State {
        let keys = (0..<rowCount).map { String(format: "message-%04d", $0) }
        let versioned: Bool
        var revision = UInt64(0)
    }

    struct Result: Sendable {
        let versioned: Bool
        let hz: Int
        let mounted: Int
        let samples: Int
        let p50: Double
        let p95: Double
        let means: [Double]
        let allocations: [ThreadTraffic]?

        var output: String {
            var traffic = "unavailable"
            var requests = "unavailable", bytes = "unavailable"
            if let allocations {
                let n = UInt64(samples)
                traffic = "[" + allocations.map { "(\($0.requests / n), \($0.bytes / n))" }
                    .joined(separator: ", ") + "]"
                let commit = allocations[FramePhase.commit.rawValue]
                requests = String(format: "%.1f", Double(commit.requests) / Double(samples))
                bytes = String(format: "%.1f", Double(commit.bytes) / Double(samples))
            }
            return "ALLOC_PHASES \(traffic)\nMETRIC versioned=\(versioned) hz=\(hz) mounted=\(mounted)"
                + String(format: " commit_us_p50=%.3f commit_us_p95=%.3f", p50, p95)
                + " allocs=\(requests) bytes=\(bytes)"
                + String(format: " view_us=%.3f layout_us=%.3f apply_us=%.3f commit_cpu_us=%.3f",
                         means[0], means[2], means[5], means[7])
        }

        func checkBudget() throws {
            guard let allocations else { throw Failure.unavailable }
            let requests = allocations[FramePhase.commit.rawValue].requests
            guard requests <= UInt64(samples) * 120 else { throw Failure.budget(requests, samples) }
            guard allocations[FramePhase.apply.rawValue] == ThreadTraffic() else { throw Failure.apply }
        }
    }

    enum Failure: Error, CustomStringConvertible {
        case commit(Int), window(Int), budget(UInt64, Int), apply, unavailable
        var description: String {
            switch self {
            case .commit(let index): "expected one streaming commit on frame \(index)"
            case .window(let mounted): "expected 20 to 30 mounted rows, observed \(mounted)"
            case .budget(let count, let samples): "streaming allocation budget exceeded with \(count) requests in \(samples) commits"
            case .apply: "steady apply must allocate nothing"
            case .unavailable: "allocation checks require a counting allocator or a build with --sanitize address"
            }
        }
    }

    private static func message(_ state: State, _ index: Int) -> El<State> {
        let revision = index == rowCount - 1 ? state.revision : 0
        return memo(state.keys[index], revision) {
            let title: El<State> = row().gap(6)
                .child(el().size(14, 14).bg(.white))
                .child(text("Message \(index)").font(TextStyle(size: 12, weight: 600)))
            return col().wFull().h(72).p(6).gap(3)
                .child(title)
                .child(text("Streaming response revision \(revision): deterministic text payload")
                    .font(TextStyle(size: 13, weight: 400)))
                .child(el().h(2).w(200 + Float(revision % 50)).bg(.white))
        }
    }

    static func view(_ state: State, _ cx: inout Cx<State>) -> El<State> {
        let sidebar: El<State> = regionWith("sidebar", inputs: true) {
            col().key("sidebar").w(220).hFull().children((0..<40).map { i -> El<State> in
                row().h(20)
                    .child(text("Conversation \(i)").font(TextStyle(size: 12, weight: 400)))
                    .child(el().size(8, 8).bg(.white))
            })
        }
        var rows: El<State> = col().key("rows").wFull().growth()
            .virtualRows(rowCount, 72, key: { $0.keys[$1] }, build: message)
            .virtualOverscan(1, 0.5)
        if state.versioned { rows = rows.virtualRowsVersion(0) }
        return row().wFull().hFull().child(sidebar)
            .child(col().key("scroll").grow().hFull().scroll(stickBottom: true).child(rows))
    }

    static func run(versioned: Bool, hz: Int, frames: Int = frameCount, warmup: Int = 60) throws -> Result {
        precondition(hz > 0 && frames > 0 && warmup >= 0)
        let runtime = Runtime(state: State(versioned: versioned), viewport: Vec2(1440, 900),
                              pixelScale: 2, systemDark: true, view: view)
        var times = [Double]()
        times.reserveCapacity(frames)
        var totals = [Double](repeating: 0, count: 12)
        var traffic = [ThreadTraffic](repeating: ThreadTraffic(), count: 6)
        let measured = ProcessCountingAllocator.shared.threadTraffic() != nil
        try FrameProfiling.withRecording {
            for i in 0..<(warmup + frames) {
                runtime.state.revision += 1
                runtime.invalidate()
                _ = takeFramePhases()
                _ = takeFrameAllocations()
                let commits = runtime.stats.commits
                runtime.frame(at: Double(i + 1) / Double(hz))
                let phases = takeFramePhases()
                let requests = takeFrameAllocations()
                guard i >= warmup else { continue }
                guard runtime.stats.commits == commits + 1 else { throw Failure.commit(i) }
                times.append(phases[FramePhase.commit.rawValue] * 1_000)
                for j in totals.indices { totals[j] += phases[j] * 1_000 }
                for j in traffic.indices {
                    traffic[j].requests += requests[j].requests
                    traffic[j].bytes += requests[j].bytes
                }
            }
        }
        let mounted = runtime.elements().count { $0.key?.hasPrefix("message-") == true }
        guard (20...30).contains(mounted) else { throw Failure.window(mounted) }
        times.sort()
        func percentile(_ fraction: Double) -> Double {
            times[Int((Double(frames - 1) * fraction).rounded())]
        }
        return Result(versioned: versioned, hz: hz, mounted: mounted, samples: frames,
                      p50: percentile(0.5), p95: percentile(0.95), means: totals.map { $0 / Double(frames) },
                      allocations: measured ? traffic : nil)
    }

    static func main() {
        ProcessCountingAllocator.installSanitizerTraffic()
        let check = CommandLine.arguments.contains("--check")
        do {
            for versioned in [false, true] {
                for hz in [60, 120] {
                    let result = try run(versioned: versioned, hz: hz)
                    print(result.output)
                    if check { try result.checkBudget() }
                }
            }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
