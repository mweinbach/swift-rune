import Foundation

// MARK: - Static Tooling Flag Metadata (`tooling/flags.rs`, commit 9bf90e3cc)

/// How a Rune CLI flag in `ToolingFlagSpec` accepts a value (`rune::tooling::FlagValue`).
public enum ToolingFlagValue: Sendable, Equatable, Hashable {
    /// Boolean switch; takes no following argument.
    case none
    /// Requires a following argument (for example `"WxH"` or `"OUT.png"`).
    case required(String)
    /// Takes an optional following argument (for example `"NAME"` or `"CORNER"`).
    case optional(String)
}

public typealias FlagValue = ToolingFlagValue

/// Metadata describing one command-line flag recognised by Rune's tooling parser (`rune::tooling::FlagSpec`).
public struct ToolingFlagSpec: Sendable, Equatable, Hashable {
    /// Long flag name including its leading `"--"` (for example `"--snap"`).
    public var name: String
    /// Optional short alias including its leading `"-"` (for example `"-h"`).
    public var short: String?
    /// Whether the flag takes no value, a required value, or an optional value, with its placeholder.
    public var value: ToolingFlagValue
    /// Short one-line description suitable for CLI help output.
    public var description: String
    /// Feature required for this flag (`"hot"` for live-editing flags, `nil` for standard tooling flags).
    public var feature: String?
    /// Whether the flag may be passed more than once (for example `--crop`).
    public var repeatable: Bool
    /// Whether the upstream CLI marks this flag's syntax as experimental.
    public var experimental: Bool

    public init(
        name: String,
        short: String? = nil,
        value: ToolingFlagValue,
        description: String,
        feature: String? = nil,
        repeatable: Bool = false,
        experimental: Bool = false
    ) {
        self.name = name
        self.short = short
        self.value = value
        self.description = description
        self.feature = feature
        self.repeatable = repeatable
        self.experimental = experimental
    }
}

public typealias FlagSpec = ToolingFlagSpec

/// Whether this build reads Rune's developer flags from the process command line (`dev_tooling_enabled`).
public func toolingDevEnabled() -> Bool {
    #if os(WASI) && !RUNE_TOOLING
    return false
    #else
    return true
    #endif
}

/// Swift apps keep their existing native command-line behavior in release
/// builds. Embedders may compile Rune with -DRUNE_NO_PROCESS_TOOLING to leave
/// the process arguments intact while continuing to use explicit App.args.
public func processToolingEnabled() -> Bool {
    #if RUNE_NO_PROCESS_TOOLING
    return false
    #else
    return toolingDevEnabled()
    #endif
}

#if os(WASI) && !RUNE_TOOLING
private let ALL_TOOLING_FLAGS: [ToolingFlagSpec] = []
#else
private let ALL_TOOLING_FLAGS: [ToolingFlagSpec] = [
    ToolingFlagSpec(name: "--hot", value: .optional("PATH"), description: "enable live hot reload for designs, views, and assets", feature: "hot"),
    ToolingFlagSpec(name: "--snap-on-patch", value: .required("OUT.png"), description: "keep a renderer alive and publish a snapshot after every patch", feature: "hot"),
    ToolingFlagSpec(name: "--hot-control", value: .required("FILE.json"), description: "watch a JSON control file for live edits with --snap-on-patch", feature: "hot"),
    ToolingFlagSpec(name: "--snap", value: .required("OUT.png"), description: "render offscreen (no window) to a PNG at --at seconds"),
    ToolingFlagSpec(name: "--plan", value: .required("FILE.json|-"), description: "capture a JSON plan of playground PNGs in a single run"),
    ToolingFlagSpec(name: "--scene", value: .required("NAME"), description: "start from a named scene (--list-scenes)"),
    ToolingFlagSpec(name: "--stage-only", value: .none, description: "crop a playground clip to the stage", experimental: true),
    ToolingFlagSpec(name: "--seekable", value: .none, description: "encode every H.264 or VP9 frame as a keyframe", experimental: true),
    ToolingFlagSpec(name: "--video-fps", value: .required("N"), description: "encoded frame rate (default --fps)", experimental: true),
    ToolingFlagSpec(name: "--until-idle", value: .required("SECS"), description: "stop after continuous idle with no remaining events or scheduled wakes", experimental: true),
    ToolingFlagSpec(name: "--max-duration", value: .required("SECS"), description: "cap total virtual capture time", experimental: true),
    ToolingFlagSpec(name: "--clip-out", value: .required("PATH.json"), description: "write machine-readable clip metadata", experimental: true),
    ToolingFlagSpec(name: "--json", value: .none, description: "list scenes as JSON", experimental: true),
    ToolingFlagSpec(name: "--list-stories", value: .optional("PATH.json"), description: "list playground stories and variants as JSON", experimental: true),
    ToolingFlagSpec(name: "--inspect-socket", value: .required("PATH"), description: "listen for live inspection over a local JSON-RPC socket or stdin, with --realtime for headless windows", experimental: true),
    ToolingFlagSpec(name: "--inspect-background", value: .none, description: "keep inspector-driven windows in the background", experimental: true),
    ToolingFlagSpec(name: "--list-scenes", value: .none, description: "print the app's scene names and exit"),
    ToolingFlagSpec(name: "--playground", value: .optional("NAME"), description: "open App.playground at launch, optionally at a named story"),
    ToolingFlagSpec(name: "--variant", value: .required("N|NAME"), description: "open --playground's story on a variant (1 is the first)"),
    ToolingFlagSpec(name: "--whole-window", value: .none, description: "include playground chrome in the capture"),
    ToolingFlagSpec(name: "--settle", value: .none, description: "settle layout callbacks and App.settleReady before each captured frame or tree"),
    ToolingFlagSpec(name: "--at", value: .required("SECONDS"), description: "virtual capture time in seconds or mark:NAME[+-S]"),
    ToolingFlagSpec(name: "--size", value: .required("WxH"), description: "viewport size in points"),
    ToolingFlagSpec(name: "--stage", value: .required("WxH"), description: "set the playground stage dimensions in points"),
    ToolingFlagSpec(name: "--scale", value: .required("N"), description: "device scale factor (default 2)"),
    ToolingFlagSpec(name: "--theme", value: .required("dark|light"), description: "system appearance"),
    ToolingFlagSpec(name: "--prefer", value: .required("LIST"), description: "override reduce-motion, reduce-transparency or increase-contrast"),
    ToolingFlagSpec(name: "--text-scale", value: .required("N"), description: "set the preferred text size multiplier from 0.25 through 5"),
    ToolingFlagSpec(name: "--scroll-bars", value: .required("MODE"), description: "scroll bar mode: when-scrolling, always, or automatic"),
    ToolingFlagSpec(name: "--font-smoothing", value: .required("MODE"), description: "font smoothing mode: on, off, windfoil, windfoil-chromium, windfoil-rgb, slug, hinted-gpu, hinted, direct-write, or clear-type"),
    ToolingFlagSpec(name: "--script", value: .required("FILE.json"), description: "replay timestamped input events headlessly from a JSON script; {\"window\":\"KEY\"} switches the active script window (or targets one event)"),
    ToolingFlagSpec(name: "--frames", value: .required("N"), description: "number of frames to capture or trace"),
    ToolingFlagSpec(name: "--start", value: .required("SECONDS"), description: "start time for frame dumps in seconds or mark:NAME[+-S]"),
    ToolingFlagSpec(name: "--fps", value: .required("N"), description: "frame rate for dumped frames and video (default 60)"),
    ToolingFlagSpec(name: "--shutter", value: .required("N[:ANGLE]"), description: "render N samples per frame and average in linear light (default angle 180)"),
    ToolingFlagSpec(name: "--out", value: .required("DIR"), description: "directory for dumped PNG frames"),
    ToolingFlagSpec(name: "--video", value: .required("OUT.mp4"), description: "stream frames into ffmpeg (.mp4, .mov, .webm)"),
    ToolingFlagSpec(name: "--codec", value: .required("CODEC"), description: "select h264 or hevc for --video (Main 10 for high-depth HEVC)"),
    ToolingFlagSpec(name: "--prores", value: .required("PROFILE"), description: "select 4444, 4444xq or 422hq for .mov output"),
    ToolingFlagSpec(name: "--crf", value: .required("N"), description: "set the video quality factor (0–51 H.264/HEVC, 0–63 VP9)"),
    ToolingFlagSpec(name: "--bitrate", value: .required("RATE"), description: "set the video bitrate, for example 20M or 8000k"),
    ToolingFlagSpec(name: "--duration", value: .required("SECONDS|auto"), description: "recording length in seconds, or auto (to end mark or 1 s after last event)"),
    ToolingFlagSpec(name: "--keys", value: .optional("CORNER"), description: "draw keycaps for script keys over frames (default bottom-left)"),
    ToolingFlagSpec(name: "--keys-theme", value: .required("auto|light|dark"), description: "keycap overlay colour theme (default auto)"),
    ToolingFlagSpec(name: "--pointer", value: .none, description: "draw a ripple where the script presses"),
    ToolingFlagSpec(name: "--desktop", value: .required("BACKDROP.png"), description: "composite every visible window over a backdrop image"),
    ToolingFlagSpec(name: "--strip", value: .required("OUT.png"), description: "tile dumped frames into one contact-sheet PNG"),
    ToolingFlagSpec(name: "--crop", value: .required("x,y,w,h|KEY"), description: "crop captures to a key/path or stack x,y,w,h regions in --strip (repeatable)", repeatable: true),
    ToolingFlagSpec(name: "--every", value: .required("K"), description: "sample every K-th frame for --out and --strip (default 1)"),
    ToolingFlagSpec(name: "--cols", value: .required("N"), description: "columns per row in --strip (default 10)"),
    ToolingFlagSpec(name: "--tree", value: .required("OUT.json"), description: "write the element tree with animated values as JSON"),
    ToolingFlagSpec(name: "--tree-at", value: .required("T1,T2,..."), description: "also write the element tree at each comma-separated time to <tree>.<i>.json"),
    ToolingFlagSpec(name: "--html", value: .required("OUT.html"), description: "export the scene as static HTML and CSS"),
    ToolingFlagSpec(name: "--html-widths", value: .required("W,..."), description: "comma-separated viewport widths in points for --html @media rules"),
    ToolingFlagSpec(name: "--html-template", value: .required("FILE"), description: "HTML template filled at <!-- rune:css --> and <!-- rune:body -->"),
    ToolingFlagSpec(name: "--trace", value: .required("OUT.jsonl"), description: "write per-frame rects and opacity in motion-lint JSONL"),
    ToolingFlagSpec(name: "--trace-all", value: .none, description: "include unkeyed elements by path in --trace"),
    ToolingFlagSpec(name: "--native", value: .none, description: "trace native window submissions instead of a virtual headless clock"),
    ToolingFlagSpec(name: "--realtime", value: .none, description: "pace headless frames to the wall clock, print marks, and run onReady"),
    ToolingFlagSpec(name: "--window-script", value: .required("FILE.json"), description: "replay a JSON input script on the wall clock in a real window"),
    ToolingFlagSpec(name: "--first-pixels", value: .none, description: "report when the first GPU-complete offscreen pixels are readable"),
    ToolingFlagSpec(name: "--window", value: .required("KEY"), description: "select a window key for headless tools (runWindows, App.window, openWindow) or --window-script"),
    ToolingFlagSpec(name: "--list-windows", value: .none, description: "list window keys using a deterministic virtual display"),
    ToolingFlagSpec(name: "--chrome", value: .none, description: "draw macOS traffic-light positions and report overlapping elements"),
    ToolingFlagSpec(name: "--cpu-boot", value: .required("DIR"), description: "also paint the --snap frame on the CPU into DIR"),
    ToolingFlagSpec(name: "--cpu-boot-threads", value: .required("N"), description: "worker thread count for --cpu-boot (default 6)"),
    ToolingFlagSpec(name: "--subpixel-layout", value: .required("LAYOUT"), description: "subpixel layout override: auto, none, rgb, bgr, vrgb, vbgr, pentile, qd-oled, s-stripe, s-stripe-grb, large-blue, woled-rwbg, woled-rgwb, or custom"),
    ToolingFlagSpec(name: "--display-panel", value: .required("PANEL"), description: "display panel override: auto, lcd, oled, qd-oled, woled, woled-rgwb, pentile-oled, s-stripe-oled, or rgb-stripe-oled"),
    ToolingFlagSpec(name: "--lcd-filter", value: .required("FILTER"), description: "LCD subpixel defringing filter: box3, fir5, or light5"),
    ToolingFlagSpec(name: "--oled-subpixel", value: .optional("on|off"), description: "enable or disable geometry-aware subpixel rendering on OLED panels (default off; bare flag enables)"),
    ToolingFlagSpec(name: "--hot-theme", value: .required("FILE.json"), description: "watch and live-reload a JSON theme / Kit token file", feature: "hot"),
    ToolingFlagSpec(name: "--hot-knobs", value: .required("FILE.json"), description: "watch and persist RuneKnobs JSON state on disk", feature: "hot"),
    ToolingFlagSpec(name: "--hot-shaders", value: .required("DIR"), description: "watch and live-recompile .metal/.glsl/.wgsl shader overrides", feature: "hot"),
    ToolingFlagSpec(name: "--hot-script", value: .required("FILE.json"), description: "watch and auto-replay a JSON input script on reload", feature: "hot"),
    ToolingFlagSpec(name: "--hot-snapshot-out", value: .required("OUT.png"), description: "atomically publish PNG + tree JSON via HotSnapshotIO on reload", feature: "hot"),
    ToolingFlagSpec(name: "--hot-diff", value: .required("BASELINE.png|golden"), description: "enable live visual diffing against a baseline PNG or golden on reload", feature: "hot"),
    ToolingFlagSpec(name: "--dark", value: .none, description: "override the system appearance with dark mode"),
    ToolingFlagSpec(name: "--light", value: .none, description: "override the system appearance with light mode"),
    ToolingFlagSpec(name: "--reduced-motion", value: .none, description: "request reduced motion"),
    ToolingFlagSpec(name: "--time-scale", value: .required("N"), description: "scale virtual time relative to frame timestamps"),
    ToolingFlagSpec(name: "--cpu", value: .none, description: "use the CPU reference renderer"),
    ToolingFlagSpec(name: "--force-cpu", value: .none, description: "use the CPU reference renderer"),
    ToolingFlagSpec(name: "--gpu", value: .none, description: "require a GPU renderer"),
    ToolingFlagSpec(name: "--help", short: "-h", value: .none, description: "print Rune tooling flag usage and exit"),
]
#endif

/// Returns static metadata for all tooling CLI flags when `devTooling` is true, or `[]` when false.
public func toolingFlagsFor(devTooling: Bool) -> [ToolingFlagSpec] {
    devTooling ? ALL_TOOLING_FLAGS : []
}

/// Static metadata for every command-line flag Rune's tooling parser accepts in this build (`rune::tooling::flags`).
public func toolingFlags() -> [ToolingFlagSpec] {
    toolingFlagsFor(devTooling: toolingDevEnabled())
}

extension ToolingArgs {
    private static let flagIndex: [String: ToolingFlagSpec] = {
        var result = [String: ToolingFlagSpec]()
        for spec in ALL_TOOLING_FLAGS {
            result[spec.name] = spec
            if let short = spec.short { result[short] = spec }
        }
        return result
    }()

    static func flag(named name: String) -> ToolingFlagSpec? { flagIndex[name] }

    /// Help and forwarding metadata use the same value hints and experimental
    /// status. Include the existing Swift live editing flags in their own group.
    public static func helpText() -> String {
        var regular = "usage: <app> [window]\n"
        var editing = ""
        var experimental = ""
        func append(_ flag: ToolingFlagSpec, to buffer: inout String) {
            buffer.append("  ")
            let start = buffer.utf8.count
            buffer.append(flag.name)
            if let alias = flag.short {
                buffer.append(", ")
                buffer.append(alias)
            }
            switch flag.value {
            case .none: break
            case .required(let value):
                buffer.append(" ")
                buffer.append(value)
            case .optional(let value):
                buffer.append(" [")
                buffer.append(value)
                buffer.append("]")
            }
            let width = buffer.utf8.count - start
            buffer.append(contentsOf: repeatElement(Character(" "), count: max(1, 22 - width)))
            buffer.append(flag.description)
            buffer.append("\n")
        }
        for flag in flags() {
            if flag.experimental { append(flag, to: &experimental) }
            else if flag.feature == "hot" { append(flag, to: &editing) }
            else { append(flag, to: &regular) }
        }
        if !editing.isEmpty { regular += "\nLive editing\n" + editing }
        if !experimental.isEmpty { regular += "\nExperimental flags (subject to change):\n" + experimental }
        return regular + "\n  Other arguments are passed to the app through extraArgs.\n"
    }
}

// MARK: - Relaunch Drops (`tooling/args.rs::RELAUNCH_DROPS`, `without_relaunch_drops`)

/// Flags an app started again never carries over (`rune::tooling::RELAUNCH_DROPS`).
public let RELAUNCH_DROPS: [String] = ["--window-script", "--inspect-socket"]

/// Returns `args` without each `RELAUNCH_DROPS` flag and its value (`--flag VALUE` or `--flag=VALUE`).
public func withoutRelaunchDrops(_ args: [String]) -> [String] {
    strippingRelaunchFlags(args) { $0 }
}

/// Retain arbitrary OS strings byte-for-byte, including an invalid filename
/// that follows a dropped flag. A bare -- does not end Rune's option parser.
func strippingRelaunchFlags<Element>(_ args: [Element], string: (Element) -> String?) -> [Element] {
    var out: [Element] = []
    out.reserveCapacity(args.count)
    var skipValue = false
    for arg in args {
        if skipValue { skipValue = false; continue }
        if let value = string(arg) {
            if RELAUNCH_DROPS.contains(value) { skipValue = true; continue }
            if value == "--inspect-background" || RELAUNCH_DROPS.contains(where: { value.hasPrefix($0 + "=") }) {
                continue
            }
        }
        out.append(arg)
    }
    return out
}

// MARK: - `--tree-at`, `--font-smoothing`, & `setTreeHook` (`tooling.rs`, `tooling/args.rs`)

/// One scheduled `--tree-at` virtual time (`tooling/args.rs::TreeTime`).
public enum TreeTime: Sendable, Equatable {
    case seconds(Double)
    case mark(String)
}

/// Parses `--tree-at T1,T2,...` into non-negative seconds or `mark:NAME[+-S]` entries (`parse_tree_at`).
public func parseTreeAt(_ raw: String) throws -> [TreeTime] {
    var out: [TreeTime] = []
    for piece in raw.split(separator: ",", omittingEmptySubsequences: false) {
        let part = piece.trimmingCharacters(in: .whitespaces)
        if part.isEmpty {
            throw ToolingError.invalidArgument("--tree-at needs comma-separated times or mark:NAME[+-S]: \(raw)")
        }
        if part.hasPrefix("mark:") {
            let expr = String(part.dropFirst("mark:".count))
            if expr.isEmpty {
                throw ToolingError.invalidArgument("--tree-at mark needs a name: \(raw)")
            }
            out.append(.mark(expr))
        } else {
            guard let t = Double(part), t.isFinite, t >= 0.0 else {
                throw ToolingError.invalidArgument("--tree-at times must be non-negative seconds or mark:NAME[+-S]: \(raw)")
            }
            out.append(.seconds(t))
        }
    }
    return out
}

/// Output path for `--tree-at` entry `index`: `<stem>.<index>.json` when `base` ends with `.json`
/// and has a non-empty stem before `.json`, otherwise `<base>.<index>.json` (`tooling.rs::tree_at_path`).
public func treeAtPath(_ base: String, index: Int) -> String {
    if base.hasSuffix(".json") {
        let lastSlash = base.lastIndex(of: "/")
        let fileName = lastSlash.map { base[base.index(after: $0)...] } ?? base[...]
        if fileName.count > 5 {
            return String(base.dropLast(5)) + ".\(index).json"
        }
    }
    return "\(base).\(index).json"
}

/// Parses `--font-smoothing MODE` (`args.rs::parse_font_smoothing`).
public func parseFontSmoothing(_ raw: String) throws -> FontSmoothing {
    switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
    case "on": return .on
    case "off": return .off
    case "windfoil": return .windfoil
    case "windfoil-chromium", "windfoilchromium": return .windfoilChromium
    case "windfoil-rgb", "windfoilrgb": return .windfoilRgb
    case "slug": return .slug
    case "hinted-gpu", "hintedgpu": return .hintedGpu
    case "hinted": return .hinted
    case "direct-write", "directwrite": return .directWrite
    case "clear-type", "cleartype": return .clearType
    default:
        throw ToolingError.invalidArgument(
            "--font-smoothing is on, off, windfoil, windfoil-chromium, windfoil-rgb, slug, hinted-gpu, hinted, direct-write or clear-type: \(raw)"
        )
    }
}

/// Parses `--subpixel-layout LAYOUT`.
public func parseSubpixelLayout(_ raw: String) throws -> SubpixelLayoutPreference {
    guard let layout = SubpixelLayoutPreference.parse(raw) else {
        throw ToolingError.invalidArgument(
            "--subpixel-layout is auto, none, rgb, bgr, vrgb, vbgr, pentile, qd-oled, s-stripe, s-stripe-grb, large-blue, woled-rwbg, woled-rgwb or custom: \(raw)"
        )
    }
    return layout
}

/// Parses `--display-panel PANEL`.
public func parseDisplayPanel(_ raw: String) throws -> DisplayPanelPreference {
    guard let panel = DisplayPanelPreference.parse(raw) else {
        throw ToolingError.invalidArgument(
            "--display-panel is auto, lcd, oled, qd-oled, woled, woled-rgwb, pentile-oled, s-stripe-oled or rgb-stripe-oled: \(raw)"
        )
    }
    return panel
}

/// Parses `--lcd-filter FILTER`.
public func parseLcdFilter(_ raw: String) throws -> LcdFilterMode {
    guard let filter = LcdFilterMode.parse(raw) else {
        throw ToolingError.invalidArgument(
            "--lcd-filter is box3, fir5 or light5: \(raw)"
        )
    }
    return filter
}

/// Parses `--oled-subpixel [on|off]` boolean token (`on`/`true`/`1`/`yes` vs `off`/`false`/`0`/`no`).
public func parseOledSubpixel(_ raw: String) throws -> Bool {
    guard let enabled = TextDisplayPolicy.parseBoolEnv(raw) else {
        throw ToolingError.invalidArgument(
            "--oled-subpixel is on or off: \(raw)"
        )
    }
    return enabled
}

/// Global thread-safe hook storage for `setTreeHook(_:)` (`tooling.rs::set_tree_hook`, commit cf71d9f5a).
public typealias ToolingTreeHookClosure = @Sendable (inout [String: Any]) -> Void

private enum ToolingTreeHookStore {
    static let lock = NSLock()
    nonisolated(unsafe) static var hook: ToolingTreeHookClosure? = nil
}

/// Registers a hook that runs on every `--tree`, `--tree-at`, and `--desktop --tree` JSON output
/// right before it is written, replacing the previous hook (or clearing it when `nil`).
/// Returns the previous hook if any.
@discardableResult
public func setTreeHook(_ hook: ToolingTreeHookClosure?) -> ToolingTreeHookClosure? {
    ToolingTreeHookStore.lock.lock()
    let prev = ToolingTreeHookStore.hook
    ToolingTreeHookStore.hook = hook
    ToolingTreeHookStore.lock.unlock()
    return prev
}

/// Clears the global tree JSON hook (`tooling::clear_tree_hook`).
public func clearTreeHook() {
    _ = setTreeHook(nil)
}

internal enum ToolingTreeHookTaskLocal {
    @TaskLocal static var scoped: (@Sendable (inout [String: Any]) -> Void)?
}

/// Runs `operation` with a task-local tree hook override that takes precedence over the global
/// hook without affecting concurrent tests or tasks.
internal func withScopedTreeHook<R>(
    _ hook: @escaping @Sendable (inout [String: Any]) -> Void,
    operation: () throws -> R
) rethrows -> R {
    try ToolingTreeHookTaskLocal.$scoped.withValue(hook, operation: operation)
}

/// Applies the registered tree JSON hook (task-local override if set, else global hook) to `tree`.
public func applyTreeHook(_ tree: inout [String: Any]) {
    if let scoped = ToolingTreeHookTaskLocal.scoped {
        scoped(&tree)
        return
    }
    ToolingTreeHookStore.lock.lock()
    let current = ToolingTreeHookStore.hook
    ToolingTreeHookStore.lock.unlock()
    current?(&tree)
}

// MARK: - Chrome RTL & Borderless Traffic Light Extension (`tooling.rs`, commits 74a463edb, 0ce78b57c)

public extension Chrome {
    /// Where macOS draws the three traffic-light buttons `[x, y, w, h]` inside a window `width`
    /// points wide; under `rtl == true` mirrors them to the right edge with Close outermost.
    /// Returns `nil` for borderless windows or standard titlebar windows without traffic lights.
    func trafficLightRectsIn(width: Float, rtl: Bool) -> [[Float]]? {
        if borderless || (!fullSizeContent && trafficLights == nil) {
            return nil
        }
        let (x, y) = trafficLights ?? (7.0, 6.0)
        return (0..<3).map { i in
            let at = x + Float(i) * Self.trafficPitch
            let left = rtl ? (width - at - Self.trafficLightSize) : at
            return [left, y, Self.trafficLightSize, Self.trafficLightSize]
        }
    }

    /// Resolves effective headless macOS chrome for the current frame given base `chrome`,
    /// optional `titlebar`, `borderless`, and dynamic `TitlebarSet` overrides (`Cx.setTitlebar` / `Cx.titlebarHeight`).
    internal static func resolvedHeadless(
        base: Chrome,
        titlebar: Titlebar?,
        borderless: Bool,
        override: TitlebarSet = TitlebarSet()
    ) -> Chrome {
        if borderless || base.borderless {
            return Chrome(fullSizeContent: false, trafficLights: nil, dragRegions: base.dragRegions, borderless: true)
        }
        guard let tb = titlebar.map({ override.over($0) }) else {
            return base
        }
        guard tb.hasControls else {
            return Chrome(fullSizeContent: false, trafficLights: nil, dragRegions: true)
        }
        return tb.macChrome(base)
    }
}

// MARK: - Bounded In-Flight GPU Submission Pacing (`tooling/record.rs`, commit 41ea4b6cd)

/// Bounds headless GPU submissions in flight so uncaptured frames do not starve driver allocators.
public struct InFlightSubmissions<T> {
    public static var defaultDepth: Int { 3 }

    private var pending: [T] = []
    public let depth: Int

    public init(depth: Int = 3) {
        self.depth = max(1, depth)
        self.pending.reserveCapacity(self.depth)
    }

    public var count: Int { pending.count }
    public var items: [T] { pending }

    public mutating func push(_ submission: T) {
        pending.append(submission)
    }

    /// Retires oldest submissions through `wait` until fewer than `depth` remain in flight.
    public mutating func paceWith(_ wait: (T) -> Void) {
        while pending.count >= depth {
            wait(pending.removeFirst())
        }
    }

    /// Drops tracked submissions after a full device drain.
    public mutating func clear() {
        pending.removeAll(keepingCapacity: true)
    }
}

// MARK: - Headless Wake Condvar (`tooling/headless.rs::HeadlessWake`, commit 533aa9a23)

/// Thread-safe condition signal allowing headless `--realtime`, `--settle`, and `wait_s` waits
/// to wake immediately when a background thread invokes `Waker`.
public final class HeadlessWakeSignal: @unchecked Sendable {
    #if !os(WASI)
    private let cond = NSCondition()
    #endif
    private var notified = false

    public init() {}

    public func notify() {
        #if !os(WASI)
        cond.lock()
        notified = true
        cond.signal()
        cond.unlock()
        #else
        notified = true
        #endif
    }

    /// Waits up to `timeout` seconds for a wake notification, returning `true` if woken
    /// (including if already notified) and `false` on timeout or zero wait with no pending wake.
    @discardableResult
    public func wait(timeout seconds: Double) -> Bool {
        #if !os(WASI)
        cond.lock()
        defer { cond.unlock() }
        if notified {
            notified = false
            return true
        }
        guard seconds > 0.0, seconds.isFinite else {
            return false
        }
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !notified {
            if !cond.wait(until: deadline) {
                break
            }
        }
        let wasNotified = notified
        notified = false
        return wasNotified
        #else
        if notified {
            notified = false
            return true
        }
        return false
        #endif
    }
}

// MARK: - Window Script Clock Scheduler (`window/host/window_script.rs`, commit 8705dbea5)

/// Schedules `--window-script` events on a monotonic `UInt64` nanosecond clock using overflow-safe
/// arithmetic so unreachable event times (such as `1e25` s) end the replay cleanly instead of trapping.
public struct WindowScriptScheduler: Sendable {
    public static let noFrameTimeoutNs: UInt64 = 10_000_000_000

    public let createdNs: UInt64
    public private(set) var startNs: UInt64?
    public private(set) var events: [ScriptStep]
    public private(set) var nextIndex: Int = 0
    public private(set) var stopped: Bool = false
    public private(set) var doneReported: Bool = false

    public init(events: [ScriptStep], createdNs: UInt64) {
        self.events = events
        self.createdNs = createdNs
    }

    public mutating func start(at nowNs: UInt64) {
        guard startNs == nil else { return }
        startNs = nowNs
    }

    public mutating func stop() {
        stopped = true
    }

    /// Next deadline in nanoseconds, or `nil` if stopped, finished, or the next event's time
    /// cannot be represented on the monotonic clock.
    public func nextAtNs() -> UInt64? {
        guard !stopped else { return nil }
        guard startNs != nil else {
            let (deadline, overflow) = createdNs.addingReportingOverflow(Self.noFrameTimeoutNs)
            return overflow ? nil : deadline
        }
        guard nextIndex < events.count else { return nil }
        return eventAtNs(events[nextIndex])
    }

    /// Keep the scheduled arrival even when several events land in one slow frame.
    func eventAtNs(_ event: ScriptStep) -> UInt64? {
        guard let start = startNs else { return nil }
        let t = event.t
        let clamped = t.isFinite ? max(0.0, t) : Double.nan
        guard let bounded = HeadlessRunner.boundedDurationSeconds(clamped) else {
            return nil
        }
        let waitNs = UInt64((bounded * 1_000_000_000.0).rounded(.toNearestOrEven))
        let (deadline, overflow) = start.addingReportingOverflow(waitNs)
        return overflow ? nil : deadline
    }

    /// Returns all events due at or before `nowNs`, advancing `nextIndex`.
    public mutating func takeDue(at nowNs: UInt64) -> [ScriptStep] {
        guard !stopped, startNs != nil else { return [] }
        var due: [ScriptStep] = []
        while let target = nextAtNs(), target <= nowNs {
            due.append(events[nextIndex])
            nextIndex += 1
        }
        return due
    }

    /// Returns `true` once all events have been delivered (never returns `true` for an
    /// unreachable event that failed clock conversion).
    public mutating func takeDone() -> Bool {
        guard !stopped, !doneReported, startNs != nil, nextIndex >= events.count else {
            return false
        }
        doneReported = true
        return true
    }
}
