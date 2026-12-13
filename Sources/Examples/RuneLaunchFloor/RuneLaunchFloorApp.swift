import Foundation
import Rune

public let launchFloorTitlebarHeight: Float = 40.0

public let launchFloorChatIcon = SVGIcon(
    viewBox: 256.0,
    body: #"<path d="M216,48H40A16,16,0,0,0,24,64V224a15.84,15.84,0,0,0,9.25,14.5A16.05,16.05,0,0,0,40,240a15.89,15.89,0,0,0,10.25-3.78l.09-.07L83,208H216a16,16,0,0,0,16-16V64A16,16,0,0,0,216,48ZM216,192H80a8,8,0,0,0-5.23,1.95L40,224V64H216Z" fill="currentColor"/>"#
)

public let launchFloorPlusIcon = SVGIcon(
    viewBox: 256.0,
    body: #"<path d="M224,128a8,8,0,0,1-8,8H136v80a8,8,0,0,1-16,0V136H40a8,8,0,0,1,0-16h80V40a8,8,0,0,1,16,0v80h80A8,8,0,0,1,224,128Z" fill="currentColor"/>"#
)

public let launchFloorSendIcon = SVGIcon(
    viewBox: 256.0,
    body: #"<path d="M205.66,117.66a8,8,0,0,1-11.32,0L136,59.31V216a8,8,0,0,1-16,0V59.31L61.66,117.66a8,8,0,0,1-11.32-11.32l72-72a8,8,0,0,1,11.32,0l72,72A8,8,0,0,1,205.66,117.66Z" fill="currentColor"/>"#
)

public let launchFloorSessions: [String] = [
    "Measure the floor", "Cut the first frame's layout", "Fonts off the UI thread", "A cold start's pages",
    "Window shown with its frame", "The title bar's frame", "Shape the sidebar once", "Paint tiles in parallel",
    "The loader before main", "Keyboard layout beside the launch", "Accessibility after the frame", "Hand over to the GPU",
    "Input ready", "Content live",
]

public let launchFloorMessages: [String] = [
    "How long does the window take to come up with its first frame, counted from the moment the process starts?",
    "From the process's start: the loader maps the program and its libraries, main runs, the event loop is built, the window is made hidden, the first view is built, laid out and shaped, the frame is painted and the window shows with it.",
    "Which of those steps belong to the app, and which to the library under it?",
    "The view's build and its state are the app's. The loop, the window, text shaping, layout, the painter and the show are the library's: this window measures those alone, so an app's own cost is what it adds above them.",
]

/// State for `launch-floor` (`examples/launch-floor/src/main.rs::State`).
public struct LaunchFloorState: Sendable, Equatable {
    public var shell: Bool
    public var reads: Bool
    /// Presses of the first sidebar row, enabled with `LAUNCH_FLOOR_LIVE`.
    public var presses: UInt32?

    public init(shell: Bool = false, reads: Bool = false, presses: UInt32? = nil) {
        self.shell = shell
        self.reads = reads
        self.presses = presses
    }
}

/// What the `reads` scene's view read from layout (`examples/launch-floor/src/main.rs::Read`).
public struct LaunchFloorRead: Sendable, Equatable {
    public var wide: Bool
    public var side: Float
    public var dock: Float

    public init(wide: Bool, side: Float, dock: Float) {
        self.wide = wide
        self.side = side
        self.dock = dock
    }
}

/// Thread-safe counters for `launch-floor` boot timestamps and view invocations.
public final class LaunchFloorMetricsStore: @unchecked Sendable {
    public static let shared = LaunchFloorMetricsStore()

    private let lock = NSLock()
    private var bootRecord: (date: Date, age: TimeInterval)?
    private var viewCount: UInt32 = 0
    private var firstViewCount: UInt32 = 0

    public init() {}

    public func recordBootIfNeeded(date: Date = Date(), age: TimeInterval = PerfLaunch.processAge() ?? 0.0) {
        lock.lock()
        defer { lock.unlock() }
        if bootRecord == nil {
            bootRecord = (date, age)
        }
    }

    public func boot() -> (date: Date, age: TimeInterval)? {
        lock.lock()
        defer { lock.unlock() }
        return bootRecord
    }

    public func incrementViews() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        viewCount &+= 1
        return viewCount
    }

    public func snapshotFirstViews() {
        lock.lock()
        defer { lock.unlock() }
        firstViewCount = viewCount
    }

    public func currentViews() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        return viewCount
    }

    public func firstViews() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        return firstViewCount
    }
}

/// Parses `LAUNCH_FLOOR_MEMORY_POLICY`: `memory-usage`, `performance`, `manual:<mib>`, or
/// `manual:<min>-<max>` (MiB) (`examples/launch-floor/src/main.rs::parse_memory_policy`).
public func parseLaunchFloorMemoryPolicy(_ raw: String) -> GpuMemoryPolicy? {
    let mib: UInt64 = 1024 * 1024
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    switch trimmed {
    case "memory-usage":
        return .memoryUsage
    case "performance":
        return .performance
    default:
        guard trimmed.hasPrefix("manual:") else { return nil }
        let spec = trimmed.dropFirst("manual:".count)
        let (minVal, maxVal): (UInt64, UInt64)
        if let dash = spec.firstIndex(of: "-") {
            let a = spec[..<dash]
            let b = spec[spec.index(after: dash)...]
            guard let lo = UInt64(a), let hi = UInt64(b), lo <= hi else { return nil }
            (minVal, maxVal) = (lo, hi)
        } else {
            guard let size = UInt64(spec) else { return nil }
            (minVal, maxVal) = (size, size)
        }
        let lower = minVal.multipliedReportingOverflow(by: mib).overflow ? UInt64.max : minVal * mib
        let upper = maxVal.multipliedReportingOverflow(by: mib).overflow ? UInt64.max : maxVal * mib
        return .manual(blockSize: lower..<upper)
    }
}

/// Parses `LAUNCH_FLOOR_CPU_FIRST`: `auto`, `gpu`, `only`, or `off` (`0`) (`parse_cpu_first`).
public func parseLaunchFloorCpuFirst(_ raw: String) -> CpuFirst? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "auto": return .auto
    case "gpu", "prefer-gpu": return .gpu
    case "only": return .only
    case "off", "0": return .off
    default: return nil
    }
}

/// Whether `LAUNCH_FLOOR` selects the desktop app shell (`shell` or `reads`).
public func launchFloorIsShell(_ environment: [String: String]) -> Bool {
    guard let v = environment["LAUNCH_FLOOR"] else { return false }
    return v == "shell" || v == "reads"
}

/// Whether `LAUNCH_FLOOR` selects the layout-reads desktop shell (`reads`).
public func launchFloorIsReads(_ environment: [String: String]) -> Bool {
    environment["LAUNCH_FLOOR"] == "reads"
}

/// Bare launch-floor scene: one line of text and one rectangle (`bare`).
public func launchFloorBareView(_ t: ThemeTokens) -> El<LaunchFloorState> {
    col()
        .wFull()
        .hFull()
        .center()
        .gap(16.0)
        .bg(t.bg)
        .child(text("The floor").key("floor").font(Tok.Typography.title).color(t.text))
        .child(el().key("rect").size(120.0, 40.0).bg(Tok.accent(0, dark: true)))
}

/// Desktop-shell launch-floor scene (`shell`).
public func launchFloorShellView(
    _ t: ThemeTokens,
    read: LaunchFloorRead?,
    presses: UInt32?
) -> El<LaunchFloorState> {
    let title: String
    if let r = read, r.wide {
        title = String(format: "Launch floor, sidebar %.0f, composer at %.0f", r.side, r.dock)
    } else if let presses {
        title = "Launch floor, pressed \(presses) times"
    } else {
        title = "Launch floor"
    }

    let titlebar: El<LaunchFloorState> = row()
        .key("titlebar")
        .wFull()
        .h(launchFloorTitlebarHeight)
        .px(16.0)
        .gap(12.0)
        .centerY()
        .child(icon(launchFloorChatIcon, size: 16.0).color(t.textSecondary))
        .child(text(title).font(Tok.Typography.label).color(t.text).grow(1.0))
        .child(icon(launchFloorPlusIcon, size: 16.0).color(t.textSecondary))

    var sidebar: El<LaunchFloorState> = col()
        .key("sidebar")
        .w(280.0)
        .hFull()
        .p(8.0)
        .gap(2.0)
        .bg(t.card)

    for (i, name) in launchFloorSessions.enumerated() {
        var session: El<LaunchFloorState> = row()
            .key("session-\(i)")
            .h(32.0)
            .px(8.0)
            .gap(8.0)
            .centerY()
            .rounded(Tok.Radius.sm)
            .bg(i == 0 ? t.hover : t.card)
            .child(icon(launchFloorChatIcon, size: 14.0).color(t.textSecondary))
            .child(text(name).font(Tok.Typography.body).color(t.text).grow(1.0).truncate())
            .child(text("\(3 + i * 7)m").font(Tok.Typography.label).color(t.textSecondary))
        if i == 0 && presses != nil {
            session = session
                .hover(Tok.accent(0, dark: true))
                .onClick { s in
                    if let n = s.presses {
                        s.presses = n &+ 1
                    }
                }
        }
        sidebar = sidebar.child(session)
    }

    var timeline: El<LaunchFloorState> = col()
        .key("timeline")
        .grow(1.0)
        .gap(12.0)
        .child(text("Where a launch's time goes").key("floor").font(Tok.Typography.title).color(t.text))

    for (i, body) in launchFloorMessages.enumerated() {
        timeline = timeline.child(
            col()
                .key("message-\(i)")
                .wFull()
                .p(12.0)
                .gap(6.0)
                .rounded(Tok.Radius.sm)
                .bg(t.card)
                .border(1.0, t.cardBorder)
                .child(text(i % 2 == 0 ? "You" : "Assistant").font(Tok.Typography.label).color(t.textSecondary))
                .child(text(body).font(Tok.Typography.body).color(t.text).wrap(.wrap))
        )
    }

    let composer: El<LaunchFloorState> = row()
        .key("composer")
        .wFull()
        .h(56.0)
        .px(16.0)
        .gap(12.0)
        .centerY()
        .rounded(12.0)
        .bg(t.card)
        .border(1.0, t.cardBorder)
        .shadow(y: 4.0, blur: 16.0, color: t.shadow)
        .child(text("Ask anything").font(Tok.Typography.body).color(t.textSecondary).grow(1.0))
        .child(
            row()
                .size(32.0, 32.0)
                .center()
                .rounded(16.0)
                .bg(Tok.accent(0, dark: true))
                .child(icon(launchFloorSendIcon, size: 16.0).color(t.text))
        )

    let mainPane: El<LaunchFloorState> = col()
        .key("main")
        .grow(1.0)
        .hFull()
        .p(24.0)
        .gap(16.0)
        .child(timeline)
        .child(composer)

    return col()
        .wFull()
        .hFull()
        .bg(t.bg)
        .child(titlebar)
        .child(row().wFull().grow(1.0).child(sidebar).child(mainPane))
}

/// Top-level `launch-floor` view (`examples/launch-floor/src/main.rs::view`).
public func launchFloorView(_ s: LaunchFloorState, _ cx: inout Cx<LaunchFloorState>) -> El<LaunchFloorState> {
    _ = LaunchFloorMetricsStore.shared.incrementViews()
    let t = Tok.theme(dark: true)
    if !s.shell {
        return launchFloorBareView(t)
    }
    let read: LaunchFloorRead? = s.reads ? LaunchFloorRead(
        wide: cx.layoutWith("main") { r in r.count >= 3 && r[2] >= 600.0 } ?? false,
        side: cx.layoutSize("sidebar")?.first ?? 0.0,
        dock: cx.layout("composer").flatMap { $0.count >= 2 ? $0[1] : nil } ?? 0.0
    ) : nil
    return launchFloorShellView(t, read: read, presses: s.presses)
}

/// Encodes a `LayoutSeed` in the exact text format used by `launch-floor` (`encode`).
public func encodeLayoutSeed(_ seed: LayoutSeed) -> String {
    let vw = seed.viewport.count > 0 ? seed.viewport[0] : 0.0
    let vh = seed.viewport.count > 1 ? seed.viewport[1] : 0.0
    var out = "\(vw) \(vh) \(seed.scale) \(seed.zoom)\n"
    for key in seed.rects.keys.sorted() {
        if let rect = seed.rects[key] ?? nil, rect.count >= 4 {
            out += "\(rect[0]) \(rect[1]) \(rect[2]) \(rect[3])\t\(key)\n"
        } else {
            out += "-\t\(key)\n"
        }
    }
    return out
}

/// Decodes a `LayoutSeed` from `encodeLayoutSeed` output (`decode`).
public func decodeLayoutSeed(_ text: String) -> LayoutSeed? {
    func parseFloats(_ s: Substring) -> [Float]? {
        var result: [Float] = []
        for token in s.split(separator: " ", omittingEmptySubsequences: false) {
            guard let v = Float(token) else { return nil }
            result.append(v)
        }
        return result
    }

    let lines = text.split(whereSeparator: \.isNewline)
    guard let first = lines.first,
          let header = parseFloats(first),
          header.count == 4 else {
        return nil
    }
    var rects: [String: [Float]?] = [:]
    for line in lines.dropFirst() {
        guard let tab = line.firstIndex(of: "\t") else { return nil }
        let rectPart = line[..<tab]
        let key = String(line[line.index(after: tab)...])
        if rectPart == "-" {
            rects[key] = .some(nil)
        } else {
            guard let vals = parseFloats(rectPart), vals.count == 4 else { return nil }
            rects[key] = vals
        }
    }
    return LayoutSeed(viewport: [header[0], header[1]], scale: header[2], zoom: header[3], rects: rects)
}

/// Formats `LaunchMarks.shared` into `launch-mark` lines and one `launch-floor` JSON line (`report`).
public func formatLaunchFloorReport(
    scene: String,
    firstViews: UInt32,
    bootDate: Date,
    bootAge: TimeInterval
) -> (output: String, json: String) {
    func micros(at date: Date) -> UInt64 {
        let delta = max(0.0, date.timeIntervalSince(bootDate))
        return UInt64(((bootAge + delta) * 1_000_000.0).rounded())
    }
    func epochMs(at date: Date) -> UInt64 {
        let ms = max(0.0, date.timeIntervalSince1970 * 1000.0)
        return UInt64(ms.rounded())
    }
    func escapeJSON(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    let marks = LaunchMarks.shared.marks()
    var out = ""
    for (name, at) in marks {
        out += "launch-mark \(name) \(micros(at: at)) at=\(epochMs(at: at))\n"
    }
    let markFields = marks.map { "\"\(escapeJSON($0.name))\":\(micros(at: $0.date))" }.joined(separator: ",")
    let metricFields = LaunchMarks.shared.metrics().map { "\"\(escapeJSON($0.name))\":\($0.value)" }.joined(separator: ",")
    let noteFields = LaunchMarks.shared.notes().map { "\"\(escapeJSON($0.name))\":\"\(escapeJSON($0.value))\"" }.joined(separator: ",")
    let json = "{\"scene\":\"\(escapeJSON(scene))\",\"first_views\":\(firstViews),\"marks\":{\(markFields)},\"metrics\":{\(metricFields)},\"notes\":{\(noteFields)}}"
    out += "launch-floor \(json)\n"
    return (out, json)
}

/// Error returned when GPU cache warming is unavailable.
public struct LaunchFloorWarmError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Warms the GPU device & pipelines without opening a window (`rune::warm_gpu_cache`).
public func warmLaunchFloorGpuCache() -> Result<Int, LaunchFloorWarmError> {
    #if canImport(Metal)
    if let handle = WarmGpuCoordinator.warmSynchronously(emitEvents: false) {
        return .success(handle.librariesWarmed)
    }
    return .failure(LaunchFloorWarmError("no Metal GPU adapter available"))
    #else
    return .failure(LaunchFloorWarmError("GPU warm cache unavailable on this platform"))
    #endif
}

private func appendLine(_ line: String, toPath path: String) {
    let url = URL(fileURLWithPath: path)
    let data = Data(line.utf8)
    if FileManager.default.fileExists(atPath: path),
       let fh = try? FileHandle(forWritingTo: url) {
        defer { try? fh.close() }
        _ = try? fh.seekToEnd()
        try? fh.write(contentsOf: data)
    } else {
        try? data.write(to: url, options: .atomic)
    }
}

@main
public enum RuneLaunchFloorApp {
    public static func makeSpec(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppSpec<LaunchFloorState> {
        let state = LaunchFloorState(
            shell: launchFloorIsShell(environment),
            reads: launchFloorIsReads(environment),
            presses: environment["LAUNCH_FLOOR_LIVE"] != nil ? 0 : nil
        )
        return AppSpec<LaunchFloorState>(
            title: "Launch floor",
            size: Vec2(1280.0, 800.0),
            state: state,
            view: launchFloorView
        )
    }

    public static func runWarmMode(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let raw = environment["LAUNCH_FLOOR_MEMORY_POLICY"],
           let policy = parseLaunchFloorMemoryPolicy(raw) {
            _ = setGpuMemoryPolicy(policy)
        }
        let began = ProcessInfo.processInfo.systemUptime
        let made = warmLaunchFloorGpuCache()
        let elapsedUs = UInt64(max(0.0, (ProcessInfo.processInfo.systemUptime - began) * 1_000_000.0).rounded())
        let ok: Bool
        let why: String
        switch made {
        case .success:
            ok = true
            why = ""
        case .failure(let error):
            ok = false
            why = error.message.replacingOccurrences(of: "\"", with: "'")
        }
        let line = "{\"scene\":\"warm\",\"ok\":\(ok),\"us\":\(elapsedUs),\"why\":\"\(why)\"}\n"
        if let tracePath = environment["LAUNCH_FLOOR_TRACE"], !tracePath.isEmpty {
            appendLine(line, toPath: tracePath)
        }
        return line
    }

    public static func makeApp(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> App<LaunchFloorState> {
        let shell = launchFloorIsShell(environment)
        let reads = launchFloorIsReads(environment)
        let sceneName = reads ? "reads" : (shell ? "shell" : "bare")
        let state = LaunchFloorState(
            shell: shell,
            reads: reads,
            presses: environment["LAUNCH_FLOOR_LIVE"] != nil ? 0 : nil
        )
        var app = App<LaunchFloorState>(
            title: "Launch floor",
            size: Vec2(1280.0, 800.0),
            state: state,
            view: launchFloorView
        )

        if let rawPolicy = environment["LAUNCH_FLOOR_MEMORY_POLICY"],
           let policy = parseLaunchFloorMemoryPolicy(rawPolicy) {
            app = app.gpuMemoryPolicy(policy)
        }
        if let rawCpuFirst = environment["LAUNCH_FLOOR_CPU_FIRST"],
           let mode = parseLaunchFloorCpuFirst(rawCpuFirst) {
            app = app.cpuFirst(mode)
        }

        let handle = app.handle()
        let settleMs = environment["LAUNCH_FLOOR_SETTLE_MS"].flatMap(UInt64.init) ?? 300
        let quitMs = environment["LAUNCH_FLOOR_QUIT_MS"].flatMap(UInt64.init)
        let tracePath = environment["LAUNCH_FLOOR_TRACE"]

        app = app.onReady { _ in
            LaunchFloorMetricsStore.shared.snapshotFirstViews()
            let worker = Thread {
                Thread.sleep(forTimeInterval: Double(settleMs) / 1000.0)
                if let boot = LaunchFloorMetricsStore.shared.boot() {
                    let report = formatLaunchFloorReport(
                        scene: sceneName,
                        firstViews: LaunchFloorMetricsStore.shared.firstViews(),
                        bootDate: boot.date,
                        bootAge: boot.age
                    )
                    FileHandle.standardOutput.write(Data(report.output.utf8))
                    if let tracePath, !tracePath.isEmpty {
                        appendLine(report.json + "\n", toPath: tracePath)
                    }
                }
                if let quitMs {
                    Thread.sleep(forTimeInterval: Double(quitMs) / 1000.0)
                    handle.quit()
                }
            }
            worker.name = "launch-floor-report"
            worker.start()
        }

        if let seedPath = environment["LAUNCH_FLOOR_SEED"], !seedPath.isEmpty {
            let seed = (try? String(contentsOfFile: seedPath, encoding: .utf8)).flatMap(decodeLayoutSeed)
            app = app.layoutSeed(seed) { updated in
                try? encodeLayoutSeed(updated).write(toFile: seedPath, atomically: true, encoding: .utf8)
            }
        }

        if shell {
            app = app
                .titlebar(Titlebar(height: launchFloorTitlebarHeight))
                .chrome(Chrome(fullSizeContent: true, trafficLights: (20.0, 20.0), dragRegions: true))
        }
        return app
    }

    public static func main() throws {
        let env = ProcessInfo.processInfo.environment
        LaunchFloorMetricsStore.shared.recordBootIfNeeded()
        LaunchMarks.shared.mark("main.entered")

        if env["LAUNCH_FLOOR"] == "warm" {
            let line = runWarmMode(environment: env)
            FileHandle.standardOutput.write(Data(("launch-floor " + line).utf8))
            return
        }

        try makeApp(environment: env).run()
    }
}
