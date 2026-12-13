// examples/psychoscript-panel/src/lib.rs
import Foundation
import Rune
import RunePsychoScript

public struct PanelState {
    public let script: Script
    public var hostTicks: UInt64 = 0
    public var surface = "render"
    public final class Counter {
        public var time: Duration = .zero
        public var calls: UInt64 = 0
    }
    public let counter = Counter()

    public init(script: Script) { self.script = script }

    public static func sources() -> Sources {
        bundledModules("panel")
    }

    static func initial() -> PanelState {
        let opts = ScriptOptions().onLog { level, message in
            RuneStandardIO.error("psychoscript-panel \(level.rawValue) \(message)\n")
        }
        #if !RunePsychoScriptRuntimeOnly && !os(WASI) && canImport(Dispatch)
        let args = CommandLine.arguments
        let environment = ProcessInfo.processInfo.environment
        let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CPanelScripts/scripts/panel")
        let hot = args.firstIndex(of: "--hot-script").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let path = hot ?? environment["PSYCHOSCRIPT_DIR"] ?? environment["RUNE_HOT_SCRIPT"]
        let folder = path.map { URL(fileURLWithPath: $0) } ?? bundled
        if let sources = try? Sources.fromDir(folder) {
            let script = Script("panel", sources, options: opts)
            do { try script.watch(folder) }
            catch { RuneStandardIO.error("psychoscript-panel could not watch \(folder.path) (\(error))\n") }
            return PanelState(script: script)
        }
        #endif
        return PanelState(script: Script("panel", sources(), options: opts))
    }

    public static func view(_ s: Self, _ cx: inout Cx<Self>) -> El<Self> {
        let before = s.script.metrics.vmCalls
        let start = ContinuousClock.now
        let panel = s.script.surface(cx, name: s.surface)
        s.counter.time = start.duration(to: .now)
        s.counter.calls = s.script.metrics.vmCalls - before
        return col().sizeFull().child(panel)
    }

    public static func spec() -> AppSpec<Self> {
        let state = initial()
        return AppSpec(title: "PsychoScript panel", size: Vec2(720, 640), state: state,
                       setup: state.script.setWaker,
                       poll: { s, now, tx in s.script.poll(now: now, tx: &tx) }, view: view)
            .scene("props") { _ = try? $0.script.query("setTab", ["props"]) }
            .scene("panel20") { $0.surface = "panel20" }
    }
}
