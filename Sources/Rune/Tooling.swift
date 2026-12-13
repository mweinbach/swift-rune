import Foundation
#if !os(WASI) && canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(Dispatch)
import Dispatch
#endif
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#if canImport(simd)
import simd
#endif
#if canImport(CoreText)
import CoreText
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Declarative application specification (`rune::App<State>`).
public struct AppSpec<State> {
    var inspectSocketEndpoint: String?
    var inspectInputDenied = false
    public var title: String
    public var size: Vec2
    public var minSize: Vec2?
    public var dark: Bool?
    public var colorScheme: ColorScheme = .system
    public var srgbBlend: Bool
    public var wideColor: Bool
    public var wideColorBlend: WideColorBlend
    public var wideColorDepth: WideColorDepth
    public var systemChrome: SystemChrome
    public var frameSink: (any FrameSink)? = nil
    public var gpuFrameSink: (any GpuFrameSink)? = nil
    public var maxNativeMaterials = MAX_NATIVE_MATERIALS
    public var frameLatency: UInt32?
    public var gpuLossPolicy: GpuLossPolicy = .default
    var settleState: ((State) -> Bool)?
    var settleTimeout: Double?
    var strictKeys: Bool?
    public var makeState: () -> State
    var needsStateFactory = false
    var playgroundStateFactory: (() -> State)?
    var makePlaygroundState: () -> State { playgroundStateFactory ?? makeState }
    var sceneRegistry = SceneRegistry<State>()
    /// Swift dictionary view of the named presets. Use `scene(_:_:)` and
    /// `sceneOrder` for names with distinct but canonically equivalent UTF-8.
    public var scenes: [String: (inout State, inout Tx) -> Void] {
        get { sceneRegistry.dictionary }
        set { sceneRegistry.dictionary = newValue }
    }
    public var sceneOrder: [String] {
        get { sceneRegistry.order }
        set { sceneRegistry.order = newValue }
    }
    public var fonts: [Data]
    public var families: [String]
    public internal(set) var familyFeatureDefaults: FamilyFeatureMap = [:]
    public var setup: ((Waker) -> Void)?
    /// Mutate the initialized state after restoration and before the first view.
    public var setupState: ((inout State, Waker) -> Void)?
    public var poll: ((inout State, Double, inout Tx) -> Bool)?
    public var onClockChange: ClockChangeHandler<State>?
    public var ambientFpsValue: Float?
    public var unfocusedFpsValue: Float?
    public var onRest: ((inout State, inout Tx) -> Bool)?
    public var onActiveTrim: ((inout State, inout Tx) -> Bool)?
    public var onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public var onFileDrop: ((inout State, [URL], inout Tx) -> Void)?
    public var onFileDropPhase: ((inout State, FileDropPhase, inout Tx) -> Void)?
    public var view: (State, inout Cx<State>) -> El<State>
    internal var turnHooks: WindowTurnHooks<State>?

    public init(
        title: String = "Rune",
        size: Vec2 = Vec2(800, 600),
        minSize: Vec2? = nil,
        dark: Bool? = nil,
        srgbBlend: Bool = true,
        wideColor: Bool = false,
        wideColorBlend: WideColorBlend = .linear,
        wideColorDepth: WideColorDepth = .float16,
        systemChrome: SystemChrome = SystemChrome(),
        state: @autoclosure @escaping () -> State,
        scenes: [String: (inout State, inout Tx) -> Void] = [:],
        fonts: [Data] = [],
        families: [String] = [],
        setup: ((Waker) -> Void)? = nil,
        setupState: ((inout State, Waker) -> Void)? = nil,
        poll: ((inout State, Double, inout Tx) -> Bool)? = nil,
        onClockChange: ClockChangeHandler<State>? = nil,
        onKey: ((inout State, KeyEvent, inout Tx) -> Bool)? = nil,
        onFileDrop: ((inout State, [URL], inout Tx) -> Void)? = nil,
        onFileDropPhase: ((inout State, FileDropPhase, inout Tx) -> Void)? = nil,
        view: @escaping (State, inout Cx<State>) -> El<State>
    ) {
        self.title = title
        self.size = size
        self.minSize = minSize
        self.dark = dark
        self.srgbBlend = srgbBlend
        self.wideColor = wideColor
        self.wideColorBlend = wideColorBlend
        self.wideColorDepth = wideColorDepth
        self.systemChrome = systemChrome
        self.makeState = state
        self.sceneRegistry = SceneRegistry(scenes, order: scenes.keys.sorted())
        self.fonts = fonts
        self.families = families
        self.setup = setup
        self.setupState = setupState
        self.poll = poll
        self.onClockChange = onClockChange
        self.onKey = onKey
        self.onFileDrop = onFileDrop
        self.onFileDropPhase = onFileDropPhase
        self.view = view
    }

    public func scene(_ name: String, _ apply: @escaping (inout State) -> Void) -> Self {
        scene(name) { state, _ in apply(&state) }
    }

    public func scene(_ name: String, _ apply: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.sceneRegistry.register(name, apply)
        return copy
    }

    public func srgbBlend(_ enabled: Bool) -> Self {
        var copy = self
        copy.srgbBlend = enabled
        return copy
    }

    public func wideColor(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.wideColor = enabled
        return copy
    }

    public func wideColorBlend(_ blend: WideColorBlend) -> Self {
        var copy = self
        copy.wideColorBlend = blend
        return copy
    }

    public func wideColorDepth(_ depth: WideColorDepth) -> Self {
        var copy = self
        copy.wideColorDepth = depth
        return copy
    }

    public func font(_ data: Data) -> Self {
        var copy = self
        copy.fonts.append(data)
        return copy
    }

    public func fonts(_ data: [Data]) -> Self {
        var copy = self
        copy.fonts.append(contentsOf: data)
        return copy
    }

    public func family(_ name: String) -> Self {
        var copy = self
        copy.families.append(name)
        return copy
    }

    public func families(_ names: [String]) -> Self {
        var copy = self
        copy.families.append(contentsOf: names)
        return copy
    }

    public func setup(_ hook: @escaping (Waker) -> Void) -> Self {
        var copy = self
        copy.setup = hook
        copy.setupState = nil
        return copy
    }

    /// Run once before the first view, and again when a live edit reruns setup.
    public func setup(_ hook: @escaping (inout State, Waker) -> Void) -> Self {
        var copy = self
        copy.setup = nil
        copy.setupState = hook
        return copy
    }

    public func poll(_ hook: @escaping (inout State, Double, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.poll = hook
        return copy
    }

    public func onFileDrop(_ hook: @escaping (inout State, [URL], inout Tx) -> Void) -> Self {
        var copy = self
        copy.onFileDrop = hook
        return copy
    }

    public func onFileDropPhase(_ hook: @escaping (inout State, FileDropPhase, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onFileDropPhase = hook
        return copy
    }
}

/// Parsed `mark:NAME[+|-SECONDS]` reference (`tooling/args.rs`).
public struct ToolingMarkOffset: Sendable, Equatable {
    public var name: String
    public var offset: Double

    public init(name: String, offset: Double = 0.0) {
        self.name = name
        self.offset = offset
    }
}

/// Parsed headless CLI arguments (`rune::tooling::Args`).
public struct ToolingArgs: Sendable, Equatable {
    /// The Swift headless API returns a final image in addition to any
    /// requested files. Process startup only consumes the run report.
    internal var returnsFinalImage = true
    public var snapPath: String? = nil
    public var treePath: String? = nil
    public var sceneName: String? = nil
    public var scriptArg: String? = nil
    public var framesDir: String? = nil
    public var outDir: String? = nil
    public var frameCount: Int? = nil
    public var stripPath: String? = nil
    public var stripCols: Int = 10
    public var fps: Double = 60.0
    public var pixelScale: Float = 2.0
    public var viewportOverride: Vec2? = nil
    public var darkOverride: Bool? = nil
    public var reducedMotion: Bool = false
    public var prefer = HeadlessPreferences()
    public var textScale: Float?
    public var timeScale: Double = 1.0
    public var cpuBootDirectory: String?
    public var cpuBootThreads: Int = 6
    private var parseError: String?
    public var forceCPU: Bool = false
    /// Require the platform GPU driver for captures, surfacing initialization errors.
    public var requireGPU: Bool = false
    public var durationOverride: Double? = nil
    public var untilIdle: Double?
    public var maxDuration: Double?
    public var clipOut: String?
    public var videoFps: Double?
    public var seekable = false
    public var shutter: Shutter?
    public var videoCodec: VideoCodec?
    public var prores: ProResProfile?
    public var crf: UInt8?
    public var bitrate: String?
    public var videoRate: Double { videoFps ?? fps }
    public var durationAuto: Bool = false
    public var atTime: Double? = nil
    public var atMark: ToolingMarkOffset? = nil
    public var atMarkExpr: String? = nil
    public var startTime: Double = 0.0
    public var startMark: ToolingMarkOffset? = nil
    public var startMarkExpr: String? = nil
    public var cropKey: String? = nil
    public var cropRects: [[Float]] = []
    public var stripEvery: Int? = nil
    public var listScenes: Bool = false
    public var json: Bool = false
    public var listStories = false
    public var listStoriesPath: String?
    public var planPath: String?
    public var stageSize: Vec2?
    public var stageOnly = false
    public var hasPlayground: Bool = false
    public var playgroundName: String? = nil
    public var playgroundVariant: String? = nil
    public var wholeWindow: Bool = false
    public var settle: Bool = false
    public var scrollBars: ScrollBars? = nil
    public var fontSmoothing: FontSmoothing? = nil
    public var subpixelLayout: SubpixelLayoutPreference? = nil
    public var displayPanel: DisplayPanelPreference? = nil
    public var lcdFilter: LcdFilterMode? = nil
    public var oledSubpixel: Bool? = nil
    public var windowName: String? = nil
    public var listWindows: Bool = false
    public var chromeOverlay: Bool = false
    public var realtime: Bool = false
    public var inspectSocket: String?
    public var inspectBackground = false
    public var windowScriptPath: String? = nil
    public var tracePath: String? = nil
    public var traceAll: Bool = false
    public var isNative: Bool = false
    public var keysCorner: KeycapsCorner? = nil
    public var keysThemeDark: Bool? = nil
    public var showPointer: Bool = false
    public var firstPixels: Bool = false
    public var desktopPath: String? = nil
    public var videoPath: String? = nil
    public var treeAt: [TreeTime] = []
    public var htmlPath: String? = nil
    public var htmlTemplatePath: String? = nil
    public var htmlWidths: [Float] = []
    public var hotEnabled: Bool = false
    public var snapOnPatch: String?
    public var hotControl: String?
    public var hotPath: String? = nil
    public var hotThemePath: String? = nil
    public var hotKnobsPath: String? = nil
    public var hotShadersDir: String? = nil
    public var hotScriptPath: String? = nil
    public var hotSnapshotOutPath: String? = nil
    public var hotDiffBaseline: String? = nil
    public var extraArgs: [String] = []

    public init() {}

    /// Applies any CLI `--subpixel-layout`, `--display-panel`, `--lcd-filter`, and `--oled-subpixel` overrides onto `base`.
    public func applyingTextDisplayOverrides(to base: TextDisplayPolicy) -> TextDisplayPolicy {
        var resolved = base
        if let subpixelLayout {
            resolved.subpixelLayout = subpixelLayout
            if subpixelLayout != .custom && subpixelLayout != .auto {
                resolved.customSubpixelGeometry = nil
            }
        }
        if let displayPanel {
            resolved.panel = displayPanel
        }
        if let lcdFilter {
            resolved.lcdFilter = lcdFilter
        }
        if let oledSubpixel {
            resolved.oledSubpixelRendering = oledSubpixel
        }
        return resolved
    }

    /// Static metadata for every command-line flag Rune's tooling parser accepts (`Args::flags`).
    public static func flags() -> [ToolingFlagSpec] {
        toolingFlags()
    }

    /// Splits a process command line into Rune's flags and app arguments (`Args::parse_process_argv`).
    /// When `devTooling` is false, Rune parses no process flags and returns every argument untouched.
    public static func parseProcessArgv(_ argv: [String], devTooling: Bool) -> (args: ToolingArgs, extra: [String]) {
        guard devTooling else {
            return (ToolingArgs(), argv)
        }
        let parsed = parse(argv)
        return (parsed, parsed.extraArgs)
    }

    public var isHeadlessRequested: Bool {
        if snapOnPatch != nil { return true }
        if inspectSocket != nil && realtime && !isNative { return true }
        if untilIdle != nil || maxDuration != nil || clipOut != nil || shutter != nil { return true }
        if snapPath != nil || cpuBootDirectory != nil || cropKey != nil || parseError != nil { return true }
        if treePath != nil || htmlPath != nil || videoPath != nil || stripPath != nil || desktopPath != nil { return true }
        if listScenes || listStories || firstPixels || listWindows || planPath != nil { return true }
        if !isNative {
            if scriptArg != nil || tracePath != nil || frameCount != nil || durationOverride != nil { return true }
            if durationAuto || outDir != nil || framesDir != nil { return true }
        }
        return false
    }

    public static func parseMarkTime(_ raw: String) -> ToolingMarkOffset? {
        guard raw.hasPrefix("mark:") else { return nil }
        let rest = String(raw.dropFirst("mark:".count))
        guard !rest.isEmpty else { return nil }
        if let plusIdx = rest.lastIndex(of: "+"), plusIdx > rest.startIndex,
           let offset = Double(rest[rest.index(after: plusIdx)...]), offset.isFinite {
            return ToolingMarkOffset(name: String(rest[..<plusIdx]), offset: offset)
        }
        if let minusIdx = rest.lastIndex(of: "-"), minusIdx > rest.startIndex,
           let offset = Double(rest[rest.index(after: minusIdx)...]), offset.isFinite {
            return ToolingMarkOffset(name: String(rest[..<minusIdx]), offset: -offset)
        }
        return ToolingMarkOffset(name: rest, offset: 0.0)
    }

    /// Resolves a `mark:` expression (without the `mark:` prefix) against loaded script marks.
    /// Exact mark names win before splitting trailing `+SECONDS` / `-SECONDS` offsets (`headless.rs`).
    public static func resolveMarkTime(_ spec: String, marks: [String: Double]) throws -> Double {
        try resolveMarkTime(spec, known: marks.keys.sorted()) { marks[$0] }
    }

    static func resolveMarkTime(_ spec: String, known: [String], lookup: (String) -> Double?) throws -> Double {
        if let exact = lookup(spec) {
            return max(0.0, exact)
        }
        guard !spec.isEmpty else { throw ToolingError.unknownMark(name: spec, known: known) }
        var idx = spec.index(after: spec.startIndex)
        while idx < spec.endIndex {
            let ch = spec[idx]
            if ch == "+" || ch == "-" {
                if let offset = Double(spec[idx...]), offset.isFinite {
                    let name = String(spec[..<idx])
                    guard let base = lookup(name) else {
                        throw ToolingError.unknownMark(name: name, known: known)
                    }
                    return max(0.0, base + offset)
                }
            }
            idx = spec.index(after: idx)
        }
        if spec.contains("+") || spec.contains("-") {
            throw ToolingError.invalidMarkTime(spec: spec, known: known)
        }
        throw ToolingError.unknownMark(name: spec, known: known)
    }

    func resolvedStartTime(known: [String], lookup: (String) -> Double?) throws -> Double {
        if let expr = startMarkExpr { return try Self.resolveMarkTime(expr, known: known, lookup: lookup) }
        if let mark = startMark {
            guard let base = lookup(mark.name) else {
                throw ToolingError.unknownMark(name: mark.name, known: known)
            }
            return max(0, base + mark.offset)
        }
        return startTime
    }

    public static func parse() -> ToolingArgs {
        #if os(WASI) && !RUNE_TOOLING
        ToolingProcessArgs.setExtraArgs([])
        return ToolingArgs()
        #else
        let argv = Array(CommandLine.arguments.dropFirst())
        guard processToolingEnabled() else {
            var args = ToolingArgs()
            args.extraArgs = argv
            return args
        }
        var args = parse(argv)
        #if !os(WASI) && (DEBUG || RUNE_TOOLING)
        args.applyInspectionEnvironment(ProcessInfo.processInfo.environment, devTooling: true)
        #endif
        return args
        #endif
    }

    public static func parse(_ arguments: [String]) -> ToolingArgs {
        var out = ToolingArgs()
        #if os(WASI) && !RUNE_TOOLING
        ToolingProcessArgs.setExtraArgs(arguments)
        out.extraArgs = arguments
        return out
        #else
        var invalidPlanDefault: String?
        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            switch arg {
            case "--snap":
                if i + 1 < arguments.count { out.snapPath = arguments[i + 1]; i += 1 }
            case "--cpu-boot":
                if i + 1 < arguments.count {
                    i += 1
                    out.cpuBootDirectory = arguments[i]
                } else {
                    out.parseError = "--cpu-boot needs a value"
                }
            case "--cpu-boot-threads":
                if i + 1 < arguments.count {
                    i += 1
                    let raw = arguments[i].trimmingCharacters(in: .whitespaces)
                    if let n = Double(raw), n.isFinite, let count = Int(exactly: max(1, n.rounded(.towardZero))) {
                        out.cpuBootThreads = count
                    } else {
                        out.parseError = "not a number: \(raw)"
                    }
                } else {
                    out.parseError = "--cpu-boot-threads needs a value"
                }
            case "--tree":
                if i + 1 < arguments.count { out.treePath = arguments[i + 1]; i += 1 }
            case "--tree-at":
                if i + 1 < arguments.count {
                    i += 1
                    do {
                        out.treeAt = try parseTreeAt(arguments[i])
                    } catch {
                        out.parseError = error.localizedDescription
                    }
                } else {
                    out.parseError = "--tree-at needs a value"
                }
            case "--settle":
                out.settle = true
            case "--font-smoothing":
                if i + 1 < arguments.count {
                    i += 1
                    do {
                        out.fontSmoothing = try parseFontSmoothing(arguments[i])
                    } catch {
                        out.parseError = error.localizedDescription
                    }
                } else {
                    out.parseError = "--font-smoothing needs a value"
                }
            case "--subpixel-layout":
                if i + 1 < arguments.count {
                    i += 1
                    do {
                        out.subpixelLayout = try parseSubpixelLayout(arguments[i])
                    } catch {
                        out.parseError = error.localizedDescription
                    }
                } else {
                    out.parseError = "--subpixel-layout needs a value"
                }
            case "--display-panel":
                if i + 1 < arguments.count {
                    i += 1
                    do {
                        out.displayPanel = try parseDisplayPanel(arguments[i])
                    } catch {
                        out.parseError = error.localizedDescription
                    }
                } else {
                    out.parseError = "--display-panel needs a value"
                }
            case "--lcd-filter":
                if i + 1 < arguments.count {
                    i += 1
                    do {
                        out.lcdFilter = try parseLcdFilter(arguments[i])
                    } catch {
                        out.parseError = error.localizedDescription
                    }
                } else {
                    out.parseError = "--lcd-filter needs a value"
                }
            case "--oled-subpixel":
                if i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") {
                    i += 1
                    do {
                        out.oledSubpixel = try parseOledSubpixel(arguments[i])
                    } catch {
                        out.parseError = error.localizedDescription
                    }
                } else {
                    out.oledSubpixel = true
                }
            case "--window-script":
                if i + 1 < arguments.count {
                    i += 1
                    out.windowScriptPath = arguments[i]
                } else {
                    out.parseError = "--window-script needs a value"
                }
            case "--scene":
                if i + 1 < arguments.count { out.sceneName = arguments[i + 1]; i += 1 }
            case "--script":
                if i + 1 < arguments.count { out.scriptArg = arguments[i + 1]; i += 1 }
            case "--frames":
                if i + 1 < arguments.count {
                    let v = arguments[i + 1]
                    if let n = Int(v) {
                        out.frameCount = max(0, n)
                    } else if let number = Double(v) {
                        if number.isFinite, let n = Int(exactly: max(0, number.rounded(.towardZero))) {
                            out.frameCount = n
                        } else {
                            out.parseError = "--frames exceeds the frame counter"
                        }
                    } else {
                        // Swift also accepts a frame dump directory here.
                        out.framesDir = v
                    }
                    i += 1
                }
            case "--out":
                if i + 1 < arguments.count { out.outDir = arguments[i + 1]; i += 1 }
            case "--strip":
                if i + 1 < arguments.count { out.stripPath = arguments[i + 1]; i += 1 }
            case "--cols", "--every":
                if i + 1 < arguments.count {
                    i += 1
                    if let value = Double(arguments[i]), value.isFinite,
                       let count = Int(exactly: max(1, value.rounded(.towardZero))) {
                        if arg == "--cols" { out.stripCols = count } else { out.stripEvery = count }
                    } else {
                        out.parseError = "not a number: \(arguments[i])"
                    }
                }
            case "--fps":
                if i + 1 < arguments.count {
                    i += 1
                    if let v = Double(arguments[i]), v.isFinite, v > 0 { out.fps = v }
                    else { out.parseError = "--fps must be finite and above zero" }
                }
            case "--scale":
                if i + 1 < arguments.count, let v = Float(arguments[i + 1]), v.isFinite && v > 0 {
                    out.pixelScale = v
                }
                if i + 1 < arguments.count { i += 1 }
            case "--time-scale":
                if i + 1 < arguments.count {
                    i += 1
                    if let v = Double(arguments[i]), v.isFinite { out.timeScale = max(0.01, v) }
                    else { out.parseError = "not a number: \(arguments[i])" }
                }
            case "--seekable": out.seekable = true
            case "--shutter", "--codec", "--prores", "--crf", "--bitrate":
                let flag = arguments[i]
                if i + 1 < arguments.count {
                    i += 1
                    do {
                        switch flag {
                        case "--shutter": out.shutter = try Shutter.parse(arguments[i])
                        case "--codec": out.videoCodec = try VideoCodec.parse(arguments[i])
                        case "--prores": out.prores = try ProResProfile.parse(arguments[i])
                        case "--crf": out.crf = try parseCRF(arguments[i])
                        default: out.bitrate = try parseBitrate(arguments[i])
                        }
                    } catch { out.parseError = error.localizedDescription }
                } else { out.parseError = flag + " needs a value" }
            case "--until-idle", "--max-duration", "--clip-out", "--video-fps":
                let flag = arguments[i]
                if i + 1 < arguments.count {
                    i += 1
                    let value = arguments[i]
                    if flag == "--clip-out" { out.clipOut = value }
                    else if let seconds = Double(value) {
                        if flag == "--until-idle" { out.untilIdle = seconds }
                        else if flag == "--video-fps" { out.videoFps = seconds }
                        else { out.maxDuration = seconds }
                    } else { out.parseError = flag + " needs a number of seconds" }
                } else { out.parseError = flag + " needs a value" }
            case "--duration":
                if i + 1 < arguments.count {
                    let v = arguments[i + 1]
                    out.durationAuto = false
                    out.durationOverride = nil
                    if v == "auto" {
                        out.durationAuto = true
                    } else if let d = Double(v), d.isFinite {
                        out.durationOverride = max(0, d)
                    } else {
                        out.parseError = "not a number: \(v)"
                    }
                    i += 1
                }
            case "--at":
                if i + 1 < arguments.count {
                    out.atMark = nil
                    out.atMarkExpr = nil
                    let v = arguments[i + 1]
                    if !v.hasPrefix("mark:"), Double(v).map({ $0.isFinite && $0 >= 0 }) != true {
                        invalidPlanDefault = "--at must be finite and non-negative"
                    }
                    if v.hasPrefix("mark:") {
                        let expr = String(v.dropFirst("mark:".count))
                        if !expr.isEmpty {
                            out.atMarkExpr = expr
                        }
                        out.atMark = parseMarkTime(v)
                    } else if let d = Double(v) {
                        out.atTime = max(0, d)
                    }
                    i += 1
                }
            case "--start":
                if i + 1 < arguments.count {
                    out.startMark = nil
                    out.startMarkExpr = nil
                    let v = arguments[i + 1]
                    if v.hasPrefix("mark:") {
                        let expr = String(v.dropFirst("mark:".count))
                        if !expr.isEmpty {
                            out.startMarkExpr = expr
                        }
                        out.startMark = parseMarkTime(v)
                    } else if let d = Double(v) {
                        out.startTime = max(0, d)
                    }
                    i += 1
                }
            case "--crop":
                if i + 1 < arguments.count {
                    i += 1
                    let value = arguments[i]
                    if value.contains(",") {
                        let fields = value.split(separator: ",", omittingEmptySubsequences: false)
                        let points = fields.compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
                        if fields.count == 4, points.count == 4 {
                            out.cropRects.append(points)
                        } else {
                            out.parseError = "--crop is x,y,w,h in points, or an element's key or path"
                        }
                    } else {
                        out.cropKey = value
                    }
                } else {
                    out.parseError = "--crop needs a value"
                }
            case "--list-scenes":
                out.listScenes = true
            case "--json":
                out.json = true
            case "--list-stories":
                out.listStories = true
                if i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") {
                    i += 1
                    out.listStoriesPath = arguments[i]
                }
            case "--plan":
                if i + 1 < arguments.count {
                    i += 1
                    out.planPath = arguments[i]
                } else { out.parseError = "--plan needs a value" }
            case "--stage-only":
                out.stageOnly = true
            case "--playground":
                out.hasPlayground = true
                if i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") {
                    out.playgroundName = arguments[i + 1]
                    i += 1
                }
            case "--variant":
                if i + 1 < arguments.count { out.playgroundVariant = arguments[i + 1]; i += 1 }
            case "--whole-window":
                out.wholeWindow = true
            case "--scroll-bars":
                if i + 1 < arguments.count {
                    switch arguments[i + 1].lowercased() {
                    case "automatic", "auto": out.scrollBars = .automatic
                    case "when-scrolling", "whenscrolling": out.scrollBars = .whenScrolling
                    case "always": out.scrollBars = .always
                    default: break
                    }
                    i += 1
                }
            case "--window":
                if i + 1 < arguments.count { out.windowName = arguments[i + 1]; i += 1 }
            case "--list-windows":
                out.listWindows = true
            case "--chrome":
                out.chromeOverlay = true
            case "--realtime":
                out.realtime = true
            case "--native":
                out.isNative = true
            case "--keys":
                if i + 1 < arguments.count, let corner = KeycapsCorner.parse(arguments[i + 1]) {
                    out.keysCorner = corner
                    i += 1
                } else {
                    out.keysCorner = .bottomLeft
                }
            case "--keys-theme":
                if i + 1 < arguments.count {
                    if let parsedTheme = Keycaps.parseTheme(arguments[i + 1]) {
                        out.keysThemeDark = parsedTheme
                    }
                    i += 1
                }
            case "--pointer":
                out.showPointer = true
            case "--first-pixels":
                out.firstPixels = true
            case "--desktop":
                if i + 1 < arguments.count { out.desktopPath = arguments[i + 1]; i += 1 }
            case "--trace":
                if i + 1 < arguments.count { out.tracePath = arguments[i + 1]; i += 1 }
            case "--trace-all":
                out.traceAll = true
            case "--video":
                if i + 1 < arguments.count { out.videoPath = arguments[i + 1]; i += 1 }
            case "--theme":
                if i + 1 < arguments.count {
                    if !["dark", "light"].contains(arguments[i + 1]) { invalidPlanDefault = "--theme is dark or light" }
                    let t = arguments[i + 1].lowercased()
                    if t == "dark" { out.darkOverride = true }
                    else if t == "light" { out.darkOverride = false }
                    i += 1
                }
            case "--size", "--stage":
                if i + 1 < arguments.count {
                    i += 1
                    do {
                        let size = try dimensions(arguments[i], flag: arg)
                        if arg == "--size" { out.viewportOverride = size }
                        else { out.stageSize = size }
                    } catch { out.parseError = error.localizedDescription }
                } else { out.parseError = "\(arg) needs a value" }
            case "--dark":
                out.darkOverride = true
            case "--light":
                out.darkOverride = false
            case "--reduced-motion":
                out.reducedMotion = true
            case "--inspect-socket":
                if i + 1 < arguments.count {
                    i += 1
                    out.inspectSocket = arguments[i]
                } else { out.parseError = "--inspect-socket needs a value" }
            case "--inspect-background":
                out.inspectBackground = true
            case "--prefer", "--text-scale":
                guard i + 1 < arguments.count else {
                    out.parseError = "\(arg) needs a value"
                    break
                }
                i += 1
                do {
                    let raw = arguments[i]
                    if arg == "--prefer" { out.prefer = try HeadlessPreferences.parse(raw) }
                    else { out.textScale = try HeadlessPreferences.scale(Float(raw.trimmingCharacters(in: .whitespacesAndNewlines))) }
                } catch {
                    out.parseError = arg == "--text-scale" ? "--text-scale must be a finite number above 0" : error.localizedDescription
                }
            case "--cpu", "--force-cpu":
                out.forceCPU = true
                out.requireGPU = false
            case "--gpu":
                out.requireGPU = true
                out.forceCPU = false
            case "--html":
                if i + 1 < arguments.count { out.htmlPath = arguments[i + 1]; i += 1 }
            case "--html-template":
                if i + 1 < arguments.count { out.htmlTemplatePath = arguments[i + 1]; i += 1 }
            case "--html-widths":
                if i + 1 < arguments.count {
                    out.htmlWidths = arguments[i + 1]
                        .split(separator: ",")
                        .compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
                        .filter { $0 > 0 }
                    i += 1
                }
            case "--snap-on-patch", "--hot-control":
                if i + 1 < arguments.count {
                    i += 1
                    if arg == "--snap-on-patch" { out.snapOnPatch = arguments[i] }
                    else { out.hotControl = arguments[i] }
                } else {
                    out.parseError = "\(arg) needs a value"
                }
            case "--hot":
                out.hotEnabled = true
                if i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") {
                    out.hotPath = arguments[i + 1]
                    i += 1
                }
            case "--hot-theme":
                out.hotEnabled = true
                if i + 1 < arguments.count { out.hotThemePath = arguments[i + 1]; i += 1 }
            case "--hot-knobs":
                out.hotEnabled = true
                if i + 1 < arguments.count { out.hotKnobsPath = arguments[i + 1]; i += 1 }
            case "--hot-shaders":
                out.hotEnabled = true
                if i + 1 < arguments.count { out.hotShadersDir = arguments[i + 1]; i += 1 }
            case "--hot-script":
                out.hotEnabled = true
                if i + 1 < arguments.count { out.hotScriptPath = arguments[i + 1]; i += 1 }
            case "--hot-snapshot-out":
                out.hotEnabled = true
                if i + 1 < arguments.count { out.hotSnapshotOutPath = arguments[i + 1]; i += 1 }
            case "--hot-diff":
                out.hotEnabled = true
                if i + 1 < arguments.count { out.hotDiffBaseline = arguments[i + 1]; i += 1 }
            default:
                out.extraArgs.append(arg)
            }
            i += 1
        }
        if out.planPath != nil, let invalidPlanDefault { out.parseError = out.parseError ?? invalidPlanDefault }
        return out
        #endif
    }

    /// Validated variant of `parse(_:)` that throws `ToolingError.invalidArgument` for invalid CLI flags (`args.rs`).
    public static func parseChecked(_ arguments: [String]) throws -> ToolingArgs {
        #if os(WASI) && !RUNE_TOOLING
        var args = ToolingArgs()
        args.extraArgs = arguments
        return args
        #else
        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            func nextVal() throws -> String {
                guard i + 1 < arguments.count else {
                    throw ToolingError.invalidArgument("\(arg) needs a value")
                }
                i += 1
                return arguments[i]
            }
            switch arg {
            case "--size", "--stage":
                _ = try dimensions(nextVal(), flag: arg)
            case "--scale":
                let v = try nextVal()
                guard let s = Float(v.trimmingCharacters(in: .whitespaces)), s.isFinite && s > 0 else {
                    throw ToolingError.invalidArgument("--scale is a number above 0: \(v)")
                }
            case "--keys-theme":
                let v = try nextVal()
                guard Keycaps.parseTheme(v) != nil else {
                    throw ToolingError.invalidArgument("--keys-theme is auto, light or dark")
                }
            case "--scroll-bars":
                let v = try nextVal().lowercased()
                guard ["always", "when-scrolling", "whenscrolling", "automatic", "auto"].contains(v) else {
                    throw ToolingError.invalidArgument("--scroll-bars is when-scrolling, always or automatic: \(v)")
                }
            case "--font-smoothing":
                let v = try nextVal()
                _ = try parseFontSmoothing(v)
            case "--subpixel-layout":
                let v = try nextVal()
                _ = try parseSubpixelLayout(v)
            case "--display-panel":
                let v = try nextVal()
                _ = try parseDisplayPanel(v)
            case "--lcd-filter":
                let v = try nextVal()
                _ = try parseLcdFilter(v)
            case "--oled-subpixel":
                if i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") {
                    i += 1
                    _ = try parseOledSubpixel(arguments[i])
                }
            case "--tree-at":
                let v = try nextVal()
                _ = try parseTreeAt(v)
            case "--keys":
                if i + 1 < arguments.count, KeycapsCorner.parse(arguments[i + 1]) != nil {
                    i += 1
                }
            case "--playground", "--list-stories", "--hot":
                if i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") {
                    i += 1
                }
            case "--at", "--start":
                let value = try nextVal()
                if value.hasPrefix("mark:") {
                    guard value.utf8.count > 5 else {
                        throw ToolingError.invalidArgument("\(arg) mark needs a name")
                    }
                } else if Double(value)?.isFinite != true {
                    throw ToolingError.invalidArgument("not a number: \(value)")
                }
            case "--fps":
                let value = try nextVal()
                guard Double(value) != nil else { throw ToolingError.invalidArgument("not a number: \(value)") }
            case "--html-widths":
                let value = try nextVal()
                for width in value.split(separator: ",", omittingEmptySubsequences: false) {
                    guard let w = Float(width.trimmingCharacters(in: .whitespaces)), w.isFinite, w > 0 else {
                        throw ToolingError.invalidArgument("--html-widths is a list of widths above 0: \(value)")
                    }
                }
            default:
                if case .required = Self.flag(named: arg)?.value { _ = try nextVal() }
            }
            i += 1
        }
        let parsed = parse(arguments)
        try parsed.checkCaptureArguments()
        return parsed
        #endif
    }

    public func validate() throws {
        try checkCaptureArguments()
    }

    func checkCaptureArguments() throws {
        if let parseError { throw ToolingError.invalidArgument(parseError) }
        try validatePlaygroundCaptures()
        try validateInspectionArguments()
        if let textScale, !textScale.isFinite || textScale <= 0 {
            throw ToolingError.invalidArgument("--text-scale must be finite and above zero")
        }
        guard fps.isFinite, fps > 0, Int(exactly: (fps * 30).rounded()) != nil else {
            throw ToolingError.invalidArgument("Invalid capture frame rate")
        }
        guard Int(exactly: (startTime * fps).rounded()) != nil,
              Int(exactly: ((atTime ?? 0) * fps).rounded()) != nil else {
            throw ToolingError.invalidArgument("Capture time exceeds the frame counter")
        }
        if let videoFps, !videoFps.isFinite || videoFps <= 0 {
            throw ToolingError.invalidArgument("--video-fps must be finite and above zero")
        }
        if (seekable || videoFps != nil) && videoPath == nil {
            throw ToolingError.invalidArgument("--seekable and --video-fps need --video")
        }
        if videoPath == nil && (videoCodec != nil || prores != nil || crf != nil || bitrate != nil) {
            throw ToolingError.invalidArgument("--codec, --prores, --crf and --bitrate need --video")
        }
        if crf != nil, bitrate != nil { throw ToolingError.invalidArgument("--crf cannot be combined with --bitrate") }
        if videoCodec != nil, prores != nil { throw ToolingError.invalidArgument("--codec cannot be combined with --prores") }
        try shutter?.validate()
        if shutter != nil && (isNative || desktopPath != nil) {
            throw ToolingError.invalidArgument("--shutter requires a single-window headless capture")
        }
        if let untilIdle, !untilIdle.isFinite || untilIdle < 0 {
            throw ToolingError.invalidArgument("--until-idle must be finite and non-negative")
        }
        if let maxDuration, !maxDuration.isFinite || maxDuration <= 0 {
            throw ToolingError.invalidArgument("--max-duration must be finite and above zero")
        }
        if isNative && (untilIdle != nil || maxDuration != nil || clipOut != nil) {
            throw ToolingError.invalidArgument("Clip capture flags require a headless run")
        }
        if desktopPath != nil && listScenes {
            throw ToolingError.invalidArgument("--desktop cannot be combined with --list-scenes")
        }
        if desktopPath != nil && (untilIdle != nil || clipOut != nil) {
            throw ToolingError.invalidArgument("--until-idle and --clip-out cannot be used with --desktop")
        }
        if settle && planPath == nil && untilIdle == nil && maxDuration == nil && clipOut == nil && snapPath == nil && treePath == nil && videoPath == nil && frameCount == nil
            && stripPath == nil && outDir == nil && framesDir == nil && durationOverride == nil && !durationAuto {
            throw ToolingError.invalidArgument("--settle needs --snap, --tree, --video, --out, --strip or --frames")
        }
        if !treeAt.isEmpty && treePath == nil {
            throw ToolingError.invalidArgument("--tree-at needs --tree")
        }
        if cpuBootDirectory != nil && snapPath == nil {
            throw ToolingError.invalidArgument("--cpu-boot needs --snap")
        }
        if windowScriptPath != nil && isHeadlessRequested {
            throw ToolingError.invalidArgument("--window-script replays in a real window: it does not combine with a headless run (--script, --snap, --tree, ...)")
        }
    }
}

/// Synthetic input event parsed from `--script` JSON.
public struct ScriptStep: Sendable, Equatable {
    public enum Position: Sendable, Equatable {
        case key(String)
        case xy(Float, Float)
        case relative(Float, Float)
        /// Eased fraction `0...1` from the last pointer-down position toward the centre of `key`'s shown part.
        case toward(String, Float)
    }

    public enum Action: Sendable, Equatable {
        case move
        case pointerLeave
        case pointerMotion(dx: Float, dy: Float)
        case down(PointerButton, Mods)
        case up(PointerButton, Mods)
        case keyDown(KeyEvent)
        case keyRepeat(KeyEvent)
        case keyUp(KeyEvent)
        case physical(PhysicalInput)
        case physicalKey(PhysicalInput, KeyEvent, Character?)
        case shortcut(Chord)
        case menu(String)
        case paste(ClipboardContent)
        case ime(Ime)
        case scroll(dx: Float, dy: Float)
        case wheel(WheelEvent)
        case magnify(MagnifyEvent)
        case rotate(RotateEvent)
        case smartMagnify
        case fling(vx: Float, vy: Float)
        case resize(Vec2)
        case resizeDelta(dw: Float, dh: Float)
        case windowFocus(Bool)
        case mark(String)
        case awaitKey(key: String, waitS: Double)
        case reopen
        case power(PowerEvent)
        case closeRequest
        case quitRequest
        case quitRequestWithReason(QuitReason)
        case openUrl(String)
        case clipboardChange
        case service(message: String, input: ServiceInput)
        case share(SharedContent)
        case prefer(HeadlessPreferences)
        case textScale(Float)
        case openFiles([URL])
        case dragFiles([URL])
        case dropFiles([URL])
        case dragFilesLeave
        case popupPick(String?)
        case fileDialogAnswer(URL?)
        case fileDialogFiles([URL])
        case userPresence(UserPresenceEvent)
        /// `{"window": "KEY"}` (or `{"type": "window", "key": "KEY"}`): switch the active headless
        /// script window to the open window keyed `KEY` (`Kind::SelectWindow`, `d4cf8549d`).
        case selectWindow(String)
        /// `{"focus_key": "KEY", "ring": true}`: focus the element keyed `KEY` (as `Tx.focus`), showing
        /// its focus ring when `ring` (default `true`) (`Kind::FocusKey`, `da870c76f`).
        case focusKey(key: String, ring: Bool)

        var usesCurrentPointer: Bool {
            switch self {
            case .scroll, .wheel, .fling, .magnify, .rotate, .smartMagnify: true
            default: false
            }
        }
    }

    public var t: Double
    public var position: Position
    public var action: Action
}

/// Errors thrown by `HeadlessRunner` and CLI tooling validation.
public enum ToolingError: Error, LocalizedError, Equatable, Sendable {
    case unknownWindow(name: String, available: [String])
    case unknownMark(name: String, known: [String])
    case invalidMarkTime(spec: String, known: [String])
    case playgroundNotConfigured
    case unsupportedVideoContainer(ext: String)
    case ffmpegUnavailable
    case ffmpegFailed(status: Int32)
    case encoderError(message: String)
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case .unknownWindow(let name, let available):
            if available == ["main"] {
                return "no such window \"\(name)\"; this app has only 'main'"
            }
            return "no such window \"\(name)\"; available: \(available.joined(separator: ", "))"
        case .unknownMark(let name, let known):
            let list = known.isEmpty ? "none" : known.joined(separator: ", ")
            return "no mark \"\(name)\" in the script (marks: \(list))"
        case .invalidMarkTime(let spec, let known):
            let list = known.isEmpty ? "none" : known.joined(separator: ", ")
            return "invalid mark time \"\(spec)\": expected an exact mark name or NAME+SECONDS/NAME-SECONDS (marks: \(list))"
        case .playgroundNotConfigured:
            return "--playground requested, but app has no PlaygroundHost configured"
        case .unsupportedVideoContainer(let ext):
            return "unsupported video container .\(ext) (expected .mp4, .mov, or .webm)"
        case .ffmpegUnavailable:
            #if os(Windows)
            return "--video needs ffmpeg.exe on PATH"
            #else
            return "--video needs ffmpeg on PATH (macOS: brew install ffmpeg; Debian/Ubuntu: apt install ffmpeg)"
            #endif
        case .ffmpegFailed(let status):
            return "ffmpeg failed writing video (exit status \(status))"
        case .encoderError(let message):
            return message
        case .invalidArgument(let message):
            return message
        }
    }
}

/// Headless virtual-clock runner for `--snap`, `--tree`, `--script`, `--frames`, `--out`, and `--strip`.
public enum HeadlessRunner {
    /// Unpremultiplies premultiplied sRGB pixel bytes in linear space (`tooling/headless.rs::straight_alpha`).
    public static func straightAlpha(_ pixels: inout [UInt8]) {
        SurfaceAlpha.straightAlpha(&pixels)
    }

    /// Bound on extra zero-dt layout-callback passes `--settle` runs at capture frames (`SETTLE_PASSES`).
    public static let settlePasses: Int = 3

    /// Outcome of an `App.settleReady` wait during headless `--settle` (`SettleReadyOutcome`).
    public struct SettleOutcome: Sendable, Equatable {
        public var ready: Bool
        public var timedOut: Bool
        public var waitMs: Double

        public init(ready: Bool, timedOut: Bool, waitMs: Double) {
            self.ready = ready
            self.timedOut = timedOut
            self.waitMs = waitMs
        }
    }

    /// Shared by single-window and pooled captures. Poll and paint at the same virtual time.
    static func waitUntilReady(
        _ check: () -> Bool, timeout: Double, wake: HeadlessWakeSignal,
        drain: () -> Void, paint: () throws -> Void
    ) rethrows -> SettleOutcome {
        let start = RuneExecutionContext.hostUptime
        guard !check() else { return SettleOutcome(ready: true, timedOut: false, waitMs: 0) }
        let deadline = start + max(0, timeout)
        var ready = false
        // Even a zero timeout gets one drain. The predicate may have
        // published an update with the readiness signal.
        repeat {
            let remaining = deadline - RuneExecutionContext.hostUptime
            if remaining > 0 { wake.wait(timeout: min(remaining, 0.002)) }
            drain()
            ready = check()
            try paint()
            if !ready && check() {
                // Polling made the predicate true. Paint any updates it enqueued.
                drain()
                try paint()
                ready = true
            }
        } while !ready && RuneExecutionContext.hostUptime < deadline
        return SettleOutcome(ready: ready, timedOut: !ready, waitMs: (RuneExecutionContext.hostUptime - start) * 1000)
    }

    public struct Output: Sendable {
        public var finalFrame: Frame
        public var treeJSON: Data
        public var frameCount: Int = 0
        public var marks: [String: Double] = [:]
        public var windowKeys: [String] = []
        public var tracePath: String? = nil
        public var videoPath: String? = nil
        public var chromeOverlaps: [String] = []
        public var treeAtPaths: [String] = []
        public var frameCpuP99Ms: Double = 0.0
        public var framesOverBudget: Int = 0
        public var settleOutcome: SettleOutcome? = nil
    }

    /// The longest moment a script may name: a day (`tooling/script.rs::MAX_SCRIPT_SECS`).
    public static let maxScriptSeconds: Double = 86_400.0
    /// The longest a gesture (`drag`, `scroll`, `resize`) may be eased over (`MAX_GESTURE_SECS`).
    public static let maxGestureSeconds: Double = 600.0
    /// The most steps an eased gesture may expand into (`MAX_GESTURE_STEPS`).
    public static let maxGestureSteps: Int = 72_000

    /// Reads and parses a `--window-script` JSON file (`tooling.rs::read_window_script`).
    public static func readWindowScript(from path: String) throws -> [ScriptStep] {
        if let cached = StartupScope.current?.windowScript, TextUTF8Key.equalBytes(cached.source, path) {
            return cached.steps
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try parseScript(jsonData: data)
    }

    /// Converts a floating-point duration in seconds into a clock-safe bounded duration,
    /// rejecting NaN, infinity, negative values, and values that would overflow a `UInt64`
    /// nanosecond clock (`Duration::try_from_secs_f64` equivalent).
    public static func boundedDurationSeconds(_ seconds: Double) -> Double? {
        let maxClockSeconds = Double(UInt64.max / 1_000_000_000)
        guard seconds.isFinite, seconds >= 0.0, seconds <= maxClockSeconds else {
            return nil
        }
        return seconds
    }

    /// Computes `startNs + secs` with overflow checking (`tooling/script.rs::wait_until`).
    public static func waitUntil(startNs: UInt64, seconds: Double) throws -> UInt64 {
        let clamped = seconds.isFinite ? max(0.0, seconds) : Double.nan
        guard let valid = boundedDurationSeconds(clamped) else {
            throw ToolingError.invalidArgument("wait_s \(seconds) s is beyond what this clock can wait")
        }
        let deltaNs = UInt64((valid * 1_000_000_000.0).rounded(.towardZero))
        let (deadline, overflow) = startNs.addingReportingOverflow(deltaNs)
        guard !overflow else {
            throw ToolingError.invalidArgument("wait_s \(seconds) s is beyond what this clock can wait")
        }
        return deadline
    }

    /// Runs `spec` deterministically under `args`, writing `--snap`, `--tree`, `--frames`, and `--strip` files if specified.
    @discardableResult
    public static func run<State>(
        _ spec: AppSpec<State>,
        args: ToolingArgs,
        chrome: Chrome = .default,
        windowKey: String = "main",
        availableWindows: [String] = ["main"],
        shortcutRegistry: ShortcutRegistry? = nil
    ) throws -> Output {
        if RuneMultiWindow.openedScope == nil {
            return try RuneMultiWindow.withOpenedScope {
                try run(spec, args: args, chrome: chrome, windowKey: windowKey, availableWindows: availableWindows, shortcutRegistry: shortcutRegistry)
            }
        }
        let hostPeers = try availableWindows.count == 1 &&
            HeadlessWindows.wantsPool(args, staticKeys: [windowKey])
        if args.inspectSocket != nil || args.desktopPath != nil || hostPeers {
            var window = AppWindowSpec(key: windowKey, app: spec)
            window.chrome = chrome
            window.configureRuntime = { value in
                if let rt = value as? Runtime<State>, let shortcutRegistry { rt.shortcutRegistry = shortcutRegistry }
            }
            if args.desktopPath != nil {
                return try RuneMultiWindow.runHeadless([window.boxed()], args: args)
            }
            return try HeadlessWindows.runPool([window.boxed()], args: args) {
                ToolingError.unknownWindow(name: args.windowName ?? "", available: availableWindows)
            }
        }
        return try runWithHooks(
            spec: spec,
            args: args,
            chrome: chrome,
            windowKey: windowKey,
            availableWindows: availableWindows,
            shortcutRegistry: shortcutRegistry
        )
    }

    internal static func runHostedWindowSpec<State>(
        _ spec: AppSpec<State>,
        args: ToolingArgs,
        chrome: Chrome = .default,
        customTitlebar: Titlebar? = nil,
        windowKey: String = "main",
        availableWindows: [String] = ["main"],
        onReady: ((WindowHandle) -> Void)? = nil,
        playgroundHost: PlaygroundHost<State>? = nil,
        compositor: AnyCompositor<State>? = nil,
        appShared: AppShared<State>? = nil,
        windowOptions: WindowOptions? = nil,
        menuItems: [NativeMenuItem<State>] = [],
        fitContentHeight: Bool = false,
        webDocument: Bool = false,
        settleReady: (() -> Bool)? = nil,
        settleTimeoutSeconds: Double = 2.0,
        onPower: ((inout State, PowerEvent, inout Tx) -> Void)? = nil,
        onCloseRequest: ((inout State, inout Tx) -> CloseResponse)? = nil,
        onQuitRequest: ((inout State, inout Tx) -> QuitResponse)? = nil,
        onQuitRequestWithReason: ((inout State, QuitReason, inout Tx) -> QuitResponse)? = nil,
        onQuitCleanup: QuitCleanupHook<State>? = nil,
        keepVisibleDuringQuitCleanup: Bool = false,
        onOpenFiles: ((inout State, [URL], inout Tx) -> Void)? = nil,
        onQuit: ((inout State, inout Tx) -> Void)? = nil,
        onReopen: ((inout State, Bool, inout Tx) -> Bool)? = nil,
        onOpenUrl: ((inout State, String, inout Tx) -> Void)? = nil,
        onClipboardChange: ((inout State, inout Tx) -> Void)? = nil,
        onFrameLanded: ((inout State, FrameLanded, inout Tx) -> Void)? = nil,
        serviceHandlers: ServiceHandlers<State> = .init(),
        shortcutRegistry: ShortcutRegistry? = nil,
        extraConfigure: ((Runtime<State>, Waker) -> Void)? = nil
    ) throws -> Output {
        try runWithHooks(
            spec: spec,
            args: args,
            chrome: chrome,
            customTitlebar: customTitlebar,
            windowKey: windowKey,
            availableWindows: availableWindows,
            onReady: onReady,
            playgroundHost: playgroundHost,
            compositor: compositor,
            appShared: appShared,
            windowOptions: windowOptions,
            menuItems: menuItems,
            fitContentHeight: fitContentHeight,
            webDocument: webDocument,
            settleReady: settleReady,
            settleTimeoutSeconds: settleTimeoutSeconds,
            onPower: onPower,
            onCloseRequest: onCloseRequest,
            onQuitRequest: onQuitRequest,
            onQuitRequestWithReason: onQuitRequestWithReason,
            onQuitCleanup: onQuitCleanup,
            keepVisibleDuringQuitCleanup: keepVisibleDuringQuitCleanup,
            onOpenFiles: onOpenFiles,
            shortcutRegistry: shortcutRegistry,
            extraConfigure: { runtime, waker in
                runtime.fitHeight = fitContentHeight
                runtime.fitWindowState.anchor = windowOptions?.resizeAnchor ?? .topLeft
                runtime.windowResting = true
                runtime.onQuit = onQuit
                runtime.onReopen = onReopen
                runtime.onOpenUrl = onOpenUrl
                runtime.onClipboardChange = onClipboardChange
                runtime.onFrameLanded = onFrameLanded
                runtime.serviceHandlers = serviceHandlers
                extraConfigure?(runtime, waker)
            }
        )
    }

    /// Runs `app` deterministically under `args` (including `compositor`, `setup`, `poll`, `AppHandle` updates, and frame reports).
    @discardableResult
    public static func run<State>(_ app: App<State>, args: ToolingArgs, shortcutRegistry: ShortcutRegistry? = nil) throws -> Output {
        #if canImport(Metal)
        // `App.withGpu` also applies to headless runs (`WindowPool::take_initial_gpu`, `e698c68d8`).
        if let gpu = app.externalGpuValue, HeadlessExternalGpu.current !== gpu {
            return try HeadlessExternalGpu.$current.withValue(gpu) { try run(app, args: args, shortcutRegistry: shortcutRegistry) }
        }
        #endif
        if RuneMultiWindow.openedScope == nil {
            return try RuneMultiWindow.withOpenedScope { try runInOpenedScope(app, args: args, shortcutRegistry: shortcutRegistry) }
        }
        return try runInOpenedScope(app, args: args, shortcutRegistry: shortcutRegistry)
    }

    /// The body of `run(_:args:shortcutRegistry:)`, kept out of line so the scope-installing
    /// re-entry above stays a thin frame: this body's debug frame is ~40 KB, and the headless
    /// layout + text stack under it runs on 512 KB swift-testing cooperative threads.
    @inline(never)
    private static func runInOpenedScope<State>(_ app: App<State>, args: ToolingArgs, shortcutRegistry: ShortcutRegistry?) throws -> Output {
        // The caller already parsed the main app's arguments (App::run_start
        // consumes argv). A pool must not reinterpret them as window-local
        // overrides and discard the requested scene, size or script.
        var app = app
        app.runOptions.arguments = nil
        var effectiveArgs = args
        if app.gpuBackendPreference == .software && !args.requireGPU {
            effectiveArgs.forceCPU = true
        }
        // `d4cf8549d`: windows opened with `openWindow` never leak across runs, and `--window KEY`
        // naming one (or a script switching windows) runs the multi-window headless pool.
        let openedGuard = HeadlessOpenedGuard()
        defer { withExtendedLifetime(openedGuard) {} }
        if let routed = try HeadlessWindows.routeApp(app, args: effectiveArgs) {
            return routed
        }
        if !app.childWindows.isEmpty || effectiveArgs.desktopPath != nil || app.hasPendingHeadlessOverlays {
            var rootApp = app
            rootApp.childWindows = []
            var rootSpec = AppWindowSpec.fromApp("main", rootApp)
            rootSpec.childWindows = app.childWindows
            return try RuneMultiWindow.runHeadless([rootSpec.boxed()], args: effectiveArgs, options: app.runOptions)
        }
        let prepared = try prepareApp(app, args: effectiveArgs, shortcutRegistry: shortcutRegistry)
        return try runPrepared(prepared)
    }

    /// Both pull-based stepping and CLI capture use the same setup, hooks, and renderer selection.
    @inline(never)
    static func prepareApp<State>(
        _ app: App<State>, args: ToolingArgs, shortcutRegistry: ShortcutRegistry? = nil,
        publishRun: Bool = true, renderer: OffscreenGPURenderer? = nil, settleTimeoutSeconds: Double = 2
    ) throws -> HeadlessPrepareResult<State> {
        let reports = FrameReports.forApp(app, windowKey: "main", drawnInterval: 0)
        return try prepareHeadlessRun(
            spec: app.intoSpec(),
            args: args,
            chrome: app.chromeStyle,
            customTitlebar: app.customTitlebar,
            windowKey: "main",
            availableWindows: ["main"],
            onReady: app.onReadyHook,
            playgroundHost: app.playgroundHost,
            compositor: app.compositorValue,
            reports: reports,
            appShared: app.sharedHandle.shared,
            windowOptions: app.windowOptionsValue,
            menuItems: app.menuItems,
            fitContentHeight: app.isFitContentHeight,
            webDocument: app.isWebDocument,
            settleReady: app.settleReadyHook,
            settleTimeoutSeconds: settleTimeoutSeconds,
            onPower: app.onPowerHook,
            onCloseRequest: app.onCloseRequestHook,
            onQuitRequest: app.onQuitRequestWithReasonHook ?? app.onQuitRequestHook.map { hook in
                { state, _, tx in hook(&state, &tx) }
            },
            onQuitCleanup: app.onQuitCleanupHook,
            keepVisibleDuringQuitCleanup: app.keepVisibleDuringQuitCleanupEnabled,
            onOpenFiles: app.onOpenFilesHook,
            shortcutRegistry: shortcutRegistry,
            standardError: .standardError,
            publishRun: publishRun,
            renderer: renderer,
            extraConfigure: { runtime, _ in
                runtime.fontSmoothing = app.fontSmoothingMode
                runtime.setTestIdAttribute(app.testIdAttributeName)
                runtime.textDisplayPolicy = app.textDisplayPolicyValue
                if let info = app.displayRenderingInfoValue {
                    _ = runtime.setDisplayRenderingInfo(info)
                }
                runtime.onKeyCapture = app.onKeyCaptureHook
                runtime.onKeyUpCapture = app.onKeyUpCaptureHook
                runtime.installPointerMap(app.pointerMapHook)
                runtime.installPopupMenus(from: app)
                runtime.onFocus = app.onFocusHook
                runtime.onModifiers = app.onModifiersHook
                runtime.onVisibility = app.onVisibilityHook
                runtime.onNetworkChange = app.onNetworkChangeHook
                runtime.setOnClockChange(app.onClockChangeHook)
                runtime.onURLChange = app.onURLChangeHook
                runtime.webPage.confirmLeave = app.confirmLeaveEnabled
                runtime.onBackGesture = app.onBackGestureHook
                runtime.onMagicTap = app.onMagicTapHook
                runtime.onIme = app.onImeHook
                runtime.onClose = app.onCloseHook
                runtime.onQuit = app.onQuitHook
                runtime.turnScope = app.turnScopeHook
                runtime.turnHooks = app.turnHooks
                runtime.setSharedWindowSettings(app)
                runtime.onReopen = app.onReopenHook
                runtime.onShare = app.onShareHook
                runtime.onOpenUrl = app.onOpenUrlHook
                runtime.onClipboardChange = app.onClipboardChangeHook
                runtime.onFrameLanded = app.onFrameLandedHook
                runtime.serviceHandlers = app.serviceHandlers
                runtime.tabVisitsControls = app.tabVisitsControlsEnabled
                runtime.fitHeight = app.isFitContentHeight
                runtime.fitWindowState.anchor = app.windowOptionsValue.resizeAnchor
                runtime.windowResting = true
                AppRuntimeConfigurer.configureShortcuts(
                    runtime: runtime,
                    entries: app.globalShortcuts,
                    allowUnmodified: app.allowUnmodifiedShortcutsEnabled,
                    sharedHandle: app.sharedHandle
                )
                if let pg = app.playgroundHost {
                    let spec = app.intoSpec()
                    pg.bindScenes(spec.sceneRegistry, view: app.view)
                    runtime.playgroundHost = pg
                }
            }
        )
    }

    internal static func registerFonts(_ fonts: [Data]) {
        #if canImport(CoreText) && canImport(CoreGraphics)
        var changed = false
        for raw in fonts {
            guard let data = decodeIfWOFF2(raw),
                  let provider = CGDataProvider(data: data as CFData),
                  let cgFont = CGFont(provider) else { continue }
            if CTFontManagerRegisterGraphicsFont(cgFont, nil) { changed = true }
        }
        if changed { FontFamiliesRegistry.bumpEpoch() }
        #elseif canImport(CRuneDesktopText)
        DesktopAppFonts.shared.register(fonts)
        #endif
    }

    typealias CapturedHeadlessFrame = (refScene: RefScene?, renderFrame: RenderFrame?, surfaces: [RefSurfaceDraw])

    enum HeadlessPrepareResult<State> {
        case early(Output)
        case prepared(HeadlessRunPrepared<State>)
    }

    final class HeadlessRunPrepared<State> {
        let spec: AppSpec<State>
        let args: ToolingArgs
        let chrome: Chrome
        let customTitlebar: Titlebar?
        let windowKey: String
        let onReady: ((WindowHandle) -> Void)?
        let playgroundHost: PlaygroundHost<State>?
        let compositor: AnyCompositor<State>?
        let reports: FrameReports<State>?
        let appShared: AppShared<State>?
        let windowOptions: WindowOptions?
        var transparent = false
        let settleReady: (() -> Bool)?
        let settleTimeoutSeconds: Double
        let onPower: ((inout State, PowerEvent, inout Tx) -> Void)?
        let onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?
        let quitWindow: HeadlessQuitWindow
        let onOpenFiles: ((inout State, [URL], inout Tx) -> Void)?
        let standardError: FileHandle

        let steps: [ScriptStep]
        let desktop: VirtualDesktop
        var placement = HeadlessPlacement()
        let initialPublishedRun: HeadlessRun
        let wakeSignal: HeadlessWakeSignal
        var vp: Vec2
        var capturePlan: ResolvedPlaygroundPlan?
        let isDark: Bool
        let runtime: Runtime<State>
        let shortcutGuard: ShortcutGuard?
        let limits: ((Float, Float), (Float, Float)?)
        var surfaceW: Int
        var surfaceH: Int
        private(set) var gpu: OffscreenGPURenderer?
        var deferredGPU = false
        let cpuBoot: CpuBootCapture?
        let devKey: DeviceKey
        var lastCompositedTime: Double?
        let timeline: HeadlessTimeline
        var startup = HeadlessFirstPixels()

        init(
            spec: AppSpec<State>,
            args: ToolingArgs,
            chrome: Chrome,
            customTitlebar: Titlebar?,
            windowKey: String,
            onReady: ((WindowHandle) -> Void)?,
            playgroundHost: PlaygroundHost<State>?,
            compositor: AnyCompositor<State>?,
            reports: FrameReports<State>?,
            appShared: AppShared<State>?,
            windowOptions: WindowOptions?,
            settleReady: (() -> Bool)?,
            settleTimeoutSeconds: Double,
            onPower: ((inout State, PowerEvent, inout Tx) -> Void)?,
            onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?,
            quitWindow: HeadlessQuitWindow,
            onOpenFiles: ((inout State, [URL], inout Tx) -> Void)?,
            standardError: FileHandle,
            steps: [ScriptStep],
            desktop: VirtualDesktop,
            initialPublishedRun: HeadlessRun,
            wakeSignal: HeadlessWakeSignal,
            vp: Vec2,
            isDark: Bool,
            runtime: Runtime<State>,
            shortcutGuard: ShortcutGuard?,
            limits: ((Float, Float), (Float, Float)?),
            surfaceW: Int,
            surfaceH: Int,
            gpu: OffscreenGPURenderer?,
            cpuBoot: CpuBootCapture?,
            devKey: DeviceKey,
            timeline: HeadlessTimeline
        ) {
            self.spec = spec
            self.args = args
            self.chrome = chrome
            self.customTitlebar = customTitlebar
            self.windowKey = windowKey
            self.onReady = onReady
            self.playgroundHost = playgroundHost
            self.compositor = compositor
            self.reports = reports
            self.appShared = appShared
            self.windowOptions = windowOptions
            self.settleReady = settleReady
            self.settleTimeoutSeconds = settleTimeoutSeconds
            self.onPower = onPower
            self.onCloseRequest = onCloseRequest
            self.quitWindow = quitWindow
            self.onOpenFiles = onOpenFiles
            self.standardError = standardError
            self.steps = steps
            self.desktop = desktop
            self.initialPublishedRun = initialPublishedRun
            self.wakeSignal = wakeSignal
            self.vp = vp
            self.isDark = isDark
            self.runtime = runtime
            self.shortcutGuard = shortcutGuard
            self.limits = limits
            self.surfaceW = surfaceW
            self.surfaceH = surfaceH
            self.gpu = gpu
            self.cpuBoot = cpuBoot
            self.devKey = devKey
            self.lastCompositedTime = nil
            self.timeline = timeline
            runtime.setCaptureHosted(true)
        }

        func close() {
            runtime.interactionFlush()
            runtime.closeFrameCaptureHost()
            runtime.cancelAfterPresented()
            shortcutGuard?.close()
            if let appShared {
                AppMenuBridge.markRunning(appShared, running: false, headless: false)
            }
        }

        func drainSharedUpdates(at now: Double) {
            shortcutGuard?.drain()
            if let appShared {
                let drained = if let shortcutGuard {
                    shortcutGuard.withReceiving {
                        appShared.applyStateUpdates(to: runtime, at: now)
                    }
                } else {
                    appShared.applyStateUpdates(to: runtime, at: now)
                }
                if let place = drained.place { placement.pending = place }
            }
        }

        func applyPlacement(at time: Double) {
            placement.apply(runtime, desktop: desktop, latest: appShared?.takePlace(), at: time)
        }

        /// Re-evaluate at the same virtual time. Wall time only limits the readiness wait.
        func settle(
            _ frame: inout CapturedHeadlessFrame, at now: Double, maxPasses: Int, waitReady: Bool = true
        ) throws -> (passes: Int, outcome: SettleOutcome?) {
            var passes = 0
            func settleLayout() throws {
                for _ in 0..<maxPasses {
                    guard runtime.layoutSettlePending else { break }
                    frame = try captureFrame(at: now)
                    passes += 1
                }
            }
            try settleLayout()
            guard waitReady, let settleReady else { return (passes, nil) }
            let outcome = try HeadlessRunner.waitUntilReady(
                settleReady, timeout: settleTimeoutSeconds, wake: wakeSignal,
                drain: { self.drainSharedUpdates(at: now) }
            ) {
                frame = try captureFrame(at: now)
                try settleLayout()
            }
            return (passes, outcome)
        }

        @inline(never)
        func captureFrame(at now: Double) throws -> CapturedHeadlessFrame {
            if !runtime.transparent() && (transparent || windowOptions?.transparent == true) {
                runtime.clearColor = .transparent
            }
            if deferredGPU && runtime.hasPendingFrameCaptures {
                gpu = try HeadlessGPUSelection.select(args)
                deferredGPU = false
            }
            if let gpu {
                return (nil, try gpu.frame(runtime, at: now), [])
            }
            let scene = runtime.referenceCaptureFrame(at: now)
            // A capture may have been requested during this very update.
            // Paint the mounted layout without running poll or input twice.
            if deferredGPU && runtime.hasPendingFrameCaptures {
                gpu = try HeadlessGPUSelection.select(args)
                deferredGPU = false
                if let frame = try gpu?.repaint(runtime) { return (nil, frame, []) }
            }
            if deferredGPU && !args.returnsFinalImage { return (scene, nil, []) }
            let surfaces = try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend)
            return (scene, nil, surfaces)
        }

        func renderCaptured(_ cap: CapturedHeadlessFrame) throws -> Frame {
            if let gpu, let rf = cap.renderFrame {
                return try gpu.renderOffscreen(rf)
            }
            guard let scene = cap.refScene else { throw OffscreenRenderError.capture("Missing captured Rune scene") }
            return try RuneRef.render(scene, surfaces: cap.surfaces)
        }

        @inline(never)
        func renderAndReport(_ cap: CapturedHeadlessFrame, at now: Double, reportEncoded: Bool = true,
                             attempt: FrameRedraw<State>? = nil, final: Bool = false) throws -> Frame {
            let commitsBefore = attempt?.commitsBefore ?? runtime.viewCommitCount
            let encodeStart = RuneExecutionContext.hostUptime
            let updateMs = max(0, encodeStart - (attempt?.start ?? encodeStart)) * 1000
            if deferredGPU && !runtime.hasPendingFrameCaptures {
                if reportEncoded {
                    attempt?.finish(runtime, renderer: nil)
                    report(cap, at: now, drawCount: 0, commitsBefore: commitsBefore, updateMs: updateMs)
                }
                // Direct Swift runs can also return a preview of a tree.
                // Render it once, only when returning to the caller.
                if final && args.returnsFinalImage { return try renderCaptured(cap) }
                return Frame(width: 0, height: 0, rgba: [])
            }
            let (outFrame, drawCount) = try FrameStageEmitter.withStage(.encode) {
                try draw(cap, at: now, updateMs: updateMs)
            }
            runtime.answerRenderedCaptures(outFrame)
            if reportEncoded {
                let stamp = RuneExecutionContext.hostUptime
                attempt?.finish(runtime, renderer: gpu)
                report(cap, at: now, drawCount: drawCount, commitsBefore: commitsBefore,
                       updateMs: updateMs, encodeMs: max(0, stamp - encodeStart) * 1000, stamp: stamp)
            }
            return outFrame
        }

        @inline(never)
        func draw(
            _ cap: CapturedHeadlessFrame, at now: Double, updateMs: Double = 0,
            cpuRender: ((RefScene, [RefSurfaceDraw]) throws -> Frame)? = nil
        ) throws -> (Frame, Int) {
            func render() throws -> Frame {
                if let cpuRender, let scene = cap.refScene {
                    return try cpuRender(scene, cap.surfaces)
                }
                return try renderCaptured(cap)
            }
            var rendered: Frame? = nil
            var drawCount = 0
            let dt = Float(max(0, now - (lastCompositedTime ?? now)))
            lastCompositedTime = now
            if let comp = compositor, let gpu, let frame = cap.renderFrame {
                (rendered, drawCount) = try gpu.renderOffscreen(frame, compositor: comp, runtime: runtime,
                                                               at: now, dt: dt)
            } else if let comp = compositor {
                #if canImport(Metal)
                let compFrame = CompositorFrame<State>(
                    deviceKey: devKey,
                    pixelSize: (surfaceW, surfaceH),
                    dt: dt,
                    updateMilliseconds: updateMs,
                    srgbBlend: runtime.srgbBlend,
                    runtime: runtime,
                    device: gpu?.metal.device,
                    commandQueue: gpu?.metal.commandQueue,
                    pixelFormat: runtime.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb,
                    renderer: gpu?.metal,
                    drawUI: {
                        drawCount += 1
                        rendered = try? render()
                    }
                )
                #else
                let compFrame = CompositorFrame<State>(
                    deviceKey: devKey,
                    pixelSize: (surfaceW, surfaceH),
                    dt: dt,
                    updateMilliseconds: updateMs,
                    srgbBlend: runtime.srgbBlend,
                    runtime: runtime,
                    drawUI: {
                        drawCount += 1
                        rendered = try? render()
                    }
                )
                #endif
                comp.render(frame: compFrame)
                defer { compFrame.endFrame() }
                if !comp.drawsOwnContent && compFrame.uiDrawCount == 0 {
                    compFrame.drawUI()
                }
            }
            let outFrame = try rendered ?? {
                drawCount = 1
                return try render()
            }()
            return (outFrame, drawCount)
        }

        func report(
            _ cap: CapturedHeadlessFrame, at now: Double, drawCount: Int, commitsBefore: Int,
            updateMs: Double = 0, encodeMs: Double = 0, stamp: Double = RuneExecutionContext.hostUptime
        ) {
            runtime.submittedWithoutClock()
            if let reports {
                let primCount = cap.renderFrame?.instances.count ?? cap.refScene?.primitives.count ?? 0
                let glyphCount: Int
                if let rf = cap.renderFrame {
                    glyphCount = rf.instances.count(where: { $0.params.y == KIND_GLYPH })
                } else if let rs = cap.refScene {
                    glyphCount = rs.primitives.count(where: { $0.kind == .glyph })
                } else {
                    glyphCount = 0
                }
                let encoded = FrameEncoded(
                    outcome: .drawn,
                    frameMs: updateMs + encodeMs,
                    updateMs: updateMs,
                    encodeMs: encodeMs,
                    committed: runtime.viewCommitCount != commitsBefore,
                    primitives: primCount,
                    glyphs: glyphCount,
                    animating: runtime.isAnimating,
                    compositorAnimating: compositor?.isAnimating ?? false,
                    drawCount: drawCount,
                    compositorSummary: compositor?.summary(),
                    at: stamp,
                    window: reports.windowKey ?? windowKey,
                    started: stamp - (updateMs + encodeMs) / 1000,
                    refreshHz: args.fps
                )
                reports.record(encoded)
                runtime.updateIf(at: now) { s, tx in
                    reports.flush(state: &s, tx: &tx, at: now, force: true)
                }
                reports.inspect(runtime)
            }
        }
    }

    internal static func runWithHooks<State>(
        spec: AppSpec<State>,
        args: ToolingArgs,
        chrome: Chrome = .default,
        customTitlebar: Titlebar? = nil,
        windowKey: String = "main",
        availableWindows: [String] = ["main"],
        onReady: ((WindowHandle) -> Void)? = nil,
        playgroundHost: PlaygroundHost<State>? = nil,
        compositor: AnyCompositor<State>? = nil,
        reports: FrameReports<State>? = nil,
        appShared: AppShared<State>? = nil,
        windowOptions: WindowOptions? = nil,
        menuItems: [NativeMenuItem<State>] = [],
        fitContentHeight: Bool = false,
        webDocument: Bool = false,
        settleReady: (() -> Bool)? = nil,
        settleTimeoutSeconds: Double = 2.0,
        onPower: ((inout State, PowerEvent, inout Tx) -> Void)? = nil,
        onCloseRequest: ((inout State, inout Tx) -> CloseResponse)? = nil,
        onQuitRequest: ((inout State, inout Tx) -> QuitResponse)? = nil,
        onQuitRequestWithReason: ((inout State, QuitReason, inout Tx) -> QuitResponse)? = nil,
        onQuitCleanup: QuitCleanupHook<State>? = nil,
        keepVisibleDuringQuitCleanup: Bool = false,
        onOpenFiles: ((inout State, [URL], inout Tx) -> Void)? = nil,
        shortcutRegistry: ShortcutRegistry? = nil,
        standardError: FileHandle = .standardError,
        extraConfigure: ((Runtime<State>, Waker) -> Void)? = nil
    ) throws -> Output {
        let effectiveOnQuitRequest: ((inout State, QuitReason, inout Tx) -> QuitResponse)? =
            onQuitRequestWithReason ?? onQuitRequest.map { hook in
                { state, _, tx in hook(&state, &tx) }
            }
        let prepared = try prepareHeadlessRun(
            spec: spec,
            args: args,
            chrome: chrome,
            customTitlebar: customTitlebar,
            windowKey: windowKey,
            availableWindows: availableWindows,
            onReady: onReady,
            playgroundHost: playgroundHost,
            compositor: compositor,
            reports: reports,
            appShared: appShared,
            windowOptions: windowOptions,
            menuItems: menuItems,
            fitContentHeight: fitContentHeight,
            webDocument: webDocument,
            settleReady: settleReady,
            settleTimeoutSeconds: settleTimeoutSeconds,
            onPower: onPower,
            onCloseRequest: onCloseRequest,
            onQuitRequest: effectiveOnQuitRequest,
            onQuitCleanup: onQuitCleanup,
            keepVisibleDuringQuitCleanup: keepVisibleDuringQuitCleanup,
            onOpenFiles: onOpenFiles,
            shortcutRegistry: shortcutRegistry,
            standardError: standardError,
            extraConfigure: extraConfigure
        )
        return try runPrepared(prepared)
    }

    private static func runPrepared<State>(_ prepared: HeadlessPrepareResult<State>) throws -> Output {
        switch prepared {
        case .early(let out):
            return out
        case .prepared(let ctx):
            // Deferred actions (paste replies, dialogs, touch holds) run on
            // a later turn but still have no physical arrival timestamp.
            return try InputTime.withVirtualInput(true) {
                defer { ctx.close() }
                if let plan = ctx.capturePlan { return try executePlan(plan, ctx) }
                try attachPlaygroundIfNeeded(ctx)
                if let path = ctx.args.snapOnPatch { return try runHotSnapshots(ctx, path: path) }
                return try executePreparedHeadlessRun(ctx)
            }
        }
    }

    @inline(never)
    private static func prepareHeadlessRun<State>(
        spec: AppSpec<State>,
        args: ToolingArgs,
        chrome: Chrome,
        customTitlebar: Titlebar?,
        windowKey: String,
        availableWindows: [String],
        onReady: ((WindowHandle) -> Void)?,
        playgroundHost: PlaygroundHost<State>?,
        compositor: AnyCompositor<State>?,
        reports: FrameReports<State>?,
        appShared: AppShared<State>?,
        windowOptions: WindowOptions?,
        menuItems: [NativeMenuItem<State>],
        fitContentHeight: Bool,
        webDocument: Bool,
        settleReady: (() -> Bool)?,
        settleTimeoutSeconds: Double,
        onPower: ((inout State, PowerEvent, inout Tx) -> Void)?,
        onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?,
        onQuitRequest: ((inout State, QuitReason, inout Tx) -> QuitResponse)?,
        onQuitCleanup: QuitCleanupHook<State>?,
        keepVisibleDuringQuitCleanup: Bool,
        onOpenFiles: ((inout State, [URL], inout Tx) -> Void)?,
        shortcutRegistry: ShortcutRegistry?,
        standardError: FileHandle,
        publishRun: Bool = true,
        renderer: OffscreenGPURenderer? = nil,
        extraConfigure: ((Runtime<State>, Waker) -> Void)?
    ) throws -> HeadlessPrepareResult<State> {
        try args.checkCaptureArguments()
        if args.listStories {
            let data = try listStories(spec: spec, host: playgroundHost, to: args.listStoriesPath)
            return .early(Output(finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]), treeJSON: data))
        }
        let plan = try args.planPath.map { try PlaygroundCapturePlan(path: $0) }
        if plan != nil && playgroundHost?.isEnabled != true {
            throw ToolingError.invalidArgument("--plan requires an enabled App.playground")
        }
        if args.listWindows {
            for key in availableWindows {
                print(key)
            }
            return .early(Output(
                finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]),
                treeJSON: Data("{}".utf8),
                windowKeys: availableWindows
            ))
        }
        if let requestedWindow = args.windowName,
           !availableWindows.contains(where: { TextUTF8Key.equalBytes($0, requestedWindow) }) {
            throw ToolingError.unknownWindow(name: requestedWindow, available: availableWindows)
        }
        if args.htmlPath == nil && !args.listScenes { Self.waitForProfiler() }
        if args.listScenes {
            let names = spec.sceneRegistry.names
            let data = try JSONSerialization.data(withJSONObject: names, options: .withoutEscapingSlashes)
            if args.json {
                RuneStandardIO.output(String(decoding: data, as: UTF8.self) + "\n")
            } else {
                for name in names { print(name) }
            }
            return .early(Output(finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]), treeJSON: data))
        }
        if args.sceneName != nil && args.htmlPath == nil {
            let names = spec.sceneRegistry.names
            try RuneStartup.validateScene(args, names: names)
        }
        if let htmlPath = args.htmlPath {
            registerFonts(spec.fonts)
            let vp = args.stageSize ?? args.viewportOverride ?? spec.size
            try HeadlessStepperConfig.checkSize(vp, scale: args.pixelScale)
            let export = try ToolingHTML.exportToFile(
                spec: spec,
                outputPath: htmlPath,
                widths: args.htmlWidths,
                height: vp.y,
                scale: args.pixelScale,
                dark: args.darkOverride ?? spec.dark ?? true,
                fitHeight: fitContentHeight,
                document: webDocument,
                templatePath: args.htmlTemplatePath,
                sceneName: args.sceneName,
                playgroundHost: playgroundHost,
                tooling: args,
                windowKey: windowKey,
                configure: extraConfigure
            )
            standardError.write(Data("rune: wrote \(htmlPath) (\(export.elementCount) elements, widths \(export.widths))\n".utf8))
            let w = max(1, Int((vp.x * args.pixelScale).rounded()))
            let h = max(1, Int((vp.y * args.pixelScale).rounded()))
            return .early(Output(
                finalFrame: Frame(width: w, height: h, rgba: [UInt8](repeating: 0, count: w * h * 4)),
                treeJSON: Data("{}".utf8),
                windowKeys: availableWindows
            ))
        }

        registerFonts(spec.fonts)

        var startup = HeadlessFirstPixels()
        // Load script steps upfront so `HeadlessRun.current` is populated before `spec.makeState()`.
        try args.validateVideoOutput()
        let (steps, desktop) = try HeadlessWindows.scriptAndDesktop(args)

        let timeline = try HeadlessTimeline.forRunner(args, steps: steps)
        let initialPublishedRun = timeline.report(args, steps: steps, scale: args.pixelScale,
                                                  size: args.viewportOverride ?? spec.size)
        if publishRun { HeadlessRun.publish(initialPublishedRun) }

        var initTx = Tx()
        // `App::into_parts` (`da870c76f`): `sceneHover`/`sceneFocus` recorded by the scene or the
        // initial state apply after the first layout.
        let (initialState, sceneSetup, sceneWindows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) {
                var s = spec.makeState()
                if let sceneName = args.sceneName, let applyScene = spec.sceneRegistry[sceneName] {
                    applyScene(&s, &initTx)
                }
                return s
            }
        }

        startup.stateReady()
        let wakeSignal = HeadlessWakeSignal()
        let waker = Waker { wakeSignal.notify() }
        var vp = args.viewportOverride ?? spec.size
        let isDark = args.darkOverride ?? (plan == nil ? spec.dark ?? true : true)
        let runtime = Runtime<State>(
            state: initialState,
            viewport: vp,
            pixelScale: args.pixelScale,
            systemDark: isDark,
            reducedMotion: args.reducedMotion,
            waker: waker,
            onKey: spec.onKey,
            view: spec.view
        )
        runtime.seedWindowAppearance(spec.colorScheme, override: args.darkOverride)
        runtime.setHeadlessChrome(chrome, titlebar: customTitlebar,
                                  borderless: windowOptions?.borderless == true || chrome.borderless)
        runtime.setWindowKey(windowKey)
        runtime.windowTitle = spec.title
        runtime.srgbBlend = spec.srgbBlend
        runtime.configureFamilyFeatures(spec.familyFeatureDefaults)
        runtime.registeredScenes = spec.sceneRegistry
        runtime.setMaxNativeMaterials(spec.maxNativeMaterials)
        runtime.gpuLossPolicy = spec.gpuLossPolicy
        if let strictKeys = spec.strictKeys { runtime.setStrictKeys(strictKeys) }
        runtime.poll = spec.poll
        runtime.setOnClockChange(spec.onClockChange)
        runtime.prepareForHeadlessFrames()
        runtime.turnHooks = spec.turnHooks
        runtime.onAppFileDrop = spec.onFileDrop
        runtime.onFileDrop = spec.onFileDropPhase
        runtime.shortcutRegistry = shortcutRegistry
        // The capture presets (`RUNE_CONTRAST`, `RUNE_INCREASE_CONTRAST`), never the machine's own
        // settings, so a headless snap shows an app in a contrast theme or under Increase Contrast (#981).
        runtime.applyCapturePresets()
        if args.tracePath != nil {
            runtime.traceChannels = [:]
        }
        if args.treePath != nil { runtime.enableKeyWarnings() }
        runtime.sharedWindowOwner = appShared
        runtime.applyTx(initTx, at: 0.0, markDirtyIfNotLiveOnly: false)
        extraConfigure?(runtime, waker)
        args.initialPreferences.apply(to: runtime)
        if let mode = args.fontSmoothing {
            runtime.fontSmoothing = mode
        }
        let overriddenPolicy = args.applyingTextDisplayOverrides(to: runtime.textDisplayPolicy)
        if overriddenPolicy != runtime.textDisplayPolicy {
            runtime.textDisplayPolicy = overriddenPolicy
        }
        var shortcutGuard: ShortcutGuard?
        if let appShared {
            AppMenuBridge.attach(menuItems, to: appShared, headless: true)
            shortcutGuard = ShortcutGuard.attach(shared: appShared, wake: waker, headless: true)
        }
        appShared?.setWaker(waker)
        runtime.mergeSceneSetup(sceneSetup)
        runtime.mergeSceneWindows(sceneWindows, owner: appShared)
        let ((), setupSceneSetup, setupWindows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) {
                runtime.runInitialSetup(spec.setupState, then: spec.setup, waker: waker)
            }
        }
        runtime.mergeSceneSetup(setupSceneSetup)
        runtime.mergeSceneWindows(setupWindows, owner: appShared)
        if runtime.hasPendingSharedWindows {
            // Pull-based steppers and direct AppSpec runs have no outer
            // window pool. Keep their peers available through withWindow.
            let lifecycle = HeadlessLifecycle(sceneOwner: appShared ?? AppShared<State>())
            runtime.headlessLifecycle = lifecycle
            lifecycle.attach(runtime, startup: [])
        }
        shortcutGuard?.drain()
        var earlyPlace: PlaceRequest?
        if let appShared {
            let drained = if let shortcutGuard {
                shortcutGuard.withReceiving {
                    appShared.applyStateUpdates(to: runtime, at: 0.0)
                }
            } else {
                appShared.applyStateUpdates(to: runtime, at: 0.0)
            }
            earlyPlace = drained.place
        }
        let minSizeLimit = windowOptions?.minSize ?? spec.minSize ?? .zero
        let limits: ((Float, Float), (Float, Float)?) = (
            (minSizeLimit.x, minSizeLimit.y),
            windowOptions?.maxSize.map { ($0.x, $0.y) }
        )
        vp = runtime.viewport
        if runtime.fitHeight {
            let fitted = WindowFrame.clampSize((vp.x, runtime.contentHeight()), min: limits.0, max: limits.1)
            runtime.setViewport(Vec2(fitted.0, fitted.1), pixelScale: args.pixelScale)
            vp = runtime.viewport
        }
        initialPublishedRun.size = vp

        let surfaceW = max(1, Int((vp.x * args.pixelScale).rounded()))
        let surfaceH = max(1, Int((vp.y * args.pixelScale).rounded()))

        do {
            let resolvedPlan = try plan.map {
                try preparePlan($0, args: args, spec: spec, host: playgroundHost, runtime: runtime)
            }
            startup.runtimeReady()
            startup.preparingGPU()
            let deferGPU = renderer == nil && args.skipsGPUUpfront(
                hasFrameSink: spec.frameSink != nil, hasGPUSink: spec.gpuFrameSink != nil,
                hasCompositor: compositor != nil
            )
            let gpu = try renderer ?? (deferGPU ? nil : HeadlessGPUSelection.select(args))
            startup.gpuReady()
            let cpuBoot = try args.cpuBootDirectory.map { directory in
                guard let gpu else { throw OffscreenRenderError.unavailable("--cpu-boot needs an offscreen GPU") }
                // Both painters must see the children of a cached layer, including on replay.
                try gpu.setLayerCacheBudget(0)
                return try CpuBootCapture(directory: directory, threads: args.cpuBootThreads, adapter: gpu.adapter,
                                          atlas: runtime.textSystem.glyphAtlas)
            }
            let devKey = gpu?.deviceKey ?? DeviceKey(rawValue: 0)

            let prepared = HeadlessRunPrepared(
                spec: spec,
                args: args,
                chrome: chrome,
                customTitlebar: customTitlebar,
                windowKey: windowKey,
                onReady: onReady,
                playgroundHost: playgroundHost,
                compositor: compositor,
                reports: reports,
                appShared: appShared,
                windowOptions: windowOptions,
                settleReady: settleReady ?? spec.settleState.map { check in { runtime.withTurnRead(check) } },
                settleTimeoutSeconds: spec.settleTimeout ?? settleTimeoutSeconds,
                onPower: onPower,
                onCloseRequest: onCloseRequest,
                quitWindow: HeadlessQuitWindow(runtime, request: onQuitRequest,
                                               cleanup: onQuitCleanup, keepVisible: keepVisibleDuringQuitCleanup),
                onOpenFiles: onOpenFiles,
                standardError: standardError,
                steps: steps,
                desktop: desktop,
                initialPublishedRun: initialPublishedRun,
                wakeSignal: wakeSignal,
                vp: vp,
                isDark: isDark,
                runtime: runtime,
                shortcutGuard: shortcutGuard,
                limits: limits,
                surfaceW: surfaceW,
                surfaceH: surfaceH,
                gpu: gpu,
                cpuBoot: cpuBoot,
                devKey: devKey,
                timeline: timeline
            )
            prepared.startup = startup
            prepared.deferredGPU = deferGPU
            prepared.capturePlan = resolvedPlan
            prepared.placement.pending = earlyPlace
            return .prepared(prepared)
        } catch {
            shortcutGuard?.close()
            if let appShared {
                AppMenuBridge.markRunning(appShared, running: false, headless: false)
            }
            throw error
        }
    }

    @inline(never)
    private static func attachPlaygroundIfNeeded<State>(_ ctx: HeadlessRunPrepared<State>) throws {
        guard ctx.args.hasPlayground else { return }
        let pg = ctx.playgroundHost ?? ctx.runtime.playgroundHost
        if pg == nil && ctx.spec.scenes.isEmpty {
            throw ToolingError.playgroundNotConfigured
        }
        if let pg, pg.stories.isEmpty && pg.liveSpec.orderedPages.isEmpty && ctx.spec.scenes.isEmpty {
            throw ToolingError.playgroundNotConfigured
        }
        let live = try PlaygroundAttach.attach(
            runtime: ctx.runtime,
            host: pg,
            registry: ctx.spec.sceneRegistry,
            makeState: ctx.spec.makePlaygroundState,
            open: ctx.args.playgroundName,
            openRequested: true,
            variant: ctx.args.playgroundVariant,
            stageSize: ctx.args.stageSize,
            windowed: false, queueLaunch: true
        )
        if let stage = ctx.args.stageSize, let live {
            let size = live.windowSizeForStage(stage)
            try ctx.setCaptureSize(size, scale: ctx.args.pixelScale)
            ctx.initialPublishedRun.size = ctx.vp
        }
    }

    @inline(never)
    private static func executePreparedHeadlessRun<State>(_ ctx: HeadlessRunPrepared<State>) throws -> Output {
        let args = ctx.args
        let chrome = ctx.chrome
        let customTitlebar = ctx.customTitlebar
        let windowKey = ctx.windowKey
        let onReady = ctx.onReady
        let compositor = ctx.compositor
        let reports = ctx.reports
        let windowOptions = ctx.windowOptions
        let onPower = ctx.onPower
        let onCloseRequest = ctx.onCloseRequest
        let quit = HeadlessQuitCoordinator(wake: ctx.wakeSignal)
        let quitWindows = [ctx.quitWindow]
        let onOpenFiles = ctx.onOpenFiles
        let standardError = ctx.standardError
        let steps = ctx.steps
        let wakeSignal = ctx.wakeSignal
        let vp = ctx.vp
        let runtime = ctx.runtime
        func drainQuit(at now: Double) -> Bool {
            if quit.exited || quit.poll(at: now) { return true }
            if runtime.quitRequested || runtime.relaunchRequested {
                if runtime.takeHeadlessShell() == .quit { quit.begin(.user, at: now, windows: quitWindows) }
            }
            if runtime.takeUserCloseRequest(), !quit.quitting {
                _ = runtime.requestNativeClose(fromUser: true, hook: onCloseRequest, at: runtime.currentTime)
            }
            return quit.exited
        }
        var limits = ctx.limits
        let gpu = ctx.gpu
        let cpuBoot = ctx.cpuBoot
        let timeline = ctx.timeline
        let motionEnvironment = ProcessInfo.processInfo.environment
        let profile = HeadlessFrameProfile(frames: min(timeline.lastFrame, FrameProfileLog.maxPreallocatedRows) + 1,
                                           environment: motionEnvironment)
        defer { profile?.report(to: standardError) }
        let marks = timeline.marks
        let resolvedAtTime = timeline.atTime
        let fps = timeline.fps
        let treeFrames = timeline.treeFrames
        var attempt: FrameRedraw<State>?
        defer { attempt?.end() }
        func drainSharedUpdates(at now: Double) { ctx.drainSharedUpdates(at: now) }
        func captureFrame(at now: Double) throws -> CapturedHeadlessFrame {
            try FrameStageEmitter.withStage(.runtime) { try ctx.captureFrame(at: now) }
        }
        func renderAndReport(_ cap: CapturedHeadlessFrame, at now: Double, reportEncoded: Bool = true, final: Bool = false) throws -> Frame {
            profile?.encodeBegin()
            defer { attempt?.end(); attempt = nil; profile?.encodeEnd() }
            return try ctx.renderAndReport(cap, at: now, reportEncoded: reportEncoded, attempt: attempt, final: final)
        }

        let dumpDir = args.outDir ?? args.framesDir
        let outputs = try HeadlessOutputs(args: args, viewport: vp, sink: ctx.spec.frameSink)
        let frameWriter = outputs.frameWriter
        let traceWriter = outputs.trace
        let driver = try ctx.spec.gpuFrameSink.map { sink in
            guard let gpu else {
                throw OffscreenRenderError.unavailable("GpuFrameSink needs an offscreen GPU renderer")
            }
            let driver = try GpuSinkDriver(sink, renderer: gpu, srgbBlend: runtime.srgbBlend)
            try driver.reblend(runtime)
            return driver
        }
        let recording = try HeadlessRecording.make(gpu, outputs: outputs, driver: driver)
        var queuedFrameIndex: Int?
        let isBorderless = (windowOptions?.borderless ?? false) || chrome.borderless
        func currentChromeLights() -> [[Float]]? {
            guard args.chromeOverlay else { return nil }
            let resolved = Chrome.resolvedHeadless(
                base: chrome,
                titlebar: customTitlebar,
                borderless: isBorderless,
                override: runtime.cxSettings.titlebarOverride
            )
            return resolved.trafficLightRectsIn(width: runtime.viewport.x, rtl: RuneLabels.shared.isRTL)
        }
        let overlay = HeadlessInputOverlay()
        var hasGPUOverlay = false
        func applyInputOverlay(_ frame: Frame) throws -> Frame {
            hasGPUOverlay ? frame : try overlay.paint(frame)
        }

        func applyChromeOverlay(_ frame: Frame, lights: [[Float]]? = nil) throws -> Frame {
            let withInput = try applyInputOverlay(frame)
            guard let activeLights = lights ?? currentChromeLights() else { return withInput }
            return Self.paintTrafficLights(withInput, scale: args.pixelScale, lights: activeLights)
        }

        var frameMotion = HeadlessWindowFrameMotion()
        func applyPendingWindowFrame(at now: Double) {
            frameMotion.take(runtime, at: now, limits: &limits, scale: args.pixelScale)
        }
        func stepWindowFrame(at now: Double) {
            applyPendingWindowFrame(at: now)
            frameMotion.step(runtime, at: now, scale: args.pixelScale)
        }

        let loopTally = runtime.loopCheck.map { _ in LoopCheckTally(path: motionEnvironment["RUNE_LOOP_CHECK_LOG"]) }
        let motionPath = motionEnvironment["RUNE_MOTION_GATE"]
        let motion = motionPath.map { _ in MotionGateSampler(runtime: runtime, hz: max(1, args.fps)) }

        // Mount at the origin of the virtual clock so scripted events reach the
        // initial layout before the clock advances to the requested capture.
        let needsLoop = args.firstPixels || args.untilIdle != nil || args.maxDuration != nil || args.clipOut != nil
            || args.shutter?.isActive == true
            || cpuBoot != nil || motion != nil || profile != nil || !steps.isEmpty
            || resolvedAtTime != nil
            || args.durationOverride != nil
            || args.durationAuto
            || args.frameCount != nil
            || timeline.startFrame > 0
            || dumpDir != nil
            || args.stripPath != nil
            || args.tracePath != nil
            || args.videoPath != nil
            || !treeFrames.isEmpty
            || args.settle
        runtime.windowFocused = false
        runtime.kitHooks.windowFocused = false
        if windowOptions?.visible != false || args.windowName != nil {
            runtime.windowFocus(true, at: 0)
        }
        if !needsLoop {
            attempt = FrameRedraw(reports, runtime: runtime)
            attempt?.latchInput()
        }
        var lastCaptured: CapturedHeadlessFrame = (nil, nil, [])
        if !needsLoop || HeadlessTimeline.requiresInitialLayout(steps) {
            if needsLoop { drainSharedUpdates(at: 0) }
            lastCaptured = try captureFrame(at: 0)
            if runtime.hasPendingWindowFrame {
                _ = runtime.takeFitWindowHeld()
                stepWindowFrame(at: 0)
            }
            if runtime.viewport != vp {
                lastCaptured = try captureFrame(at: 0)
            }
        }
        if !needsLoop { ctx.applyPlacement(at: 0) }
        var dumpedFrameCount = 0
        var didFireReady = false
        var lastRenderedLoopFrame: Frame? = nil
        var capturedSnapTreeData: Data? = nil
        var writtenTreeAtPaths: [String] = []
        var clip = HeadlessClip()
        var exposure = ShutterAccumulator()
        var settleOutcome: SettleOutcome? = nil
        var frameCpuSamples: [Double] = []
        var chromeOverlaps: [String] = []
        var recordedChromeOverlaps = false

        func writeTreeData(_ data: Data, to filePath: String) throws {
            let url = URL(fileURLWithPath: filePath)
            let dir = url.deletingLastPathComponent()
            if !dir.path.isEmpty {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try data.write(to: url, options: .runeOutput)
        }

        var selectedSnapshot: Frame?
        var reportedInLoop = false

        if needsLoop {
            let dt = timeline.dt
            let startFrame = timeline.startFrame
            let lastEventTime = steps.last?.t ?? 0.0
            let hasOutput = dumpDir != nil || args.videoPath != nil || args.stripPath != nil
            let targetOutputFrames = timeline.outputCount
            let snapFrame = timeline.snapFrame
            let maxTreeFrame = treeFrames.map(\.frame).max() ?? 0
            let lastFrame = timeline.lastFrame

            var simStep = 0
            var simTime: Double = 0.0
            var stepCursor = 0
            var pointer = ScriptPointer(resizeFrom: vp)
            var frameIndex = 0
            let dumpStride = max(1, args.stripEvery ?? 1)
            #if !os(WASI)
            let wallStart = RuneExecutionContext.hostUptime
            #endif

            if let dumpDir {
                try FileManager.default.createDirectory(atPath: dumpDir, withIntermediateDirectories: true)
            }

            framesLoop: while simStep <= lastFrame {
                #if !os(WASI)
                if args.realtime {
                    guard let boundedSim = Self.boundedDurationSeconds(simTime) else {
                        throw ToolingError.invalidArgument("--realtime frame \(simStep): \(simTime) s is beyond the clock")
                    }
                    let reached = wakeSignal.waitRealtime(until: boundedSim, since: wallStart,
                                                         cleanup: { quit.deadline }) { elapsed in
                        drainSharedUpdates(at: runtime.currentTime)
                        return !drainQuit(at: elapsed)
                    }
                    if !reached { break framesLoop }
                }
                #endif
                if drainQuit(at: simTime) { break }
                let fillNsBeforeUpdate = cpuBoot.map { _ in runtime.textSystem.glyphAtlas.outlineFillStats.elapsedNs } ?? 0
                var frameClockStart = RuneExecutionContext.uptimeNanoseconds
                let inputStart = stepCursor
                while stepCursor < steps.count && steps[stepCursor].t <= simTime + 1e-9 {
                    let s = steps[stepCursor]
                    stepCursor += 1
                    if case let .awaitKey(waitKey, waitS) = s.action {
                        let waited = try Self.awaitKey(waitKey, seconds: waitS, wake: wakeSignal,
                                                       mounted: { runtime.find(waitKey) != nil }) {
                            drainSharedUpdates(at: runtime.currentTime)
                            if drainQuit(at: simTime) { return false }
                            lastCaptured = try captureFrame(at: runtime.currentTime)
                            return true
                        }
                        if quit.exited { break framesLoop }
                        if waited { frameClockStart = RuneExecutionContext.uptimeNanoseconds }
                        continue
                    }

                    reports?.note(s.action, focused: runtime.windowFocused)
                    if let motion {
                        switch s.action {
                        case .mark, .selectWindow: break
                        default: motion.input("script")
                        }
                    }
                    let resolvedPos = try pointer.point(in: runtime, s)

                    // Input reaches the clock of the last drawn frame. The
                    // upcoming frame then advances newly retargeted springs.
                    let animNow = runtime.currentTime
                    overlay.note(s, point: resolvedPos, time: simTime)
                    switch s.action {
                    case .resize, .resizeDelta:
                        frameMotion.replace(runtime)
                        pointer.input(in: runtime, s, at: resolvedPos, scale: args.pixelScale, scriptTime: s.t)
                    case .move, .pointerLeave, .down, .up, .pointerMotion, .keyDown, .keyRepeat, .keyUp, .physical, .physicalKey,
                         .paste, .ime, .scroll, .wheel, .magnify, .rotate, .smartMagnify, .fling, .windowFocus, .prefer,
                         .textScale, .dragFiles, .dropFiles, .dragFilesLeave, .focusKey:
                        pointer.input(in: runtime, s, at: resolvedPos, scale: args.pixelScale, scriptTime: s.t)
                    case .shortcut(let chord):
                        let sev = KeyEvent(key: chord.key, mods: chord.mods)
                        if runtime.activeModalPath == nil, let registry = runtime.shortcutRegistry {
                            if registry.dispatch(sev) != .unhandled {
                                runtime.dirtyCommit(at: animNow, why: CommitWhy.input)
                            }
                        }
                    case .menu(let selector):
                        guard let shared = ctx.appShared else { throw MenuError.notRunning }
                        try AppMenuBridge.fire(selector, for: shared)
                    case .mark(let markName):
                        if args.realtime {
                            RuneStandardIO.output("rune-mark \(markName) \(s.t)\n")
                        }
                    case .reopen:
                        if !quit.quitting { _ = runtime.dispatchReopen(hasVisibleWindows: true, at: animNow) }
                    case .power(let ev):
                        if let onPower {
                            runtime.update(at: animNow) { state, tx in onPower(&state, ev, &tx) }
                        }
                    case .closeRequest:
                        guard !quit.quitting else { break }
                        var decision: CloseResponse = .close
                        if let onCloseRequest {
                            runtime.update(at: animNow) { state, tx in decision = onCloseRequest(&state, &tx) }
                        }
                        if decision == .close {
                            _ = runtime.dispatchClose(at: animNow)
                        }
                    case .quitRequest, .quitRequestWithReason:
                        let reason: QuitReason
                        if case .quitRequestWithReason(let r) = s.action {
                            reason = r
                        } else {
                            reason = .user
                        }
                        quit.handleRequest(reason, at: simTime, windows: quitWindows)
                        if quit.exited { break framesLoop }
                    case .openUrl(let url):
                        runtime.dispatchOpenUrl(url, at: animNow)
                    case .clipboardChange:
                        _ = runtime.dispatchClipboardChange(at: animNow)
                    case let .service(message, input):
                        _ = runtime.dispatchService(message, input: input, at: animNow)
                    case .share(let content):
                        runtime.dispatchShare(content, at: animNow)
                    case .openFiles(let urls):
                        if !urls.isEmpty, let onOpenFiles {
                            runtime.update(at: animNow) { state, tx in onOpenFiles(&state, urls, &tx) }
                        }
                    case .popupPick(let id):
                        try? runtime.resolvePopup(id)
                    case .fileDialogAnswer(let url):
                        if runtime.hasOpenFilesDialog() {
                            try? runtime.resolveFileDialogFiles(url.map { [$0] }, at: animNow)
                        } else if let pending = runtime.takeFileDialog() {
                            runtime.answerFileDialog(pending.id, .success(url))
                        } else {
                            try? runtime.resolveFileDialog(url)
                        }
                    case .fileDialogFiles(let urls):
                        try? runtime.resolveFileDialogFiles(urls, at: animNow)
                    case .userPresence(let answer):
                        try runtime.resolveUserPresence(answer.result)
                    case .awaitKey:
                        break
                    case .selectWindow(let key):
                        // A single hosted window: only its own key names an open window (`select_window`).
                        if !TextUTF8Key.equalBytes(key, windowKey) {
                            throw ToolingError.invalidArgument("script: no open window with key \"\(key)\"")
                        }
                    }
                }

                let animNow = simTime * args.timeScale
                drainSharedUpdates(at: animNow)
                if drainQuit(at: simTime) { break }
                try driver?.reblend(runtime)
                attempt?.end()
                if simStep > 0, runtime.textIdleOwed, steps[inputStart..<stepCursor].allSatisfy(\.allowsIdleText) {
                    runtime.performHeadlessTextIdle(reports?.host)
                    frameClockStart = RuneExecutionContext.uptimeNanoseconds
                }
                profile?.begin(runtime)
                attempt = FrameRedraw(reports, runtime: runtime)
                attempt?.latchInput()
                let isSnapFrame = (simStep == snapFrame)
                let takeSnapshot = isSnapFrame && args.snapPath != nil
                let matchingTreeIndices = treeFrames.filter { $0.frame == simStep }.map(\.index)
                let inRange = simStep >= startFrame && (targetOutputFrames.map { dumpedFrameCount < $0 } ?? false)
                var capture = inRange ? driver.map {
                    HeadlessGpuCapture(driver: $0, args: args, scale: args.pixelScale, index: frameIndex, time: simTime,
                                       sample: frameIndex.isMultiple(of: dumpStride), cpuSink: frameWriter != nil,
                                       snapshot: takeSnapshot, first: simStep == 0,
                                       preview: args.returnsFinalImage && simStep == lastFrame && selectedSnapshot == nil,
                                       overlay: overlay)
                } : nil
                if let recording, inRange {
                    let sample = frameIndex.isMultiple(of: dumpStride)
                    let deliver = frameWriter != nil || args.videoPath != nil ||
                        (sample && (dumpDir != nil || args.stripPath != nil))
                    if deliver {
                        capture = recording.capture(capture, scale: args.pixelScale, index: frameIndex, time: simTime, sample: sample,
                                                    snapshot: takeSnapshot, first: simStep == 0, overlay: overlay)
                        if capture?.deferred != true {
                            try recording.deliver(clip: &clip, finish: true)
                            queuedFrameIndex = nil
                        }
                    }
                }
                hasGPUOverlay = capture != nil
                var sinkOutput: GpuFrameOutput?
                let captureRangeFrame = inRange && (capture != nil || frameWriter != nil || args.videoPath != nil || frameIndex.isMultiple(of: dumpStride)
                    || (dumpDir == nil && args.stripPath == nil))
                let shouldSettle = timeline.shouldSettle(
                    frame: simStep, args: args, hasSink: capture != nil || frameWriter != nil,
                    extraTree: !matchingTreeIndices.isEmpty
                )
                let wantsPixels = capture != nil || (isSnapFrame && !ctx.deferredGPU) || (simStep == 0 && args.firstPixels)
                    || (captureRangeFrame && (hasOutput || frameWriter != nil))
                    || (args.untilIdle != nil && args.snapPath != nil)
                let shutter = wantsPixels ? args.shutter ?? Shutter() : Shutter()
                var sampledBase: Frame?
                var sampledCrop: CapturePixelRect?
                var sampledLights: [[Float]]?
                var anyAnimating = false
                var exposureDecodeMs = 0.0
                exposure.clear()
                for sub in 0..<shutter.samples {
                    // Each sample can include several zero-time settle passes.
                    // Isolate samples even when two share a timestamp.
                    runtime.takeVideoDecodeMs()
                    let at = shutter.isActive
                        ? shutter.sampleTime(frameIndex: UInt64(simStep), sampleIndex: sub, fps: fps) * args.timeScale
                        : animNow
                    let elapsed = max(0, at - runtime.currentTime)
                    stepWindowFrame(at: at)
                    runtime.windowResting = (!frameMotion.moving && !runtime.hasPendingWindowFrame)
                    if sub == 0 { motion?.before(runtime) }
                    // Compare only the first sample of each exposure, before
                    // settling, and keep the real frame for rendering.
                    let asked = sub == 0 && simStep > 0 && !frameMotion.moving
                        ? loopTally?.ask(runtime, previous: lastCaptured.renderFrame, dt: elapsed) : nil
                    lastCaptured = try captureFrame(at: at)
                    if let asked {
                        let time = shutter.isActive
                            ? shutter.sampleTime(frameIndex: UInt64(simStep), sampleIndex: sub, fps: fps)
                            : simTime
                        loopTally?.add(at: time, input: inputStart != stepCursor, why: asked,
                                       compared: runtime.loopChecked())
                    }
                    if shouldSettle {
                        let outcome = try ctx.settle(&lastCaptured, at: at, maxPasses: Self.settlePasses,
                                                     waitReady: sub == 0).outcome
                        if sub == 0 {
                            settleOutcome = outcome
                            clip.record(outcome, frame: simStep, time: simTime, standardError: standardError)
                        }
                    }
                    if runtime.hasPendingWindowFrame {
                        let ordinaryDT = frameIndex == 0 ? 0 : dt * args.timeScale
                        let shown = runtime.takeFitWindowHeld() ? 0 : (shutter.isActive ? elapsed : ordinaryDT)
                        applyPendingWindowFrame(at: at - shown)
                    }
                    ctx.applyPlacement(at: simTime)
                    exposureDecodeMs += runtime.takeVideoDecodeMs()
                    anyAnimating = anyAnimating || runtime.isAnimating || frameMotion.moving
                    if sub == 0 {
                        // The trace header is streamed with the first recorded
                        // frame. Resolve clip geometry before readback, even
                        // for CPU outputs and asynchronous GPU captures.
                        if simStep >= startFrame, args.captureCropRequested, !clip.cropLocked,
                           let width = lastCaptured.renderFrame?.width ?? lastCaptured.refScene?.width,
                           let height = lastCaptured.renderFrame?.height ?? lastCaptured.refScene?.height {
                            try clip.lockCrop(width: width, height: height, runtime: runtime, args: args,
                                              hasSink: frameWriter != nil, trace: traceWriter)
                        }
                        overlay.advance(viewport: runtime.viewport, args: args, at: simTime, dark: runtime.surfaceDark(),
                                        srgbBlend: runtime.srgbBlend)
                    }
                    if var capture {
                        let last = sub + 1 == shutter.samples
                        if sub == 0, let frame = lastCaptured.renderFrame {
                            sampledLights = currentChromeLights()
                            capture.lights = sampledLights
                            if takeSnapshot {
                                sampledCrop = try Self.snapshotRect(runtime: runtime, args: args, width: frame.width,
                                                                    height: frame.height)
                            }
                        }
                        profile?.encodeBegin()
                        let output = try ctx.draw(lastCaptured, capture: capture, at: at, attempt: attempt,
                                                  shutter: shutter.isActive, last: last, exposure: &exposure)
                        profile?.encodeEnd()
                        if last {
                            attempt?.end()
                            attempt = nil
                            sinkOutput = output
                            sampledBase = output.frame
                            reportedInLoop = true
                        }
                    } else if shutter.isActive {
                        let last = sub + 1 == shutter.samples
                        profile?.encodeBegin()
                        let image = try ctx.renderAndReport(lastCaptured, at: at, reportEncoded: last, attempt: attempt)
                        profile?.encodeEnd()
                        if sub == 0 {
                            sampledLights = currentChromeLights()
                            if inRange {
                                try clip.lockCrop(image, runtime: runtime, args: args, hasSink: frameWriter != nil, trace: traceWriter)
                            }
                            if takeSnapshot {
                                sampledCrop = try Self.snapshotRect(runtime: runtime, args: args, width: image.width, height: image.height)
                            }
                        }
                        exposure.accumulate(image)
                        if last {
                            attempt?.end()
                            attempt = nil
                            sampledBase = exposure.frame()
                            reportedInLoop = true
                        }
                    }
                }
                let updateNs = RuneExecutionContext.uptimeNanoseconds - frameClockStart
                let frameCpuMs = Double(updateNs) / 1_000_000
                profile?.updated(ms: frameCpuMs, commitWhy: runtime.commitWhy)
                frameCpuSamples.append(max(0, frameCpuMs - exposureDecodeMs))
                if let cpuBoot, let frame = lastCaptured.renderFrame {
                    let fills = runtime.textSystem.glyphAtlas.outlineFillStats
                    // The upstream CPU stage owns mask raster and copy, even when layout requested them.
                    let updateFillNs = min(updateNs, fills.elapsedNs &- fillNsBeforeUpdate)
                    profile?.encodeBegin()
                    try cpuBoot.paint(frame, smoothing: runtime.fontSmoothing,
                                      atlasResets: Int(clamping: runtime.textSystem.glyphAtlas.resets),
                                      frameIndex: simStep, updateNs: updateNs - updateFillNs,
                                      snapshot: takeSnapshot, fills: fills)
                    profile?.encodeEnd()
                }
                if let traceWriter, !args.captureCropRequested || clip.cropLocked {
                    runtime.addVideoDecodeMs(exposureDecodeMs)
                    traceWriter.recordFrame(runtime: runtime, tMs: simTime * 1000.0, cpuMs: frameCpuMs)
                }
                motion?.frame(runtime, awake: anyAnimating, renderFrame: lastCaptured.renderFrame)

                if args.realtime && !didFireReady && !quit.quitting {
                    didFireReady = true
                    onReady?(WindowHandle(key: windowKey))
                }

                let frameLights = shutter.isActive ? sampledLights : currentChromeLights()
                if let sampledBase {
                    lastRenderedLoopFrame = try applyChromeOverlay(sampledBase, lights: frameLights)
                }
                if isSnapFrame, let lights = frameLights {
                    chromeOverlaps = Self.findTrafficLightOverlaps(runtime: runtime, lights: lights, standardError: standardError)
                    recordedChromeOverlaps = true
                }
                if isSnapFrame || !matchingTreeIndices.isEmpty {
                    let treeDataAtFrame = try runtime.headlessTreeJSONData(
                        pretty: true,
                        realTime: simTime,
                        placed: ctx.placement.record,
                        settle: settleOutcome,
                        applyHook: true
                    )
                    if isSnapFrame {
                        capturedSnapTreeData = treeDataAtFrame
                        if let base = args.treePath {
                            try writeTreeData(treeDataAtFrame, to: base)
                        }
                    }
                    if let base = args.treePath {
                        for idx in matchingTreeIndices {
                            let extraPath = treeAtPath(base, index: idx)
                            try writeTreeData(treeDataAtFrame, to: extraPath)
                            writtenTreeAtPaths.append(extraPath)
                        }
                    }
                }

                var snapshotPixels: Frame? = sampledBase
                var drewFrame = sampledBase != nil || sinkOutput != nil
                if simStep == 0, args.firstPixels {
                    let before = RuneExecutionContext.hostUptime
                    let pixels = try sampledBase ?? renderAndReport(lastCaptured, at: animNow)
                    ctx.startup.report(bytes: pixels.rgba.count, frameCpuMs: frameCpuMs, readbackStarted: before)
                    snapshotPixels = pixels
                    lastRenderedLoopFrame = try applyChromeOverlay(pixels, lights: frameLights)
                    drewFrame = true
                    reportedInLoop = true
                }
                if takeSnapshot {
                    let rendered = try snapshotPixels ?? renderAndReport(lastCaptured, at: animNow)
                    reportedInLoop = true
                    snapshotPixels = rendered
                    drewFrame = true
                    try cpuBoot?.gpu(applyInputOverlay(rendered))
                    let full = try applyChromeOverlay(rendered, lights: frameLights)
                    selectedSnapshot = shutter.isActive ? (sampledCrop?.crop(full) ?? full)
                        : try Self.snapshotCrop(full, runtime: runtime, args: args)
                }
                if simStep >= startFrame && (targetOutputFrames.map { dumpedFrameCount < $0 } ?? true) {
                    let sample = targetOutputFrames != nil && frameIndex.isMultiple(of: dumpStride)
                    let needDump = dumpDir != nil && sample
                    let needVideo = args.videoPath != nil
                    let needStrip = args.stripPath != nil && sample
                    let hasFrameObservers = compositor != nil
                        || runtime.hasPendingAfterPresented
                        || (reports?.needsRecord ?? false)
                        || (reports?.onFrameDrawn != nil)
                        || (reports?.onInspectDrawn != nil)
                    let needSink = frameWriter != nil && targetOutputFrames != nil
                    let needRender = needDump || needVideo || needStrip || needSink ||
                        (args.frameCount != nil && hasFrameObservers && !drewFrame && !ctx.deferredGPU)
                    if capture?.deferred == true {
                        try recording?.deliver(clip: &clip)
                        queuedFrameIndex = frameIndex
                    } else if needRender {
                        let renderedBase = try snapshotPixels ?? renderAndReport(lastCaptured, at: animNow)
                        drewFrame = true
                        reportedInLoop = true
                        let whole = try applyChromeOverlay(renderedBase, lights: frameLights)
                        lastRenderedLoopFrame = whole
                        if needDump || needStrip || needSink || needVideo {
                            try clip.lockCrop(whole, runtime: runtime, args: args, hasSink: needSink, trace: traceWriter)
                            try outputs.deliver(whole, clip: &clip, index: frameIndex, time: simTime, sample: sample,
                                                capture: sinkOutput, lights: frameLights)
                        }
                    } else if (reports != nil || runtime.hasPendingAfterPresented || runtime.hasPendingFrameCaptures) && !drewFrame {
                        _ = try renderAndReport(lastCaptured, at: animNow, reportEncoded: true)
                        drewFrame = true
                        reportedInLoop = true
                    }
                    if targetOutputFrames != nil { dumpedFrameCount += 1 }
                    frameIndex += 1
                }

                if !drewFrame, runtime.hasPendingFrameCaptures {
                    _ = try renderAndReport(lastCaptured, at: animNow)
                    drewFrame = true
                    reportedInLoop = true
                }
                if cpuBoot != nil, !drewFrame, let gpu, let frame = lastCaptured.renderFrame {
                    if compositor != nil {
                        _ = try renderAndReport(lastCaptured, at: animNow)
                    } else {
                        profile?.encodeBegin()
                        _ = try gpu.submitOffscreen(frame)
                        profile?.encodeEnd()
                    }
                }
                profile?.finish(runtime, frame: simStep, events: stepCursor - inputStart, animating: anyAnimating)
                if drainQuit(at: simTime) { break }
                if args.untilIdle != nil || args.clipOut != nil {
                    let idle = !quit.waiting && runtime.headlessIdle && !anyAnimating && ctx.appShared?.headlessPending != true
                        && compositor?.isAnimating != true
                    let stop = clip.canStop(frame: simStep, dt: dt, idle: idle,
                                            scriptDone: stepCursor >= steps.count, tail: args.untilIdle)
                    if stop && simStep >= startFrame && simStep >= maxTreeFrame && (resolvedAtTime == nil || simStep >= snapFrame) {
                        break
                    }
                }
                let explicitLengthRequested = args.snapPath != nil || args.maxDuration != nil || args.untilIdle != nil || args.clipOut != nil || args.durationAuto
                    || args.durationOverride != nil
                    || resolvedAtTime != nil
                    || args.frameCount != nil
                    || hasOutput
                    || args.tracePath != nil
                    || !treeFrames.isEmpty
                    || args.settle
                if !quit.waiting && !explicitLengthRequested && simStep >= startFrame && stepCursor >= steps.count
                    && !runtime.isAnimating && !frameMotion.moving && !runtime.hasCaptureAnswers
                    && !runtime.hasPendingFrameCaptures && !runtime.textIdleOwed && simTime >= lastEventTime + dt {
                    break
                }
                simStep += 1
                simTime = Double(simStep) * dt
            }
        } else if !drainQuit(at: 0) && args.realtime && !didFireReady {
            didFireReady = true
            onReady?(WindowHandle(key: windowKey))
        }

        if let recording {
            try recording.deliver(clip: &clip, finish: true)
            if let index = queuedFrameIndex, let latest = recording.pixels(at: index) {
                lastRenderedLoopFrame = latest
            }
        }
        let finalFrame: Frame
        if let selectedSnapshot {
            finalFrame = selectedSnapshot
        } else if lastCaptured.refScene == nil && lastCaptured.renderFrame == nil {
            // A startup cancellation can end replay before the first delivery.
            finalFrame = Frame(width: 0, height: 0, rgba: [])
        } else if driver != nil && !args.returnsFinalImage && args.snapPath == nil {
            // A render-only sink must never trigger a readback or a second
            // compositor draw at shutdown. The launcher discards the image.
            finalFrame = Frame(width: 0, height: 0, rgba: [])
        } else {
            let lastFrame = try lastRenderedLoopFrame ?? applyChromeOverlay(
                renderAndReport(lastCaptured, at: runtime.currentTime, reportEncoded: !reportedInLoop, final: true)
            )
            if args.snapPath == nil, let rect = clip.crop {
                finalFrame = rect.crop(lastFrame)
            } else {
                finalFrame = try Self.snapshotCrop(lastFrame, runtime: runtime, args: args)
            }
        }
        if !recordedChromeOverlaps, let lights = currentChromeLights() {
            chromeOverlaps = Self.findTrafficLightOverlaps(runtime: runtime, lights: lights, standardError: standardError)
        }
        let treeData: Data
        if let capturedSnapTreeData {
            treeData = capturedSnapTreeData
        } else {
            treeData = try runtime.headlessTreeJSONData(
                pretty: true,
                realTime: runtime.currentTime,
                placed: ctx.placement.record,
                settle: settleOutcome,
                applyHook: true
            )
            if let treePath = args.treePath {
                try writeTreeData(treeData, to: treePath)
            }
        }

        if let snapPath = args.snapPath {
            try finalFrame.writePNG(to: URL(fileURLWithPath: snapPath))
        }
        try outputs.finish()
        try driver?.finish()
        let written = outputs.requested && driver == nil ? clip.written : dumpedFrameCount
        try clip.write(args: args, steps: steps, frames: written, size: runtime.viewport, pixels: finalFrame,
                       samples: frameCpuSamples, standardError: standardError)
        if let motion, let motionPath {
            try MotionGateGate.writeEvidence(cell: "", rec: motion.rec, out: motionPath, environment: motionEnvironment)
            let findings = motionGateCheck(motion.rec).map { "\($0)\n" }.joined()
            try Data(findings.utf8).write(to: URL(fileURLWithPath: motionPath), options: .runeOutput)
        }
        let frameCpuP99Ms: Double
        let framesOverBudget: Int
        if !frameCpuSamples.isEmpty {
            let sorted = frameCpuSamples.sorted()
            let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * 0.99).rounded())))
            frameCpuP99Ms = sorted[idx]
            let budgetMs = 1000.0 / fps
            let steady = frameCpuSamples.dropFirst()
            framesOverBudget = steady.count { $0 > budgetMs }
            standardError.write(Data(String(
                format: "rune: frame cpu p99 %.3f ms, over budget %d of %d frames after the first (%.2f ms a frame at %.0f fps)\n",
                frameCpuP99Ms,
                framesOverBudget,
                steady.count,
                budgetMs,
                fps
            ).utf8))
        } else {
            frameCpuP99Ms = 0.0
            framesOverBudget = 0
        }
        // Headless runs open no links (`Tx::open_url`): say which URLs handlers asked to open.
        for req in runtime.urlOpener.takeRequests() {
            standardError.write(Data("rune: open_url \(req.logURL) (headless: not opened)\n".utf8))
        }

        try loopTally?.report(to: standardError)
        return Output(
            finalFrame: finalFrame,
            treeJSON: treeData,
            frameCount: dumpedFrameCount,
            marks: marks,
            windowKeys: [windowKey] + runtime.sharedWindowKeys(),
            tracePath: args.tracePath,
            videoPath: args.videoPath,
            chromeOverlaps: chromeOverlaps,
            treeAtPaths: writtenTreeAtPaths,
            frameCpuP99Ms: frameCpuP99Ms,
            framesOverBudget: framesOverBudget,
            settleOutcome: settleOutcome
        )
    }

    /// Validates `--strip`'s `--crop` point rects as pixel rects inside `(frameWidth, frameHeight)`
    /// (`tooling/strip.rs::crops_px`, commit `8705dbea5`).
    /// Rejects non-finite, negative, empty (`w <= 0` or `h <= 0`), or out-of-frame rects.
    public static func cropsPx(_ crops: [[Float]], scale: Float, frameWidth: Int, frameHeight: Int) throws -> [[Int]] {
        guard scale.isFinite, scale > 0, frameWidth >= 0, frameHeight >= 0 else {
            throw ToolingError.invalidArgument("--crop requires a positive finite scale and non-negative frame dimensions")
        }
        func whole(_ v: Float, max edge: Int) -> Int? {
            let px = (Double(v) * Double(scale)).rounded()
            guard px.isFinite, px >= 0.0, px <= Double(edge) else { return nil }
            return Int(exactly: px)
        }
        return try crops.map { rect in
            guard rect.count == 4 else {
                throw ToolingError.invalidArgument("--crop expects 4 numbers x,y,w,h")
            }
            let x = rect[0], y = rect[1], cw = rect[2], ch = rect[3]
            let outsideMsg = "--crop \(x),\(y),\(cw),\(ch) is outside the \(frameWidth)x\(frameHeight) frame"
            guard let xPx = whole(x, max: frameWidth),
                  let yPx = whole(y, max: frameHeight),
                  let cwPx = whole(cw, max: frameWidth),
                  let chPx = whole(ch, max: frameHeight),
                  cwPx > 0, chPx > 0 else {
                throw ToolingError.invalidArgument(outsideMsg)
            }
            let (right, rightOverflow) = xPx.addingReportingOverflow(cwPx)
            let (bottom, bottomOverflow) = yPx.addingReportingOverflow(chPx)
            guard !rightOverflow, right <= frameWidth, !bottomOverflow, bottom <= frameHeight else {
                throw ToolingError.invalidArgument(outsideMsg)
            }
            return [xPx, yPx, cwPx, chPx]
        }
    }

    /// Checked strip tile sizing (`tooling/strip.rs::tile_size`).
    public static func stripTileSize(width: Int, height: Int, cropsPx: [[Int]], gap: Int) -> (width: Int, height: Int)? {
        guard width >= 0, height >= 0, gap >= 0 else { return nil }
        guard !cropsPx.isEmpty else { return (width, height) }
        var tw = 0
        var th = 0
        for rect in cropsPx {
            guard rect.count == 4, rect[2] >= 0, rect[3] >= 0 else { return nil }
            tw = max(tw, rect[2])
            let (sum, overflow) = th.addingReportingOverflow(rect[3])
            if overflow { return nil }
            th = sum
        }
        let gapCount = max(0, cropsPx.count - 1)
        let (gapTotal, gapMulOverflow) = gap.multipliedReportingOverflow(by: gapCount)
        if gapMulOverflow { return nil }
        let (finalH, hOverflow) = th.addingReportingOverflow(gapTotal)
        if hOverflow { return nil }
        return (tw, finalH)
    }

    static func tileCrops(_ frame: Frame, cropRectsPt: [[Float]], scale: Float) throws -> Frame {
        guard !cropRectsPt.isEmpty else { return frame }
        guard scale.isFinite, scale > 0 else {
            throw ToolingError.invalidArgument("--crop outside the frame")
        }
        let cropped = try cropRectsPt.map { rect -> Frame in
            // Strip rectangles round each origin and length separately, unlike a named element crop.
            guard rect.count == 4, rect.allSatisfy(\.isFinite) else {
                throw ToolingError.invalidArgument("--crop outside the frame")
            }
            let pixel = rect.map { (Double($0) * Double(scale)).rounded() }
            guard pixel.allSatisfy({ $0.isFinite && $0 >= 0.0 && $0 <= Double(Int.max) }),
                  let x = Int(exactly: pixel[0]), let y = Int(exactly: pixel[1]),
                  let width = Int(exactly: pixel[2]), let height = Int(exactly: pixel[3]),
                  x <= frame.width, y <= frame.height, width <= frame.width - x, height <= frame.height - y else {
                throw ToolingError.invalidArgument("--crop outside the frame")
            }
            return clippedFrame(frame, rectPt: pixel.map(Float.init), scale: 1) ?? Frame(width: width, height: height, rgba: [])
        }
        if cropped.count == 1 { return cropped[0] }
        guard let gap = Int(exactly: (4.0 * Double(scale)).rounded(.towardZero)) else {
            throw ToolingError.invalidArgument("--crop outside the frame")
        }
        let tw = cropped.map(\.width).max() ?? frame.width
        var th = 0
        for part in cropped {
            let (sum, overflow) = th.addingReportingOverflow(part.height)
            guard !overflow else { throw ToolingError.invalidArgument("--crop outside the frame") }
            th = sum
        }
        let (gapSum, gapMulOverflow) = gap.multipliedReportingOverflow(by: max(0, cropped.count - 1))
        guard !gapMulOverflow else { throw ToolingError.invalidArgument("--crop outside the frame") }
        let (totalH, thOverflow) = th.addingReportingOverflow(gapSum)
        guard !thOverflow else { throw ToolingError.invalidArgument("--crop outside the frame") }
        th = totalH
        let (pixelCount, pxOverflow) = tw.multipliedReportingOverflow(by: th)
        let (byteCount, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !pxOverflow, !byteOverflow else {
            throw ToolingError.invalidArgument("--crop outside the frame")
        }
        var out = [UInt8](repeating: 0, count: byteCount)
        for idx in stride(from: 0, to: out.count, by: 4) {
            out[idx] = 128; out[idx + 1] = 128; out[idx + 2] = 128; out[idx + 3] = 255
        }
        var oy = 0
        for part in cropped {
            guard let rowBytes = checkedMul(part.width, 4) else {
                throw ToolingError.invalidArgument("--crop outside the frame")
            }
            for row in 0..<part.height {
                guard let srcStart = checkedMul(row, rowBytes),
                      let srcEnd = checkedAdd(srcStart, rowBytes),
                      let dstY = checkedAdd(oy, row),
                      let dstPx = checkedMul(dstY, tw),
                      let dstStart = checkedMul(dstPx, 4),
                      let dstEnd = checkedAdd(dstStart, rowBytes),
                      srcEnd <= part.rgba.count, dstEnd <= out.count else {
                    throw ToolingError.invalidArgument("--crop outside the frame")
                }
                out.replaceSubrange(dstStart..<dstEnd, with: part.rgba[srcStart..<srcEnd])
            }
            guard let nextOy = checkedAdd(oy, part.height).flatMap({ checkedAdd($0, gap) }) else {
                throw ToolingError.invalidArgument("--crop outside the frame")
            }
            oy = nextOy
        }
        return Frame(width: tw, height: th, rgba: out)
    }

    private static func checkedAdd(_ a: Int, _ b: Int) -> Int? {
        let (val, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : val
    }

    private static func checkedMul(_ a: Int, _ b: Int) -> Int? {
        let (val, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? nil : val
    }

    /// Builds the tiled contact-sheet strip with checked integer arithmetic, returning `nil` if
    /// dimensions or byte offsets overflow (`tooling/strip.rs::tiled_strip`, commit `8705dbea5`).
    public static func tiledStrip(frames: [Frame], cols: Int, gap: Int) -> Frame? {
        guard let first = frames.first else {
            return Frame(width: 1, height: 1, rgba: [0, 0, 0, 255])
        }
        let w = first.width
        let h = first.height
        guard w >= 0, h >= 0, gap >= 0,
              let pixelCount = checkedMul(w, h), let byteCount = checkedMul(pixelCount, 4),
              frames.allSatisfy({ $0.width == w && $0.height == h && $0.rgba.count == byteCount }) else { return nil }
        let colCount = max(1, min(frames.count, max(1, cols)))
        let rowCount = (frames.count + colCount - 1) / colCount
        guard let wCols = checkedMul(colCount, w),
              let hRows = checkedMul(rowCount, h),
              let colGap = checkedMul(max(0, colCount - 1), gap),
              let rowGap = checkedMul(max(0, rowCount - 1), gap),
              let totalW = checkedAdd(wCols, colGap),
              let totalH = checkedAdd(hRows, rowGap),
              UInt32(exactly: totalW) != nil,
              UInt32(exactly: totalH) != nil,
              let totalPixels = checkedMul(totalW, totalH),
              let totalBytes = checkedMul(totalPixels, 4),
              let strideW = checkedAdd(w, gap),
              let strideH = checkedAdd(h, gap),
              let rowBytes = checkedMul(w, 4) else {
            return nil
        }
        var out = [UInt8](repeating: 0, count: totalBytes)
        if gap > 0 || !frames.count.isMultiple(of: colCount) {
            for idx in stride(from: 0, to: out.count, by: 4) {
                out[idx] = 128; out[idx + 1] = 128; out[idx + 2] = 128; out[idx + 3] = 255
            }
        }
        for (idx, frame) in frames.enumerated() {
            guard let cx = checkedMul(idx % colCount, strideW),
                  let cy = checkedMul(idx / colCount, strideH) else {
                return nil
            }
            for row in 0..<h {
                guard let srcStart = checkedMul(row, rowBytes),
                      let srcEnd = checkedAdd(srcStart, rowBytes),
                      let dstY = checkedAdd(cy, row),
                      let dstRow = checkedMul(dstY, totalW),
                      let dstPx = checkedAdd(dstRow, cx),
                      let dstStart = checkedMul(dstPx, 4),
                      let dstEnd = checkedAdd(dstStart, rowBytes),
                      srcEnd <= frame.rgba.count, dstEnd <= out.count else {
                    return nil
                }
                out.replaceSubrange(dstStart..<dstEnd, with: frame.rgba[srcStart..<srcEnd])
            }
        }
        return Frame(width: totalW, height: totalH, rgba: out)
    }

    private static func stitchGridStrip(frames: [Frame], cols: Int, gap: Int) -> Frame {
        tiledStrip(frames: frames, cols: cols, gap: gap) ?? Frame(width: 1, height: 1, rgba: [0, 0, 0, 255])
    }

    /// 4 pt clearance box `[left, top, right, bottom]` around all three traffic lights,
    /// whether Close sits on the left (LTR) or the right (RTL).
    internal static func trafficLightZone(_ lights: [[Float]]) -> [Float] {
        let m: Float = 4.0
        var left = Float.infinity
        var top = Float.infinity
        var right = -Float.infinity
        var bottom = -Float.infinity
        for r in lights where r.count == 4 {
            left = min(left, r[0])
            top = min(top, r[1])
            right = max(right, r[0] + r[2])
            bottom = max(bottom, r[1] + r[3])
        }
        if !left.isFinite {
            return [0, 0, 0, 0]
        }
        return [left - m, top - m, right + m, bottom + m]
    }

    internal static func paintTrafficLights(_ frame: Frame, scale: Float, lights: [[Float]]) -> Frame {
        guard lights.count >= 3 else { return frame }
        var px = frame.rgba
        paintTrafficLights(&px, width: frame.width, height: frame.height, wide: false,
                           scale: scale, lights: lights)
        return Frame(width: frame.width, height: frame.height, rgba: px)
    }

    static func paintTrafficLights(_ px: inout [UInt8], width w: Int, height h: Int,
                                   wide: Bool, scale: Float, lights: [[Float]]) {
        guard w > 0, h > 0, w <= px.count / (wide ? 8 : 4) / h,
              scale.isFinite, scale > 0, lights.count == 3,
              lights.allSatisfy({ $0.count == 4 && $0.allSatisfy(\.isFinite) && $0[2] >= 0 && $0[3] >= 0 })
        else { return }
        // Match Rust's truncating pixel conversion. Keep an out-of-bounds
        // sentinel on either side to clip the range without drawing an edge
        // on the canvas when the actual chrome starts or ends offscreen.
        func pixel(_ point: Float, _ limit: Int) -> Int {
            if point <= -1 || point.isNaN { return -1 }
            if point >= Float(limit) { return limit }
            return Int(point)
        }
        let colors: [[Float]] = [
            [255.0, 95.0, 87.0],
            [254.0, 188.0, 46.0],
            [40.0, 200.0, 64.0],
        ]
        func blend(_ x: Int, _ y: Int, _ c: [Float], _ a: Float) {
            guard x >= 0, y >= 0, x < w, y < h, a > 0 else { return }
            let i = (y * w + x) * 4
            for k in 0..<3 {
                if wide {
                    let offset = (i + k) * 2
                    let value = Float(CapturePixels.read16(px, offset)) * (1 - a) + c[k] * 257 * a
                    CapturePixels.put16(UInt16(clamping: Int(value.rounded())), into: &px, at: offset)
                } else {
                    let blended = Float(px[i + k]) * (1.0 - a) + c[k] * a
                    px[i + k] = UInt8(max(0, min(255, Int(blended.rounded()))))
                }
            }
        }
        for (r, c) in zip(lights, colors) where r.count == 4 {
            let cx = (r[0] + r[2] * 0.5) * scale
            let cy = (r[1] + r[3] * 0.5) * scale
            let rad = (r[2] * 0.5) * scale
            guard cx.isFinite, cy.isFinite, rad.isFinite else { continue }
            for y in pixel(cy - rad - 1, h)...pixel(cy + rad + 1, h) {
                for x in pixel(cx - rad - 1, w)...pixel(cx + rad + 1, w) {
                    let dx = Float(x) + 0.5 - cx
                    let dy = Float(y) + 0.5 - cy
                    let dist = sqrt(dx * dx + dy * dy)
                    let alpha = max(0.0, min(1.0, rad - dist + 0.5))
                    blend(x, y, c, alpha)
                }
            }
        }
        let zone = trafficLightZone(lights)
        let x0 = pixel(zone[0] * scale, w)
        let y0 = pixel(zone[1] * scale, h)
        let x1 = pixel(zone[2] * scale, w)
        let y1 = pixel(zone[3] * scale, h)
        let cyan: [Float] = [0.0, 200.0, 255.0]
        if x0 <= x1 {
            for x in x0...x1 {
                blend(x, y0, cyan, 0.8)
                blend(x, y1, cyan, 0.8)
            }
        }
        if y0 <= y1 {
            for y in y0...y1 {
                blend(x0, y, cyan, 0.8)
                blend(x1, y, cyan, 0.8)
            }
        }
    }

    internal static func findTrafficLightOverlaps<State>(runtime: Runtime<State>, lights: [[Float]], standardError: FileHandle) -> [String] {
        guard lights.count >= 3 else { return [] }
        let zone = trafficLightZone(lights)
        let zx0 = zone[0]
        let zy0 = zone[1]
        let zx1 = zone[2]
        let zy1 = zone[3]
        var overlaps: [String] = []
        func rounded(_ values: [Float]) -> [Double] {
            values.map { (Double($0) * 100).rounded() / 100 }
        }
        for e in runtime.elements() {
            let drawn = e.text != nil || e.role == .icon || e.role == .button || e.role == .textInput
            let v = e.visible
            guard drawn, e.opacity > 0.01, v.count == 4, v[2] > 0.0, v[3] > 0.0 else { continue }
            if v[0] < zx1 && (v[0] + v[2]) > zx0 && v[1] < zy1 && (v[1] + v[3]) > zy0 {
                overlaps.append(e.key ?? e.path)
                standardError.write(Data("rune: chrome: \(e.path) overlaps the traffic lights at \(rounded(v))\n".utf8))
            }
        }
        standardError.write(Data("rune: chrome: traffic lights at \(rounded(lights[0])), \(overlaps.count) overlapping elements\n".utf8))
        return overlaps
    }

    internal static func headlessEvents(from steps: [ScriptStep]) -> [HeadlessTimedEvent] {
        steps.map(headlessEvent(from:))
    }

    private static func headlessEvent(from step: ScriptStep) -> HeadlessTimedEvent {
        let pos: HeadlessScriptPoint
        switch step.position {
        case .key(let k): pos = .key(k)
        case .xy(let x, let y): pos = .xy(x, y)
        case .relative(let dx, let dy): pos = .relative(dx, dy)
        case .toward(let k, _): pos = .toward(k)
        }
        let ev: HeadlessScriptEvent
        switch step.action {
        case .move: ev = .pointer(.move)
        case .pointerLeave: ev = .pointer(.leave)
        case let .down(btn, mods): ev = .pointer(.down, button: btn, mods: mods)
        case let .up(btn, mods): ev = .pointer(.up, button: btn, mods: mods)
        case let .pointerMotion(dx, dy): ev = .pointerMotion(dx: dx, dy: dy)
        case .keyDown(let kev): ev = .keyDown(kev)
        case .keyRepeat(let kev): ev = .keyRepeat(kev)
        case .keyUp(let kev): ev = .keyUp(kev)
        case let .physicalKey(input, kev, _):
            if case .key(_, _, _, true, _, _) = input { ev = .keyRepeat(kev) }
            else { ev = .keyDown(kev) }
        case .physical(let input): ev = .physical(input)
        case .shortcut(let chord): ev = .shortcut(chord.description)
        case .menu(let item): ev = .menu(item)
        case .paste(let c): ev = c.isRich ? .pasteContent(c) : .paste(c.text)
        case .ime(let ime): ev = .ime(ime)
        case let .scroll(dx, dy): ev = .scroll(dx: dx, dy: dy)
        case .wheel(let w): ev = .wheel(dx: w.dx, dy: w.dy, mods: w.mods)
        case .magnify(let event): ev = .magnify(event)
        case .rotate(let event): ev = .rotate(event)
        case .smartMagnify: ev = .smartMagnify
        case let .fling(vx, vy): ev = .fling(vx: vx, vy: vy)
        case .resize(let sz): ev = .resize(sz)
        case let .resizeDelta(dw, dh): ev = .resize(Vec2(dw, dh))
        case .windowFocus(let foc): ev = .focus(foc)
        case .mark(let m): ev = .mark(m)
        case .reopen: ev = .reopen
        case .power(let p): ev = .power(p)
        case .closeRequest: ev = .closeRequest
        case .quitRequest: ev = .quitRequest
        case .quitRequestWithReason(let reason): ev = .quitRequestWithReason(reason)
        case .openUrl(let u): ev = .openURL(u)
        case .clipboardChange: ev = .clipboardChange
        case let .service(message, input): ev = .service(message: message, input: input)
        case .prefer(let value): ev = .prefer(value)
        case .textScale(let value): ev = .textScale(value)
        case .share(let content): ev = .share(content)
        case .openFiles(let urls): ev = .openFiles(urls)
        case .dragFiles(let urls):
            let dropAt: Vec2 = if case let .xy(x, y) = step.position { Vec2(x, y) } else { .zero }
            ev = .fileDrop(.entered(urls.map { DroppedFile(url: $0) }, at: dropAt))
        case .dropFiles(let urls):
            let dropAt: Vec2 = if case let .xy(x, y) = step.position { Vec2(x, y) } else { .zero }
            ev = .fileDrop(.dropped(urls.map { DroppedFile(url: $0) }, at: dropAt))
        case .dragFilesLeave: ev = .fileDrop(.exited)
        case .popupPick(let id): ev = .popupMenu(id)
        case .fileDialogAnswer(let u): ev = .fileDialog(u?.path)
        case .fileDialogFiles(let urls): ev = .fileDialogFiles(urls)
        case .userPresence(let event): ev = .userPresence(event)
        case let .awaitKey(k, w): ev = .awaitKey(key: k, waitS: w)
        case .selectWindow(let k): ev = .window(k)
        case let .focusKey(k, ring): ev = .focusKey(key: k, ring: ring)
        }
        return HeadlessTimedEvent(step: step, position: pos, event: ev)
    }
}

// MARK: - Runtime Headless Inspection & Tree Enrichment (`elements.rs`, `tooling/trace.rs`)

public extension Runtime {
    /// Centre of the visible portion of the element keyed `key`, clipped to ancestor clips and the window
    /// (`Runtime::find_shown`). Throws a descriptive `ToolingError.invalidArgument` if missing or not shown.
    func findShown(_ key: String) throws -> Vec2 {
        syncRetainedHitsForInput()
        let els = elements()
        let match = els.first { !$0.exiting && selectsElementSelector(key, path: $0.path, key: $0.key) }
        guard let el = match ?? findTraceElement(key, in: els),
              el.rect.count >= 4, el.visible.count >= 4 else {
            if let fallback = find(key) {
                return fallback
            }
            throw ToolingError.invalidArgument("script: no element with key \"\(key)\"")
        }
        let r = el.rect
        let v = el.visible
        if let idx = nodeByPath[el.path], isRotatedSubtree(idx) {
            return Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
        }
        let visMinX = max(v[0], 0.0)
        let visMinY = max(v[1], 0.0)
        let visMaxX = min(v[0] + v[2], viewport.x)
        let visMaxY = min(v[1] + v[3], viewport.y)
        // Zero-width/height anchors are shown when their line lies inside the clip and window.
        let across = visMaxX > visMinX || (r[2] == 0.0 && r[0] >= 0.0 && r[0] <= viewport.x && visMaxX >= visMinX)
        let down = visMaxY > visMinY || (r[3] == 0.0 && r[1] >= 0.0 && r[1] <= viewport.y && visMaxY >= visMinY)
        if across && down {
            return Vec2((visMinX + visMaxX) * 0.5, (visMinY + visMaxY) * 0.5)
        }
        throw ToolingError.invalidArgument(
            "script: the element with key \"\(key)\" is not shown: its box [\(r[0]), \(r[1]), \(r[2]), \(r[3])] (x, y, width, height) lies outside what is drawn of the window [0.0, 0.0, \(viewport.x), \(viewport.y)]; scroll it into view first, or aim at a point with \"x\" and \"y\""
        )
    }

    private func isRotatedSubtree(_ startIdx: Int) -> Bool {
        var cur: Int? = startIdx
        while let i = cur, flatNodes.indices.contains(i) {
            if abs(flatNodes[i].el.rotate) > 1e-4 {
                return true
            }
            cur = flatNodes[i].parentIndex
        }
        return false
    }

    /// Path of the element from which `currentCursor()` reads the active pointer cursor shape (`Runtime::cursor_path`).
    func currentCursorPath() -> String? {
        if cursorOverride != nil { return nil }
        guard pointerPosition.x >= 0,
              pointerPosition.y >= 0,
              pointerPosition.x < viewport.x,
              pointerPosition.y < viewport.y else {
            return nil
        }
        if slice2State.autoscroll.cursor != nil { return nil }
        return cursorOrigin().map { flatNodes[$0].path }
    }

    /// Presented shadows keyed by element path (authored animated shadows plus active sticky shadows).
    internal func presentedShadowsByPath(elements els: [ElementInfo]? = nil) -> [String: [Shadow]] {
        let infoByPath: [String: ElementInfo] = {
            var map: [String: ElementInfo] = [:]
            for e in (els ?? elements()) { map[e.path] = e }
            return map
        }()
        var out: [String: [Shadow]] = [:]
        for node in flatNodes {
            let list = StickyMath.appendingShadows(
                to: presentedLoopShadows(for: node.nodeId, authored: node.el.shadows),
                sticky: node.el.stickyConfig, shift: infoByPath[node.path]?.stuckXY ?? .zero
            )
            if !list.isEmpty {
                out[node.path] = list
            }
        }
        return out
    }

    /// Runs up to `maxPasses` zero-dt layout-callback settle passes while commits or layout actions are pending.
    @discardableResult
    func settleLayoutPasses(maxPasses: Int = HeadlessRunner.settlePasses) -> (passes: Int, animating: Bool?) {
        var count = 0
        while count < maxPasses && layoutSettlePending {
            _ = frame(at: currentTime)
            count += 1
        }
        return (count, count > 0 ? isAnimating : nil)
    }

    /// Full Wave 1B `--tree` JSON snapshot including typography, paint, shadow, cursor, pointer,
    /// settle outcome, placed geometry, secure caret redaction, and registered `setTreeHook`.
    func enrichedTreeJSON(
        realTime: Double? = nil,
        placed: [String: Any]? = nil,
        settle: HeadlessRunner.SettleOutcome? = nil,
        applyHook: Bool = true
    ) -> [String: Any] {
        makeEnrichedTree(realTime: realTime, placed: placed, settle: settle, applyHook: applyHook, headless: false)
    }

    /// Headless files use the Rust trace format. Live Swift inspectors
    /// and direct JSON callers continue to consume runtime paths.
    internal func headlessTreeJSONData(
        pretty: Bool = true,
        realTime: Double? = nil,
        placed: [String: Any]? = nil,
        settle: HeadlessRunner.SettleOutcome? = nil,
        applyHook: Bool = true
    ) throws -> Data {
        let tree = makeEnrichedTree(realTime: realTime, placed: placed, settle: settle, applyHook: applyHook, headless: true)
        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try JSONSerialization.data(withJSONObject: tree, options: opts)
    }

    internal func makeEnrichedTree(
        realTime: Double?, placed: [String: Any]?, settle: HeadlessRunner.SettleOutcome?,
        applyHook: Bool, headless: Bool
    ) -> [String: Any] {
        func r2(_ v: Float) -> Double { (Double(v) * 100.0).rounded() / 100.0 }
        func r3(_ v: Float) -> Double { (Double(v) * 1000.0).rounded() / 1000.0 }

        var tree = treeJSON(realTime: realTime)
        let els = elements()
        let shadowsByPath = presentedShadowsByPath(elements: els)
        let cursorName = currentCursor().cssName ?? "default"
        let cursorPath = currentCursorPath()
        let suppressBlur = systemReducedTransparency()

        var ancestryLayerOp: [Float] = []
        ancestryLayerOp.reserveCapacity(flatNodes.count)
        var flatByPath: [String: (el: El<State>, layerOpacity: Float, id: NodeId)] = [:]
        flatByPath.reserveCapacity(flatNodes.count)
        for node in flatNodes {
            let parentOp: Float = node.parentIndex.flatMap { ancestryLayerOp.indices.contains($0) ? ancestryLayerOp[$0] : nil } ?? 1.0
            let effOp = parentOp * node.el.elLayerOpacity
            ancestryLayerOp.append(effOp)
            flatByPath[node.path] = (node.el, effOp, node.nodeId)
        }

        if var jsonEls = tree["elements"] as? [[String: Any]] {
            let paths = headless ? HeadlessTreePath.paths(els) {
                guard let entry = flatByPath[$0.path] else { return $0.key }
                return entry.el.reportedKey($0.key)
            } : []
            // Cache only the nominal family. Two labels sharing the same
            // stack may use different actual fallback faces.
            let selectedRanges = headless ? computeActiveSelectionRangesByPath() : [:]
            var traceFamilies: [FontFamily: String?] = [:]
            var layoutSpacers = IndexSet()
            let count = min(jsonEls.count, els.count)
            for idx in 0..<count {
                let e = els[idx]
                let flat = flatByPath[e.path]
                var obj = jsonEls[idx]
                // treeJSON also checks whether this path became secure
                // since the last paint. Never restore a redacted field.
                let secure = e.secure || obj["secure"] as? Bool == true
                if headless {
                    // Unmounted rows contribute padding in the portable tree.
                    // Keep the Swift layout spacers in the live inspector only.
                    if e.key == "__v_top_spacer" || e.key == "__v_bot_spacer",
                       let parent = e.parentIndex, activeVirtualPaths.contains(els[parent].path) {
                        layoutSpacers.insert(idx)
                    }
                    obj["path"] = paths[idx]
                    if let identity = flat?.el._cold?.traceIdentity { obj["key"] = identity.key }
                    // A rolling text node paints its glyphs as children.
                    // Its accessible label is the complete displayed string.
                    if !secure, e.text == nil, e.roleName == "text", let label = e.label {
                        obj["text"] = label
                    } else if !secure, e.text != nil, let el = flat?.el,
                              el.runtimeExtra("unmarkedPillText") != nil, let marked = el.plainText {
                        obj["text"] = marked
                    }
                    obj["fill"] = e.fill.hex()
                    if let color = e.textColor {
                        obj["color"] = color.hex()
                    } else if e.text != nil {
                        // Unpainted labels can still inherit the foreground.
                        obj["color"] = cxSettings.viewDefaults.textForeground.hex()
                    }
                    if let el = flat?.el, el._cold?.implicitFieldClip == true,
                       el.layout.scrollAxes.isEmpty, el.clipRadius == nil, el.clipCorners == nil,
                       el.clipFade == nil, el.mask == nil {
                        obj.removeValue(forKey: "clips")
                    }
                    // Accessibility states live in the semantic tree. In a
                    // portable trace “selected” is copied text, including
                    // source case and any excluded ranges.
                    obj.removeValue(forKey: "checked")
                    obj.removeValue(forKey: "a11yHidden")
                    obj.removeValue(forKey: "a11yValue")
                    if e.a11yDescription?.isEmpty == true { obj.removeValue(forKey: "description") }
                    obj.removeValue(forKey: "selected")
                    if !secure, let range = selectedRanges[e.path], let content = flat?.el.selectableContent {
                        obj["selected"] = CopyJoin.validCopySlice(in: content.displayed, range: range,
                            uncopied: content.uncopied, source: content.source)
                    }
                    if let i = nodeByPath[e.path] {
                        obj["focusable"] = traceCanFocus(i, role: e.roleName)
                        if !secure, flat?.el.hasEditLens == true, e.caret != nil {
                            obj["caret"] = traceFieldCaret(i)?.map(r2)
                        }
                    }
                }
                let layerOp = e.layerOpacity != 1.0 ? e.layerOpacity : (flat?.layerOpacity ?? 1.0)
                let backdropBlur = suppressBlur ? 0 : (e.backdropBlur != 0.0 ? e.backdropBlur : (flat?.el.backdropBlur ?? 0.0))
                obj["layerOpacity"] = r3(layerOp)
                obj["backdropBlur"] = r2(backdropBlur)
                obj["radius"] = r2(e.radius)
                if let bc = e.borderColor ?? flat.flatMap({ ($0.el.borderWidth > 0 && $0.el.borderColor.a > 0) ? $0.el.borderColor : nil }) {
                    obj["borderColor"] = headless ? bc.hex() : bc.hexString()
                }
                let resolvedTextStyle: ResolvedTextStyle? = e.textStyle ?? flat.flatMap { entry -> ResolvedTextStyle? in
                    let hasText = e.text != nil || entry.el.textContent != nil || !(entry.el._cold?.richSpans?.isEmpty ?? true)
                    guard hasText else { return nil }
                    let ts = entry.el.textStyle
                    let fam: String
                    switch ts.family {
                    case .systemUI: fam = "system-ui"
                    case .monospace: fam = "monospace"
                    case .systemMono: fam = "system-mono"
                    case .custom(let name): fam = name
                    }
                    return ResolvedTextStyle(
                        family: fam,
                        size: ts.size,
                        weight: ts.weight,
                        lineHeight: ts.lineHeight ?? (ts.size * 1.25),
                        tracking: ts.letterSpacing,
                        italic: ts.italic
                    )
                }
                if let ts = resolvedTextStyle {
                    var styleObj: [String: Any] = [
                        "size": r2(ts.size),
                        "weight": r2(ts.weight),
                        "lineHeight": r2(ts.lineHeight),
                        "tracking": r2(ts.tracking),
                        "italic": ts.italic,
                    ]
                    if headless, !secure, let flat, let measured = nodeTextLayouts[flat.id],
                       let name = textSystem.resolvedFamily(of: measured.box) {
                        styleObj["family"] = name
                    } else if headless, let family = flat?.el.textStyle.family {
                        if traceFamilies[family] == nil {
                            traceFamilies.updateValue(textSystem.resolvedFamily(for: family), forKey: family)
                        }
                        if let name = traceFamilies[family] ?? nil { styleObj["family"] = name }
                    } else if let fam = ts.family {
                        styleObj["family"] = fam
                    }
                    obj["textStyle"] = styleObj
                }
                if e.materialFallback {
                    obj["materialFallback"] = true
                }
                if let shList = shadowsByPath[e.path], !shList.isEmpty {
                    obj["shadows"] = shList.map { sh -> [String: Any] in
                        [
                            "x": r2(sh.x),
                            "y": r2(sh.y),
                            "blur": r2(sh.blur),
                            "spread": r2(sh.spread),
                            "color": headless ? sh.color.hex() : sh.color.hexString(),
                            "inset": sh.inset,
                        ]
                    }
                }
                if secure {
                    obj.removeValue(forKey: "caret")
                }
                if cursorPath == e.path {
                    obj["cursor"] = cursorName
                }
                jsonEls[idx] = obj
            }
            // Rust reports layout nodes in tree order. Swift's live inspector
            // follows paint order so a sticky header can appear after its rows.
            // Reorder only the trace, after resolving parent paths and details.
            if headless && count == jsonEls.count {
                let ranks = els.prefix(count).map { nodeByPath[$0.path] ?? Int.max }
                if zip(ranks, ranks.dropFirst()).contains(where: { $0 > $1 }) {
                    let order = jsonEls.indices.sorted { ranks[$0] < ranks[$1] }
                    jsonEls = order.compactMap { layoutSpacers.contains($0) ? nil : jsonEls[$0] }
                } else if !layoutSpacers.isEmpty {
                    jsonEls = jsonEls.indices.compactMap { layoutSpacers.contains($0) ? nil : jsonEls[$0] }
                }
            }
            tree["elements"] = jsonEls
        }

        if let p = pointer() {
            tree["pointer"] = [
                "at": [r2(p.x), r2(p.y)],
                "cursor": cursorName,
            ]
        }
        if let placed {
            tree["placed"] = placed
        }
        if let settle {
            let waitMs = (settle.waitMs * 1000.0).rounded() / 1000.0
            tree["settle"] = [
                "ready": settle.ready,
                "timedOut": settle.timedOut,
                "waitMs": waitMs,
            ]
        }
        if applyHook {
            applyTreeHook(&tree)
        }
        return tree
    }

    func enrichedTreeJSONData(
        pretty: Bool = true,
        realTime: Double? = nil,
        placed: [String: Any]? = nil,
        settle: HeadlessRunner.SettleOutcome? = nil,
        applyHook: Bool = true
    ) throws -> Data {
        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try JSONSerialization.data(
            withJSONObject: enrichedTreeJSON(realTime: realTime, placed: placed, settle: settle, applyHook: applyHook),
            options: opts
        )
    }
}

package final class ToolingVideoEncoder {
    private let width: Int
    private let height: Int
    private let outputPath: String
    private let bytesPerPixel: Int
    #if os(macOS) || os(Linux) || os(Windows)
    private let process: Process
    private let stdinPipe: Pipe
    private var finished = false
    #endif

    static func ffmpegArgs(outputPath: String, width: Int, height: Int, fps: Double, seekable: Bool = false) throws -> [String] {
        try VideoConfig(seekable: seekable).ffmpegArguments(output: outputPath, width: width, height: height, fps: fps)
    }

    static func unpad(_ data: [UInt8], width: Int, height: Int, bytesPerRow: Int) -> [UInt8] {
        let rowBytes = width * 4
        var out: [UInt8] = []
        out.reserveCapacity(rowBytes * height)
        for row in 0..<height {
            let start = row * bytesPerRow
            out.append(contentsOf: data[start..<(start + rowBytes)])
        }
        return out
    }

    package convenience init(outputPath: String, width: Int, height: Int, fps: Double, seekable: Bool = false) throws {
        try self.init(outputPath: outputPath, width: width, height: height, fps: fps, config: VideoConfig(seekable: seekable))
    }

    #if os(macOS) || os(Linux) || os(Windows)
    convenience init(outputPath: String, width: Int, height: Int, fps: Double, config: VideoConfig) throws {
        let args = try config.ffmpegArguments(output: outputPath, width: width, height: height, fps: fps)
        guard let ffmpegPath = Self.findFFmpegOnPath() else {
            throw ToolingError.ffmpegUnavailable
        }
        let url = URL(fileURLWithPath: outputPath)
        let parent = url.deletingLastPathComponent()
        if !parent.path.isEmpty {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardInput = pipe
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        self.init(process: proc, stdinPipe: pipe, outputPath: outputPath, width: width, height: height,
                  bytesPerPixel: config.pipesHighDepth ? 8 : 4)
    }
    #else
    init(outputPath: String, width: Int, height: Int, fps: Double, config: VideoConfig) throws {
        self.width = width
        self.height = height
        self.outputPath = outputPath
        self.bytesPerPixel = config.pipesHighDepth ? 8 : 4
        _ = try config.ffmpegArguments(output: outputPath, width: width, height: height, fps: fps)
        throw ToolingError.ffmpegUnavailable
    }
    #endif

    #if os(macOS) || os(Linux) || os(Windows)
    init(process: Process, stdinPipe: Pipe, outputPath: String, width: Int, height: Int, bytesPerPixel: Int = 4) {
        self.width = width
        self.height = height
        self.bytesPerPixel = bytesPerPixel
        self.outputPath = outputPath
        self.process = process
        self.stdinPipe = stdinPipe
        // The child owns the reader. A spare reader in the parent would keep a
        // blocked frame write alive after the encoder has exited.
        try? stdinPipe.fileHandleForReading.close()
        #if canImport(Darwin)
        _ = Darwin.fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
    }
    #endif

    package func writeFrame(_ frame: Frame) throws {
        guard frame.width == width, frame.height == height else { return }
        try writeFrameBytes(frame.rgba)
    }

    func writeFrameBytes(_ bytes: [UInt8]) throws {
        #if os(macOS) || os(Linux) || os(Windows)
        guard height > 0, width > 0, width <= Int.max / height / bytesPerPixel,
              bytes.count == width * height * bytesPerPixel else {
            throw ToolingError.encoderError(message: "video frame has an unexpected byte count")
        }
        if !process.isRunning {
            try? stdinPipe.fileHandleForWriting.close()
            finished = true
            process.waitUntilExit()
            throw ToolingError.encoderError(message: "video encoder stopped reading (status \(process.terminationStatus))")
        }
        do {
            try writePixels(bytes)
        } catch {
            try? stdinPipe.fileHandleForWriting.close()
            finished = true
            process.waitUntilExit()
            throw ToolingError.encoderError(message: "video encoder stopped reading (status \(process.terminationStatus)): \(error.localizedDescription)")
        }
        #endif
    }

    #if os(macOS) || os(Linux) || os(Windows)
    private func writePixels(_ bytes: [UInt8]) throws {
        #if os(Linux)
        // Pipes lack Darwin's F_SETNOSIGPIPE. Block SIGPIPE only for this write,
        // so an encoder exiting early is a recoverable EPIPE on the calling thread.
        var pipeSignals = sigset_t()
        sigemptyset(&pipeSignals)
        sigaddset(&pipeSignals, SIGPIPE)
        var savedMask = sigset_t()
        let maskError = pthread_sigmask(SIG_BLOCK, &pipeSignals, &savedMask)
        guard maskError == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(maskError))
        }
        defer { pthread_sigmask(SIG_SETMASK, &savedMask, nil) }
        var pending = sigset_t()
        sigpending(&pending)
        let wasPending = sigismember(&pending, SIGPIPE) == 1
        do {
            try stdinPipe.fileHandleForWriting.write(contentsOf: bytes)
        } catch {
            if !wasPending {
                var immediate = timespec()
                while sigtimedwait(&pipeSignals, nil, &immediate) == -1 && errno == EINTR {}
            }
            throw error
        }
        #else
        try stdinPipe.fileHandleForWriting.write(contentsOf: bytes)
        #endif
    }
    #endif

    @discardableResult
    package func finish() throws -> String? {
        #if os(macOS) || os(Linux) || os(Windows)
        guard !finished else { return nil }
        finished = true
        try? stdinPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw ToolingError.encoderError(message: "failed writing video (status \(process.terminationStatus))")
        }
        return outputPath
        #else
        return nil
        #endif
    }

    deinit {
        #if os(macOS) || os(Linux) || os(Windows)
        if !finished {
            try? stdinPipe.fileHandleForWriting.close()
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }
        #endif
    }

    static func findFFmpegOnPath(_ searchPath: String? = nil) -> String? {
        RuneExecutableSearch.find("ffmpeg", searchPath: searchPath)
    }
}
