// examples/psychoscript-panel/src/bench.rs
import Foundation
import Rune
import RunePsychoScript
#if os(Windows)
import WinSDK
#endif

public enum PanelBench {
    public enum Scale { case native, web, smoke }

    public struct Stat: Sendable {
        public let n: Int
        public let mean, p50, p99, max: Double

        init(_ samples: [Double]) {
            let sorted = samples.sorted()
            func percentile(_ q: Double) -> Double {
                sorted.isEmpty ? 0 : sorted[Int((Double(sorted.count - 1) * q).rounded())]
            }
            n = sorted.count
            mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
            p50 = percentile(0.5)
            p99 = percentile(0.99)
            max = sorted.last ?? 0
        }
        var data: ScriptData {
            ["n": .integer(Int64(n)), "mean": .number(mean), "p50": .number(p50),
             "p99": .number(p99), "max": .number(max)]
        }
    }

    public struct Report: Sendable, CustomStringConvertible {
        public let idle: (frames: Int, asked: Int, calls: UInt64)
        public let memoHit: (view: Stat, calls: UInt64)
        public let rebuild20: (wall: Stat, thread: Stat?)
        public let scroll: (script: Stat, frame: Stat, rows: UInt64)
        public let reload: (total: Stat, compile: Stat, swap: Stat, kept: Bool)
        public let checks: [PanelCheck]

        public func json() -> String {
            let fields: ScriptData = [
                "idle": ["frames": .integer(Int64(idle.frames)), "frames_asked": .integer(Int64(idle.asked)),
                         "vm_calls": .integer(Int64(idle.calls))],
                "memo_hit": ["view": memoHit.view.data, "vm_calls": .integer(Int64(memoHit.calls))],
                "rebuild20": rebuild20.wall.data,
                "rebuild20_thread_time": rebuild20.thread?.data ?? .nil,
                "scroll": ["script_per_frame": scroll.script.data, "frame": scroll.frame.data,
                           "rows_built": .integer(Int64(scroll.rows))],
                "reload": ["total": reload.total.data, "compile": reload.compile.data,
                           "swap": reload.swap.data, "state_kept": .bool(reload.kept)],
                "checks": .list(checks.map { ["name": .string($0.name), "ok": .bool($0.ok), "detail": .string($0.detail)] })
            ]
            do { return String(decoding: try fields.toJSON(), as: UTF8.self) }
            catch { return #"{"error":"Could not encode benchmark report"}"# }
        }

        public var description: String {
            func row(_ name: String, _ stat: Stat, _ gate: String) -> String {
                let data = String(format: "n=%d mean %.2f µs  p50 %.2f  p99 %.2f  max %.2f",
                                  stat.n, stat.mean, stat.p50, stat.p99, stat.max)
                return "\(name.padding(toLength: 34, withPad: " ", startingAt: 0)) \(data)   gate \(gate)"
            }
            var lines = [
                "PsychoScript (Swift)",
                "Idle \(idle.frames) frames polled, \(idle.asked) asked for a frame, \(idle.calls) VM calls (gate 0)",
                row("memo hit (Script.view)", memoHit.view, "≤ 5 µs") + "  VM calls \(memoHit.calls)",
                row("20-row panel rebuild", rebuild20.wall, "≤ 120 µs"),
            ]
            if let thread = rebuild20.thread { lines.append(row("20-row panel rebuild, thread time", thread, "≤ 120 µs")) }
            lines += [
                row("scroll frame, script time", scroll.script, "≤ 300 µs"),
                row("scroll frame, whole frame", scroll.frame, "—") + "  rows built \(scroll.rows)",
                row("hot reload, compile + swap", reload.total, "≤ 5,000 µs"),
                row("hot reload, compile", reload.compile, "—"),
                row("hot reload, swap", reload.swap, "—") + "  state kept \(reload.kept)",
            ]
            lines += checks.map { "\($0.ok ? "ok  " : "FAIL")  \($0.name)  \($0.detail)" }
            return lines.joined(separator: "\n")
        }
    }

    public static func run(scale: Scale = .native) -> Report {
        let n = switch scale { case .native: 1000; case .web: 300; case .smoke: 30 }
        let edits = switch scale { case .native: 20; case .web: 10; case .smoke: 2 }
        return Report(
            idle: idle(frames: scale == .smoke ? 30 : 1200),
            memoHit: memoHit(n),
            rebuild20: rebuild20(n),
            scroll: scroll(frames: scale == .smoke ? 24 : 360),
            reload: reload(edits),
            checks: PanelCheck.run()
        )
    }

    private static let dt = 1 / 120.0
    private static func us(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1e6 + Double(d.components.attoseconds) / 1e12
    }

    private static func runtime() -> (Runtime<PanelState>, Double) {
        let rt = Runtime(state: PanelState(script: Script("panel", PanelState.sources())),
                         viewport: Vec2(720, 640), pixelScale: 1, systemDark: true, view: PanelState.view)
        var now = 0.0
        _ = rt.frame(at: now)
        for _ in 0..<600 {
            now += dt
            let stale = rt.updateIf(at: now) { s, tx in s.script.poll(now: now, tx: &tx) }
            _ = rt.frame(at: now)
            if !rt.isAnimating && !stale { break }
        }
        return (rt, now)
    }

    private static func idle(frames: Int) -> (Int, Int, UInt64) {
        var (rt, now) = runtime()
        let before = rt.state.script.metrics.vmCalls
        var asked = 0
        for _ in 0..<frames {
            now += dt
            let stale = rt.updateIf(at: now) { s, tx in s.script.poll(now: now, tx: &tx) }
            _ = rt.frame(at: now)
            if rt.isAnimating || stale { asked += 1 }
        }
        return (frames, asked, rt.state.script.metrics.vmCalls - before)
    }

    private static func memoHit(_ n: Int) -> (Stat, UInt64) {
        var (rt, now) = runtime()
        var calls: UInt64 = 0
        var samples = [Double]()
        for _ in 0..<n {
            now += dt
            rt.update(at: now) { s, _ in s.hostTicks += 1 }
            _ = rt.frame(at: now)
            samples.append(us(rt.state.counter.time))
            calls += rt.state.counter.calls
        }
        return (Stat(samples), calls)
    }

    private static func cycles() -> UInt64? {
        #if os(Windows)
        var counter: UInt64 = 0
        if QueryThreadCycleTime(GetCurrentThread(), &counter) != 0 { return counter }
        #endif
        return nil
    }

    private static func cyclesPerMicrosecond() -> Double? {
        #if os(Windows)
        // Take the least-interrupted sample when the host is busy.
        return (0..<5).compactMap { _ -> Double? in
            guard let first = cycles() else { return nil }
            let start = ContinuousClock.now
            while start.duration(to: .now) < .milliseconds(20) {}
            guard let last = cycles() else { return nil }
            return Double(last - first) / us(start.duration(to: .now))
        }.max()
        #else
        return nil
        #endif
    }

    private static func rebuild20(_ n: Int) -> (Stat, Stat?) {
        let script = Script("panel20", PanelState.sources())
        for _ in 0..<50 {
            let _: El<PanelState> = script.renderUncached("panel20", dark: true)
        }
        let rate = cyclesPerMicrosecond()
        var wall = [Double](), thread = [Double]()
        for _ in 0..<n {
            let start = ContinuousClock.now
            let before = cycles()
            let element: El<PanelState> = script.renderUncached("panel20", dark: true)
            wall.append(us(start.duration(to: .now)))
            if let rate, rate > 0, let before, let after = cycles() {
                thread.append(Double(after - before) / rate)
            }
            withExtendedLifetime(element) {}
        }
        return (Stat(wall), thread.isEmpty ? nil : Stat(thread))
    }

    private static func scroll(frames: Int) -> (Stat, Stat, UInt64) {
        var (rt, now) = runtime()
        let before = rt.state.script.metrics.rows
        var script = [Double](), frame = [Double]()
        for _ in 0..<frames {
            now += dt
            let vm = rt.state.script.metrics.vmTime
            let start = ContinuousClock.now
            rt.wheel(WheelEvent(dy: -40), at: Vec2(360, 400), now: now)
            _ = rt.frame(at: now)
            frame.append(us(start.duration(to: .now)))
            script.append(us(rt.state.script.metrics.vmTime - vm))
        }
        return (Stat(script), Stat(frame), rt.state.script.metrics.rows - before)
    }

    private static func reload(_ n: Int) -> (Stat, Stat, Stat, Bool) {
        let base = PanelState.sources()
        let script = Script("panel", base)
        try? script.call("select", [7])
        #if !RunePsychoScriptRuntimeOnly
        let source = base.get("init.js") ?? ""
        #endif
        var total = [Double](), compile = [Double](), swap = [Double]()
        var kept = true
        for i in 0..<n {
            do {
                #if RunePsychoScriptRuntimeOnly
                let r = try script.reload(base)
                #else
                let r = try script.reload(base.with("init.js", "\(source)\n// edit \(i)\n"))
                #endif
                total.append(us(r.compile + r.swap))
                compile.append(us(r.compile))
                swap.append(us(r.swap))
                if try script.query("selected").asI64 != 7 { kept = false }
            } catch {
                kept = false
                RuneStandardIO.error("reload failed (\(error))\n")
            }
        }
        return (Stat(total), Stat(compile), Stat(swap), kept)
    }
}
