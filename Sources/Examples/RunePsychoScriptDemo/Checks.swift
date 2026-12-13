// examples/psychoscript-panel/src/checks.rs
import Foundation
import Rune
import RunePsychoScript

public struct PanelCheck: Codable, Sendable {
    public let name: String
    public let ok: Bool
    public let detail: String

    private init(_ name: String, _ ok: Bool, _ detail: String) {
        self.name = name
        self.ok = ok
        self.detail = detail
    }

    public static func run(watchdogLimit: Duration = .milliseconds(250)) -> [PanelCheck] {
        [watchdog(watchdogLimit), renderError(), requireRules(), requireCycle(), numbers(), hostSignalAndAsync()]
    }

    private static func watchdog(_ limit: Duration) -> Self {
        let src = bundledModules("spin")
        let script = Script("spin", src, options: ScriptOptions().timeLimit(limit))
        let start = ContinuousClock.now
        var kind: ErrorKind?
        do { _ = try script.query("spin") }
        catch let error as ScriptError { kind = error.kind }
        catch { return Self("watchdog", false, String(describing: error)) }
        let took = start.duration(to: .now)
        let reloaded = (try? script.reload(src)) != nil
        let after = try? script.query("ok").asI64
        let ok = kind == .timeout && took < .milliseconds(500) && reloaded && after == 1
        return Self("watchdog", ok, "stopped after \(took) (\(kind?.rawValue ?? "no error")), returned \(after ?? -1) after reload")
    }

    private static func renderError() -> Self {
        let script = Script("broken", bundledModules("broken"))
        let _: El<PanelState> = script.renderUncached("render", dark: true)
        return Self("render error", !script.log.isEmpty, String(script.log.last?.message.prefix { !$0.isNewline } ?? ""))
    }

    private static func requireRules() -> Self {
        let sources = bundledModules("req")
        let script = Script("req", sources)
        let value = (try? script.query("probe").asStr) ?? script.error?.message ?? ""
        return Self("require", value == "row+util|false", value)
    }

    private static func requireCycle() -> Self {
        let script = Script("cycle", bundledModules("cycle"))
        let message = script.error?.summary ?? ""
        return Self("require cycle", message.contains("require cycle: init.js -> a.js -> b.js -> a.js"), message)
    }

    private static func numbers() -> Self {
        struct Values: Decodable, Equatable { let small, big: Int64; let half: Double }
        let script = Script("nums", bundledModules("nums"))
        let data = (try? script.query("values")) ?? .nil
        let direct = data["small"].asI64 == 3 && data["big"].asI64 == 1 << 40 && data["half"].asF64 == 2.5
        let decoded = try? data.decode(Values.self)
        return Self("numbers", direct && decoded == Values(small: 3, big: 1 << 40, half: 2.5), "\(data)")
    }

    private static func hostSignalAndAsync() -> Self {
        let options = ScriptOptions().setup { host in
            let signal = try host.signal("changed")
            let double = try host.asyncFunction("double") { _, args, done in
                let n = args.first?.asF64 ?? 0
                spawnBlocking { done.complete(.number(n * 2)) }
            }
            host.registerModule("@app/host", host.ctx.newObjectWith([("changed", signal), ("double", double)]))
        }
        let script = Script("host", bundledModules("host"), options: options)
        script.fire("changed", ["hello"])
        try? script.call("start")
        let rt = Runtime(state: (), viewport: Vec2(10, 10), pixelScale: 1) { _, _ in el() }
        var seen = ScriptData.nil
        for i in 1...200 {
            let now = Double(i) / 120
            _ = rt.updateIf(at: now) { _, tx in script.poll(now: now, tx: &tx) }
            seen = (try? script.query("seen")) ?? .nil
            if seen["async"] != .nil { break }
            #if !os(WASI)
            Thread.sleep(forTimeInterval: 0.001)
            #endif
        }
        #if os(WASI)
        // The single-threaded web event loop cannot deliver jobs until this export returns.
        let complete = seen["async"] == .nil || seen["async"].asI64 == 42
        #else
        let complete = seen["async"].asI64 == 42
        #endif
        return Self("host signal and async", seen["signal"].asStr == "hello" && complete,
                    "\(seen) \(script.log.map(\.message))")
    }
}
