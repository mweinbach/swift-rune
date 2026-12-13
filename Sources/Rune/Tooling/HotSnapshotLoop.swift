// crates/rune/src/hot.rs
import Foundation
import RuneRef

/// The control file can be atomically replaced or written in place. Ignore
/// incomplete JSON and do not replay an unchanged tap while polling the file.
struct HotControlCursor {
    private var last: Data?
    private(set) var paused = false
    private(set) var request: Any = NSNull()

    struct Action {
        var quit = false
        var step: Double?
        var tap: String?
        var scroll: (Float, Float, Float)?

        func send<State>(to runtime: Runtime<State>) {
            let t = runtime.currentTime
            if let tap {
                if let point = runtime.find(tap) {
                    runtime.pointerMove(to: point, at: t)
                    runtime.pointerDown(at: point, at: t)
                    runtime.pointerUp(at: point, at: t)
                } else {
                    RuneStandardIO.error("rune-hot: skipping tap: expected an existing element key\n")
                }
            }
            if let (x, y, dy) = scroll {
                runtime.wheelXY(x, y, 0, dy, now: t)
            }
        }
    }

    mutating func read(_ path: String?) -> Action? {
        guard let path, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return consume(data)
    }

    mutating func consume(_ data: Data) -> Action? {
        guard let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let normalized = try? JSONSerialization.data(withJSONObject: command, options: .sortedKeys),
              last != normalized else { return nil }
        last = normalized
        func flag(_ name: String) -> Bool? {
            guard let value = command[name], HeadlessRunner.isJSONBool(value) else { return nil }
            return value as? Bool
        }
        func number(_ value: Any) -> Double? {
            guard !HeadlessRunner.isJSONBool(value), let n = value as? NSNumber,
                  n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }

        request = command["id"] ?? NSNull()
        if flag("quit") == true { return Action(quit: true) }
        var result = Action()
        if let pause = flag("pause") {
            paused = pause
            result.step = 0
        }
        if let value = command["step"], let step = number(value) {
            result.step = min(max(step, 0), 10)
        }
        if let value = command["tap"] {
            if let key = value as? String {
                result.tap = key
            } else {
                RuneStandardIO.error("rune-hot: skipping tap: expected an existing element key\n")
            }
        }
        if let value = command["scroll"] {
            let triple = (value as? [Any])?.compactMap(number).map { Float($0) }
            if let triple, triple.count == 3, (value as? [Any])?.count == 3, triple.allSatisfy(\.isFinite) {
                result.scroll = (triple[0], triple[1], triple[2])
            } else {
                RuneStandardIO.error("rune-hot: skipping scroll: expected three finite numbers [x,y,dy]\n")
            }
        }
        return result
    }
}

#if !os(WASI)
private final class PendingHotTheme: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Result<JsonTheme, HotBuildError>?

    func offer(_ result: Result<JsonTheme, HotBuildError>) { lock.withLock { pending = result } }
    func take() -> Result<JsonTheme, HotBuildError>? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }
}
#endif

extension HeadlessRunner {
    /// Reuse the prepared window and device for the entire editing session.
    /// Control requests advance the very same runtime as host wakeups and
    /// patches, so state, focus, typed handlers and scrolling survive edits.
    @inline(never)
    static func runHotSnapshots<State>(_ ctx: HeadlessRunPrepared<State>, path: String) throws -> Output {
        #if os(WASI)
        throw ToolingError.invalidArgument("--snap-on-patch requires native filesystem access")
        #else
        let args = ctx.args
        guard args.hotEnabled || HotPatchHub.shared.enabled else {
            throw ToolingError.invalidArgument("--snap-on-patch requires --hot or RUNE_HOT=1")
        }
        let rt = ctx.runtime
        if rt.hotPatchSession == nil { rt.enableHotPatches() }
        let wake = ctx.wakeSignal
        let pending = PendingHotTheme()
        let theme = try args.hotThemePath.map { path in
            try HotThemeLoader(url: URL(fileURLWithPath: path), dark: ctx.isDark) { result in
                pending.offer(result)
                wake.notify()
            }
        }
        let watcher = try args.hotPath.map { root in
            try HotFileWatcher(roots: [URL(fileURLWithPath: root)],
                               options: .init(extensions: ["swift", "dylib", "so", "dll", "wgsl", "metal", "glsl"])) { _ in
                HotPatchHub.shared.patched()
            }
        }
        watcher?.start()
        defer { watcher?.stop(); theme?.stop() }

        var cursor = HotControlCursor()
        var previous = RuneExecutionContext.hostUptime
        var time = rt.currentTime
        var first = true
        var woken = true
        var last = Output(finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 0]),
                          treeJSON: Data(), windowKeys: [ctx.windowKey])
        var generation = rt.hotGeneration
        var themeRevision = rt.currentThemeRevision

        while true {
            let now = RuneExecutionContext.hostUptime
            let elapsed = max(0, now - previous)
            previous = now
            let action = first ? nil : cursor.read(args.hotControl)
            if action?.quit == true { return last }
            ctx.drainSharedUpdates(at: time)
            let update = pending.take()
            switch update {
            case .success(let theme):
                rt.setTheme(theme, at: time)
                rt.clearHotOverlay(at: time)
            case .failure(let error): rt.setHotOverlayStatus(.failed([error]), at: time)
            case nil: break
            }
            action?.send(to: rt)
            let publish = first || action != nil || update != nil ||
                rt.hotGeneration != generation || rt.currentThemeRevision != themeRevision
            let due = rt.nextWakeDeadline(after: time).map { $0 <= time + elapsed } ?? false
            if !publish && rt.hotPatchSession?.pending != true &&
                (cursor.paused || (!woken && !rt.isAnimating && !due && !rt.hasPendingCommit)) {
                if !cursor.paused { time += elapsed }
                woken = wake.wait(timeout: 0.016)
                continue
            }
            time += action?.step ?? ((first || cursor.paused) ? 0 : elapsed)
            let capture = try ctx.captureFrame(at: time)
            if publish || rt.hotGeneration != generation {
                generation = rt.hotGeneration
                themeRevision = rt.currentThemeRevision
                let frame = try ctx.renderAndReport(capture, at: time)
                let pixelsNS = UInt64(max(0, Date().timeIntervalSince1970 * 1_000_000_000))
                var tree = rt.enrichedTreeJSON(realTime: time, applyHook: false)
                let hot: [String: Any] = [
                    "generation": generation,
                    "pid": ProcessInfo.processInfo.processIdentifier,
                    "state": "0x" + String(rt.runtimeId, radix: 16),
                    "request": cursor.request,
                    "pixels_ns": pixelsNS,
                    "scrolls": rt.hotScrolls().map { [$0.path, $0.offset] as [Any] },
                    "motion": rt.hotMotion().map { [$0.path, $0.edges, $0.velocity] as [Any] }
                ]
                tree["hot"] = hot
                applyTreeHook(&tree)
                let data = try JSONSerialization.data(withJSONObject: tree, options: [.prettyPrinted, .sortedKeys])
                last = Output(finalFrame: frame, treeJSON: data, windowKeys: [ctx.windowKey])
                switch HotSnapshotIO.publishSnapshot(pngPath: path, frame: frame, treeJSON: data) {
                case .success:
                    let payload = try JSONSerialization.data(withJSONObject: tree["hot"] ?? NSNull(),
                                                             options: [.fragmentsAllowed, .sortedKeys])
                    RuneStandardIO.output("rune-hot-pixels " + String(decoding: payload, as: UTF8.self) + "\n")
                case .failure(let error): RuneStandardIO.error("rune-hot: could not publish \(path): \(error)\n")
                }
                first = false
            }
            woken = wake.wait(timeout: 0.016)
        }
        #endif
    }
}
