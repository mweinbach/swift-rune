import Foundation
#if canImport(CoreFoundation)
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
    public var title: String
    public var size: Vec2
    public var minSize: Vec2?
    public var dark: Bool?
    public var srgbBlend: Bool
    public var makeState: () -> State
    /// Named scene presets invokable via `--scene <name>` for instant visual QA snapshots.
    public var scenes: [String: (inout State, inout Tx) -> Void]
    public var sceneOrder: [String] = []
    public var fonts: [Data]
    public var families: [String]
    public var setup: ((Waker) -> Void)?
    public var poll: ((inout State, Double, inout Tx) -> Bool)?
    public var onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public var onFileDrop: ((inout State, [URL], inout Tx) -> Void)?
    public var onFileDropPhase: ((inout State, FileDropPhase, inout Tx) -> Void)?
    public var view: (State, inout Cx<State>) -> El<State>

    public init(
        title: String = "Rune",
        size: Vec2 = Vec2(800, 600),
        minSize: Vec2? = nil,
        dark: Bool? = nil,
        srgbBlend: Bool = true,
        state: @autoclosure @escaping () -> State,
        scenes: [String: (inout State, inout Tx) -> Void] = [:],
        fonts: [Data] = [],
        families: [String] = [],
        setup: ((Waker) -> Void)? = nil,
        poll: ((inout State, Double, inout Tx) -> Bool)? = nil,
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
        self.makeState = state
        self.scenes = scenes
        self.sceneOrder = scenes.keys.sorted()
        self.fonts = fonts
        self.families = families
        self.setup = setup
        self.poll = poll
        self.onKey = onKey
        self.onFileDrop = onFileDrop
        self.onFileDropPhase = onFileDropPhase
        self.view = view
    }

    public func scene(_ name: String, _ apply: @escaping (inout State) -> Void) -> Self {
        var copy = self
        copy.scenes[name] = { s, _ in apply(&s) }
        if !copy.sceneOrder.contains(name) {
            copy.sceneOrder.append(name)
        }
        return copy
    }

    public func scene(_ name: String, _ apply: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.scenes[name] = apply
        if !copy.sceneOrder.contains(name) {
            copy.sceneOrder.append(name)
        }
        return copy
    }

    public func srgbBlend(_ enabled: Bool) -> Self {
        var copy = self
        copy.srgbBlend = enabled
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
    public var timeScale: Double = 1.0
    public var cpuBootDirectory: String?
    public var cpuBootThreads: Int = 6
    private var parseError: String?
    public var forceCPU: Bool = false
    /// Require the platform GPU driver for captures, surfacing initialization errors.
    public var requireGPU: Bool = false
    public var durationOverride: Double? = nil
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
        if snapPath != nil || cpuBootDirectory != nil || cropKey != nil || parseError != nil { return true }
        if treePath != nil || htmlPath != nil || videoPath != nil || stripPath != nil || desktopPath != nil { return true }
        if listScenes || firstPixels || listWindows { return true }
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
        if let exact = marks[spec] {
            return max(0.0, exact)
        }
        let known = Array(marks.keys).sorted()
        var idx = spec.index(after: spec.startIndex)
        while idx < spec.endIndex {
            let ch = spec[idx]
            if ch == "+" || ch == "-" {
                if let offset = Double(spec[idx...]), offset.isFinite {
                    let name = String(spec[..<idx])
                    guard let base = marks[name] else {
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

    public static func parse(_ arguments: [String] = Array(CommandLine.arguments.dropFirst())) -> ToolingArgs {
        var out = ToolingArgs()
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
                        out.frameCount = max(1, n)
                    } else {
                        out.framesDir = v
                    }
                    i += 1
                }
            case "--out":
                if i + 1 < arguments.count { out.outDir = arguments[i + 1]; i += 1 }
            case "--strip":
                if i + 1 < arguments.count { out.stripPath = arguments[i + 1]; i += 1 }
            case "--cols":
                if i + 1 < arguments.count, let v = Int(arguments[i + 1]) { out.stripCols = max(1, v); i += 1 }
            case "--fps":
                if i + 1 < arguments.count, let v = Double(arguments[i + 1]) { out.fps = max(1, v); i += 1 }
            case "--scale":
                if i + 1 < arguments.count, let v = Float(arguments[i + 1]), v.isFinite && v > 0 {
                    out.pixelScale = v
                }
                if i + 1 < arguments.count { i += 1 }
            case "--time-scale":
                if i + 1 < arguments.count, let v = Double(arguments[i + 1]) { out.timeScale = max(0.01, v); i += 1 }
            case "--duration":
                if i + 1 < arguments.count {
                    let v = arguments[i + 1]
                    if v == "auto" {
                        out.durationAuto = true
                    } else if let d = Double(v) {
                        out.durationOverride = max(0, d)
                    }
                    i += 1
                }
            case "--at":
                if i + 1 < arguments.count {
                    let v = arguments[i + 1]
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
            case "--every":
                if i + 1 < arguments.count, let v = Int(arguments[i + 1]) { out.stripEvery = max(1, v); i += 1 }
            case "--list-scenes":
                out.listScenes = true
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
                    let t = arguments[i + 1].lowercased()
                    if t == "dark" { out.darkOverride = true }
                    else if t == "light" { out.darkOverride = false }
                    i += 1
                }
            case "--size":
                if i + 1 < arguments.count {
                    let parts = arguments[i + 1].lowercased().split(separator: "x")
                    if parts.count == 2,
                       let w = Float(parts[0]), w.isFinite && w > 0,
                       let h = Float(parts[1]), h.isFinite && h > 0 {
                        out.viewportOverride = Vec2(w, h)
                    }
                    i += 1
                }
            case "--dark":
                out.darkOverride = true
            case "--light":
                out.darkOverride = false
            case "--reduced-motion":
                out.reducedMotion = true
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
        return out
    }

    /// Validated variant of `parse(_:)` that throws `ToolingError.invalidArgument` for invalid CLI flags (`args.rs`).
    public static func parseChecked(_ arguments: [String]) throws -> ToolingArgs {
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
            case "--size":
                let v = try nextVal()
                let parts = v.lowercased().split(separator: "x", omittingEmptySubsequences: false)
                guard parts.count == 2,
                      let w = Float(parts[0].trimmingCharacters(in: .whitespaces)), w.isFinite && w > 0,
                      let h = Float(parts[1].trimmingCharacters(in: .whitespaces)), h.isFinite && h > 0 else {
                    throw ToolingError.invalidArgument("--size is WxH, both above 0: \(v)")
                }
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
            case "--playground":
                if i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") {
                    i += 1
                }
            case "--snap", "--tree", "--scene", "--script", "--frames", "--out", "--strip",
                 "--cols", "--fps", "--time-scale", "--duration", "--at", "--start",
                 "--crop", "--cpu-boot", "--cpu-boot-threads", "--every", "--variant", "--window", "--window-script",
                 "--trace", "--video", "--theme", "--desktop", "--html", "--html-template", "--html-widths":
                _ = try nextVal()
            default:
                break
            }
            i += 1
        }
        let parsed = parse(arguments)
        try parsed.checkCaptureArguments()
        if parsed.playgroundVariant != nil && !parsed.hasPlayground {
            throw ToolingError.invalidArgument("--variant needs --playground")
        }
        if parsed.wholeWindow && (!parsed.hasPlayground || parsed.snapPath == nil) {
            throw ToolingError.invalidArgument("--whole-window needs --playground and --snap")
        }
        return parsed
    }

    public func validate() throws {
        try checkCaptureArguments()
        if playgroundVariant != nil && !hasPlayground {
            throw ToolingError.invalidArgument("--variant needs --playground")
        }
        if wholeWindow && (!hasPlayground || snapPath == nil) {
            throw ToolingError.invalidArgument("--whole-window needs --playground and --snap")
        }
    }

    func checkCaptureArguments() throws {
        if let parseError { throw ToolingError.invalidArgument(parseError) }
        if cropKey != nil && snapPath == nil {
            throw ToolingError.invalidArgument("--crop KEY needs --snap")
        }
        if settle && snapPath == nil && treePath == nil {
            throw ToolingError.invalidArgument("--settle needs --snap or --tree")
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
        case pointerMotion(dx: Float, dy: Float)
        case down(PointerButton, Mods)
        case up(PointerButton, Mods)
        case keyDown(KeyEvent)
        case keyRepeat(KeyEvent)
        case keyUp(KeyEvent)
        case physical(PhysicalInput)
        case physicalKey(PhysicalInput, KeyEvent, Character?)
        case shortcut(Chord)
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
        case openFiles([URL])
        case dragFiles([URL])
        case dropFiles([URL])
        case dragFilesLeave
        case popupPick(String?)
        case fileDialogAnswer(URL?)
        case fileDialogFiles([URL])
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
        let count = pixels.count - (pixels.count % 4)
        for i in stride(from: 0, to: count, by: 4) {
            let a = Float(pixels[i + 3]) / 255.0
            if a == 0.0 {
                pixels[i] = 0
                pixels[i + 1] = 0
                pixels[i + 2] = 0
            } else if a < 1.0 {
                for c in 0..<3 {
                    let encoded = Float(pixels[i + c]) / 255.0
                    let linear = DragImage.srgbDecode(encoded) / a
                    let reencoded = DragImage.srgbEncode(min(1.0, max(0.0, linear)))
                    pixels[i + c] = UInt8((reencoded * 255.0).rounded())
                }
            }
        }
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

    /// Distinguishes a JSON boolean (`true`/`false`) from an `NSNumber` (`0`/`1`), which Swift on
    /// Apple platforms otherwise bridges to `Bool` via `is Bool`.
    private static func isJSONBool(_ value: Any) -> Bool {
        #if canImport(CoreFoundation)
        if let num = value as? NSNumber {
            return CFGetTypeID(num) == CFBooleanGetTypeID()
        }
        return false
        #else
        return value is Bool
        #endif
    }

    /// Extracts a JSON number as `Double`, ignoring `NSNull` and booleans.
    private static func scriptDouble(_ raw: Any?) -> Double? {
        guard let raw, !(raw is NSNull), !isJSONBool(raw), let num = raw as? NSNumber else {
            return nil
        }
        return num.doubleValue
    }

    /// Validates a script field holding seconds: finite, non-negative, and `<= maxScriptSeconds`
    /// (`tooling/script.rs::script_secs`).
    private static func parseScriptSeconds(from dict: [String: Any], key: String, default fallback: Double) throws -> Double {
        let secs = scriptDouble(dict[key]) ?? fallback
        guard secs.isFinite && secs >= 0.0 && secs <= maxScriptSeconds else {
            throw ToolingError.invalidArgument(
                "a script's \"\(key)\" must be between 0 and \(Int(maxScriptSeconds)) seconds: \(secs)"
            )
        }
        return secs
    }

    /// Validates a gesture's `"dur"` (`drag`, `scroll`, `resize`) against `0...maxGestureSeconds`
    /// and returns `(clampedDur, steps)` with steps clamped to `1...maxGestureSteps`
    /// (`tooling/eased_input.rs::gesture_steps`).
    public static func gestureSteps(dur: Double, gesture: String) throws -> (dur: Double, steps: Int) {
        guard dur.isFinite && dur >= 0.0 && dur <= maxGestureSeconds else {
            throw ToolingError.invalidArgument(
                "\(gesture) \"dur\" must be between 0 and \(Int(maxGestureSeconds)) seconds: \(dur)"
            )
        }
        let clampedDur = max(0.01, dur)
        let steps = min(max(1, Int(ceil(clampedDur * 120.0))), maxGestureSteps)
        return (clampedDur, steps)
    }

    private static func parseWaitSeconds(from value: Any?) throws -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        guard let num = value as? NSNumber, !isJSONBool(value) else {
            throw ToolingError.invalidArgument("wait_s must be between 0 and \(Int(maxScriptSeconds)) seconds")
        }
        let w = num.doubleValue
        guard w.isFinite && w >= 0.0 && w <= maxScriptSeconds else {
            throw ToolingError.invalidArgument("wait_s must be between 0 and \(Int(maxScriptSeconds)) seconds")
        }
        return w > 0.0 ? w : nil
    }

    private static func resolveScriptPosition(from e: [String: Any]) -> ScriptStep.Position {
        if let k = e["key"] as? String {
            return .key(k)
        }
        if let at = e["at"] as? [Any], at.count == 2,
           let x = (at[0] as? NSNumber)?.floatValue,
           let y = (at[1] as? NSNumber)?.floatValue {
            return .xy(x, y)
        }
        if let x = (e["x"] as? NSNumber)?.floatValue, let y = (e["y"] as? NSNumber)?.floatValue {
            return .xy(x, y)
        }
        return .relative(0, 0)
    }

    private static func parseScriptMods(from e: [String: Any]) -> Mods {
        let cmd = (e["cmd"] as? Bool) ?? false
        #if os(macOS)
        let isMac = true
        #else
        let isMac = false
        #endif
        return Mods(
            shift: (e["shift"] as? Bool) ?? false,
            ctrl: ((e["ctrl"] as? Bool) ?? false) || (cmd && !isMac),
            alt: (e["alt"] as? Bool) ?? false,
            cmd: cmd,
            logo: ((e["logo"] as? Bool) ?? false) || (cmd && isMac)
        )
    }

    private static func parseScriptPaste(from dict: [String: Any]) -> ClipboardContent {
        let txt = (dict["text"] as? String) ?? ""
        let rawHTML = dict["html"] as? String
        let html = rawHTML.map { RichClipboardPayload.sanitizeHTML($0) }
        let rtf = dict["rtf"] as? String
        var image: ClipboardImage? = nil
        if let pngPath = dict["png"] as? String,
           let raw = try? Data(contentsOf: URL(fileURLWithPath: pngPath)),
           let decoded = ClipboardImage.decodeImageDataToRGBA(raw) {
            image = ClipboardImage(width: UInt32(decoded.width), height: UInt32(decoded.height), pngData: raw)
        }
        return ClipboardContent(txt, html: html, rtf: rtf, image: image)
    }

    private static func physicalKeyCode(forName raw: String) -> PhysicalKeyCode? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 1, let ch = trimmed.first {
            if let k = Key.named(String(ch)), let code = PhysicalKeyCode.from(k) {
                return code
            }
            if ch == " " { return .space }
        }
        let lower = trimmed.lowercased()
        switch lower {
        case "enter", "return": return .enter
        case "tab": return .tab
        case "escape", "esc": return .escape
        case "backspace": return .backspace
        case "delete", "del": return .delete
        case "space": return .space
        case "left": return .arrowLeft
        case "right": return .arrowRight
        case "up": return .arrowUp
        case "down": return .arrowDown
        case "home": return .home
        case "end": return .end
        case "pageup": return .pageUp
        case "pagedown": return .pageDown
        case "minus": return .minus
        case "equal": return .equal
        case "bracketleft": return .bracketLeft
        case "bracketright": return .bracketRight
        case "backslash": return .backslash
        case "semicolon": return .semicolon
        case "quote": return .quote
        case "backquote": return .backquote
        case "comma": return .comma
        case "period": return .period
        case "slash": return .slash
        default:
            if lower.hasPrefix("f"), let n = Int(lower.dropFirst()), (1...24).contains(n) {
                return PhysicalKeyCode.from(.f(UInt8(n)))
            }
            return Key.named(trimmed).flatMap(PhysicalKeyCode.from)
        }
    }

    private static func parsePhysicalChord(_ raw: String) -> (code: PhysicalKeyCode, mods: Mods)? {
        #if os(macOS)
        let isMac = true
        #else
        let isMac = false
        #endif
        if let parsed = try? ParsedShortcut.parseOn(raw),
           let code = physicalKeyCode(forName: parsed.keyName) {
            let superHeld = (parsed.mods & ParsedShortcut.superBit) != 0
            let ctrlHeld = (parsed.mods & ParsedShortcut.ctrlBit) != 0
            let altHeld = (parsed.mods & ParsedShortcut.altBit) != 0
            let shiftHeld = (parsed.mods & ParsedShortcut.shiftBit) != 0
            let mods = Mods(
                shift: shiftHeld,
                ctrl: ctrlHeld || (!isMac && superHeld),
                alt: altHeld,
                cmd: superHeld,
                logo: superHeld
            )
            return (code, mods)
        }
        if let code = physicalKeyCode(forName: raw) {
            return (code, .none)
        }
        return nil
    }

    private static func scriptKeyBase(from e: [String: Any], name: String, mods: Mods) -> Character? {
        if let base = e["base"] as? String {
            return base.count == 1 ? base.first : nil
        }
        guard name.count == 1, !mods.shift, !mods.alt else { return nil }
        return name.lowercased().first
    }

    private static func parseGesturePhase(_ raw: String?) -> GesturePhase {
        switch raw?.lowercased() {
        case "began": return .began
        case "changed": return .changed
        case "ended": return .ended
        case "cancelled": return .cancelled
        default: return .changed
        }
    }

    /// Parses a `--script` JSON array (or `{"events": [...]}` object) into sorted `ScriptStep`s.
    public static func parseScript(jsonData: Data) throws -> [ScriptStep] {
        let raw = try JSONSerialization.jsonObject(with: jsonData, options: [])
        let items: [[String: Any]]
        if let arr = raw as? [[String: Any]] {
            items = arr
        } else if let dict = raw as? [String: Any], let arr = dict["events"] as? [[String: Any]] {
            items = arr
        } else {
            throw CocoaError(.coderReadCorrupt)
        }

        var out: [ScriptStep] = []
        for e in items {
            let t: Double
            if let rawT = e["t"], !(rawT is NSNull), !isJSONBool(rawT), let numT = rawT as? NSNumber {
                t = numT.doubleValue
            } else {
                t = 0.0
            }
            guard t.isFinite && t >= 0.0 && t <= maxScriptSeconds else {
                throw ToolingError.invalidArgument(
                    "a script event's \"t\" must be between 0 and \(Int(maxScriptSeconds)) seconds: \(t)"
                )
            }

            // `script.rs`: a per-event `"window"` switches the active window first (`d4cf8549d`).
            if let rawWindow = e["window"], !(rawWindow is NSNull) {
                guard let key = rawWindow as? String, !key.isEmpty else {
                    throw ToolingError.invalidArgument("a script event's \"window\" must be a non-empty window key string")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .selectWindow(key)))
                let switchOnly = e.keys.allSatisfy { k in
                    k == "t" || k == "window" || (k == "type" && (e[k] as? String) == "window")
                }
                if switchOnly { continue }
            }
            if (e["type"] as? String) == "window" {
                guard let key = (e["window"] as? String) ?? (e["key"] as? String), !key.isEmpty else {
                    throw ToolingError.invalidArgument("a \"window\" event needs a non-empty \"window\" or \"key\"")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .selectWindow(key)))
                continue
            }
            if let focused = e["focus"] as? Bool {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .windowFocus(focused)))
                continue
            }
            // `script.rs` (`da870c76f`): keyed focus without Tab-press counts.
            if let rawKey = e["focus_key"], !(rawKey is NSNull) {
                guard let key = rawKey as? String, !key.isEmpty else {
                    throw ToolingError.invalidArgument("a script event's \"focus_key\" must be a non-empty element key string")
                }
                let ring: Bool
                if let rawRing = e["ring"], !(rawRing is NSNull) {
                    guard isJSONBool(rawRing), let value = rawRing as? Bool else {
                        throw ToolingError.invalidArgument("a script event's \"ring\" must be a boolean")
                    }
                    ring = value
                } else {
                    ring = true
                }
                if let waitS = try parseWaitSeconds(from: e["wait_s"]) {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .awaitKey(key: key, waitS: waitS)))
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .focusKey(key: key, ring: ring)))
                continue
            }
            if let shortcutStr = e["shortcut"] as? String, let chord = Chord(parsing: shortcutStr) {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .shortcut(chord)))
                continue
            }
            if let physStr = e["physical"] as? String, let (code, physMods) = parsePhysicalChord(physStr) {
                let rep = (e["repeat"] as? Bool) ?? false
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physical(.key(key: code, mods: physMods, pressed: true, repeat: rep))))
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physical(.key(key: code, mods: physMods, pressed: false, repeat: false))))
                if physMods != .none {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physical(.modifiers(.none))))
                }
                continue
            }
            if let pasteStr = e["paste"] as? String {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .paste(ClipboardContent(pasteStr))))
                continue
            } else if let pasteObj = e["paste"] as? [String: Any] {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .paste(parseScriptPaste(from: pasteObj))))
                continue
            }
            if let reopen = e["reopen"] as? Bool, reopen {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .reopen))
                continue
            }
            if let powerStr = e["power"] as? String {
                let event: PowerEvent
                switch powerStr {
                case "sleep", "will-sleep", "will_sleep":
                    event = .willSleep
                case "wake", "did-wake", "did_wake":
                    event = .didWake(user: (e["user"] as? Bool) ?? true)
                case "dark-wake", "dark_wake":
                    event = .didWake(user: false)
                case "lock", "screen-locked", "screen_locked":
                    event = .screenLocked
                case "unlock", "screen-unlocked", "screen_unlocked":
                    event = .screenUnlocked
                default:
                    throw ToolingError.invalidArgument("unknown power event \"\(powerStr)\"; expected sleep, wake, dark-wake, lock, or unlock")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .power(event)))
                continue
            }
            if let closeReq = e["close_request"] as? Bool, closeReq {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .closeRequest))
                continue
            }
            if let quitRaw = e["quit_request"] {
                func parseQuitReason(_ s: String) throws -> QuitReason {
                    switch s {
                    case "user": return .user
                    case "session_end", "session-end": return .sessionEnd
                    case "unknown": return .unknown
                    default:
                        throw ToolingError.invalidArgument(
                            "unknown quit_request reason \"\(s)\"; expected user, session_end, or unknown"
                        )
                    }
                }
                if let quitReq = quitRaw as? Bool, quitReq {
                    if let reasonStr = e["reason"] as? String {
                        out.append(ScriptStep(
                            t: t,
                            position: .relative(0, 0),
                            action: .quitRequestWithReason(try parseQuitReason(reasonStr))
                        ))
                    } else {
                        out.append(ScriptStep(t: t, position: .relative(0, 0), action: .quitRequest))
                    }
                    continue
                }
                if let reasonStr = quitRaw as? String {
                    out.append(ScriptStep(
                        t: t,
                        position: .relative(0, 0),
                        action: .quitRequestWithReason(try parseQuitReason(reasonStr))
                    ))
                    continue
                }
            }
            if let openUrl = e["open_url"] as? String {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .openUrl(openUrl)))
                continue
            }
            if let openFilesRaw = e["open_files"] {
                guard let arr = openFilesRaw as? [Any] else {
                    throw ToolingError.invalidArgument("open_files needs an array of path strings, like [\"a.txt\"]")
                }
                let urls = try arr.map { item -> URL in
                    guard let s = item as? String else {
                        throw ToolingError.invalidArgument("open_files entries must be strings")
                    }
                    return URL(fileURLWithPath: s)
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .openFiles(urls)))
                continue
            }
            if let dragStr = e["drag_files"] as? String, dragStr == "leave" {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .dragFilesLeave))
                continue
            } else if let dragPaths = e["drag_files"] as? [String] {
                let pos = resolveScriptPosition(from: e)
                if case .key(let k) = pos, let waitS = try parseWaitSeconds(from: e["wait_s"]) {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .awaitKey(key: k, waitS: waitS)))
                }
                out.append(ScriptStep(t: t, position: pos, action: .dragFiles(dragPaths.map { URL(fileURLWithPath: $0) })))
                continue
            } else if let dragObj = e["drag_files"] as? [String: Any], let paths = dragObj["paths"] as? [String] {
                let innerPos = resolveScriptPosition(from: dragObj)
                let pos: ScriptStep.Position = if case .relative = innerPos { resolveScriptPosition(from: e) } else { innerPos }
                if case .key(let k) = pos, let waitS = try parseWaitSeconds(from: e["wait_s"] ?? dragObj["wait_s"]) {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .awaitKey(key: k, waitS: waitS)))
                }
                out.append(ScriptStep(t: t, position: pos, action: .dragFiles(paths.map { URL(fileURLWithPath: $0) })))
                continue
            }
            if let dropPaths = e["drop_files"] as? [String] {
                let pos = resolveScriptPosition(from: e)
                if case .key(let k) = pos, let waitS = try parseWaitSeconds(from: e["wait_s"]) {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .awaitKey(key: k, waitS: waitS)))
                }
                out.append(ScriptStep(t: t, position: pos, action: .dropFiles(dropPaths.map { URL(fileURLWithPath: $0) })))
                continue
            } else if let dropObj = e["drop_files"] as? [String: Any], let paths = dropObj["paths"] as? [String] {
                let innerPos = resolveScriptPosition(from: dropObj)
                let pos: ScriptStep.Position = if case .relative = innerPos { resolveScriptPosition(from: e) } else { innerPos }
                if case .key(let k) = pos, let waitS = try parseWaitSeconds(from: e["wait_s"] ?? dropObj["wait_s"]) {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .awaitKey(key: k, waitS: waitS)))
                }
                let urls = paths.map { URL(fileURLWithPath: $0) }
                let hover = try parseScriptSeconds(from: dropObj, key: "hover", default: 0.0)
                if hover > 0 {
                    out.append(ScriptStep(t: t, position: pos, action: .dragFiles(urls)))
                    out.append(ScriptStep(t: t + hover, position: pos, action: .dropFiles(urls)))
                } else {
                    out.append(ScriptStep(t: t, position: pos, action: .dropFiles(urls)))
                }
                continue
            }

            let pos = resolveScriptPosition(from: e)
            if case .key(let k) = pos, let waitS = try parseWaitSeconds(from: e["wait_s"]) {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .awaitKey(key: k, waitS: waitS)))
            }
            let mods = parseScriptMods(from: e)
            let button = PointerButton(rawValue: (e["button"] as? String) ?? "primary") ?? .primary
            let ty = (e["type"] as? String) ?? "tap"

            switch ty {
            case "move":
                out.append(ScriptStep(t: t, position: pos, action: .move))

            case "down":
                out.append(ScriptStep(t: t, position: pos, action: .move))
                out.append(ScriptStep(t: t, position: pos, action: .down(button, mods)))

            case "up":
                out.append(ScriptStep(t: t, position: pos, action: .up(button, mods)))

            case "secondary-click":
                let hold = try parseScriptSeconds(from: e, key: "hold", default: 0.08)
                out.append(ScriptStep(t: t, position: pos, action: .move))
                out.append(ScriptStep(t: t, position: pos, action: .down(.secondary, mods)))
                out.append(ScriptStep(t: t + hold, position: pos, action: .up(.secondary, mods)))

            case "tap", "click":
                let hold = try parseScriptSeconds(from: e, key: "hold", default: 0.08)
                out.append(ScriptStep(t: t, position: pos, action: .move))
                out.append(ScriptStep(t: t, position: pos, action: .down(button, mods)))
                out.append(ScriptStep(t: t + hold, position: .relative(0, 0), action: .up(button, mods)))

            case "double-click", "double-tap", "triple-click":
                let hold = try parseScriptSeconds(from: e, key: "hold", default: 0.06)
                let gap = max(hold + 0.01, try parseScriptSeconds(from: e, key: "gap", default: 0.15))
                let count = (ty == "triple-click") ? 3 : 2
                for k in 0..<count {
                    let start = t + gap * Double(k)
                    out.append(ScriptStep(t: start, position: pos, action: .move))
                    out.append(ScriptStep(t: start, position: pos, action: .down(.primary, mods)))
                    out.append(ScriptStep(t: start + hold, position: .relative(0, 0), action: .up(.primary, mods)))
                }

            case "drag":
                let rawDur = scriptDouble(e["dur"]) ?? 0.3
                let (dur, steps) = try gestureSteps(dur: rawDur, gesture: "drag")
                let toKey: String?
                if let rawTo = e["to"], !(rawTo is NSNull) {
                    let hasDx = e["dx"].map { !($0 is NSNull) } ?? false
                    let hasDy = e["dy"].map { !($0 is NSNull) } ?? false
                    if hasDx || hasDy {
                        throw ToolingError.invalidArgument("drag takes either \"to\" or \"dx\"/\"dy\", not both")
                    }
                    guard let key = rawTo as? String, !key.isEmpty else {
                        throw ToolingError.invalidArgument("drag \"to\" must be a non-empty element key")
                    }
                    toKey = key
                } else {
                    toKey = nil
                }
                let dx = (e["dx"] as? NSNumber)?.floatValue ?? 0
                let dy = (e["dy"] as? NSNumber)?.floatValue ?? 0
                out.append(ScriptStep(t: t, position: pos, action: .move))
                out.append(ScriptStep(t: t, position: pos, action: .down(button, mods)))
                for s in 1...steps {
                    let f = Float(s) / Float(steps)
                    let eased = f * f * (3.0 - 2.0 * f)
                    let stepPos: ScriptStep.Position = toKey.map { .toward($0, eased) } ?? .relative(dx * eased, dy * eased)
                    out.append(ScriptStep(
                        t: t + dur * Double(s) / Double(steps),
                        position: stepPos,
                        action: .move
                    ))
                }
                let endPos: ScriptStep.Position = toKey.map { .toward($0, 1.0) } ?? .relative(dx, dy)
                out.append(ScriptStep(t: t + dur + 0.02, position: endPos, action: .up(button, mods)))

            case "type":
                let text = (e["text"] as? String) ?? ""
                let every = try parseScriptSeconds(from: e, key: "every", default: 0.035)
                for (k, ch) in text.enumerated() {
                    let ev = KeyEvent(key: .text(String(ch)), mods: .none)
                    out.append(ScriptStep(t: t + every * Double(k), position: .relative(0, 0), action: .keyDown(ev)))
                }

            case "key", "key-up":
                let name = (e["name"] as? String) ?? ""
                let key: Key
                if mods.cmd, name.count == 1, let c = name.lowercased().first {
                    key = .command(c)
                } else if let named = Key.named(name) {
                    key = named
                } else {
                    continue
                }
                let kev = KeyEvent(key: key, mods: mods)
                let rep = (e["repeat"] as? Bool) ?? false
                if let codeStr = e["code"] as? String, let phys = physicalKeyCode(forName: codeStr) {
                    let base = scriptKeyBase(from: e, name: name, mods: mods)
                    if ty == "key-up" {
                        out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physicalKey(.key(key: phys, mods: mods, pressed: false, repeat: false), kev, base)))
                    } else {
                        out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physicalKey(.key(key: phys, mods: mods, pressed: true, repeat: rep), kev, base)))
                        out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physical(.key(key: phys, mods: mods, pressed: false, repeat: false))))
                    }
                } else if ty == "key-up" {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .keyUp(kev)))
                } else {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: rep ? .keyRepeat(kev) : .keyDown(kev)))
                }

            case "shortcut":
                if let chordStr = e["chord"] as? String, let chord = Chord(parsing: chordStr) {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .shortcut(chord)))
                }

            case "paste":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .paste(parseScriptPaste(from: e))))

            case "ime":
                if let endpoints = e["select"] as? [Int] {
                    guard endpoints.count == 2, endpoints[0] >= 0, endpoints[0] <= endpoints[1] else { continue }
                    let range = endpoints[0]..<endpoints[1]
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .ime(.select(range))))
                } else if let commit = e["commit"] as? String {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .ime(.commit(commit))))
                } else if let preedit = e["preedit"] as? String {
                    let cursorArr = e["cursor"] as? [Int]
                    let range: Range<Int>? = (cursorArr?.count == 2) ? (cursorArr![0]..<cursorArr![1]) : nil
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .ime(.preedit(ImePreedit(text: preedit, cursorUTF8: range)))))
                } else {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .ime(.cancel)))
                }

            case "reopen":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .reopen))

            case "open_url", "open-url":
                if let u = e["url"] as? String {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .openUrl(u)))
                }

            case "drag_files", "drag-files":
                if let paths = e["paths"] as? [String] {
                    out.append(ScriptStep(t: t, position: pos, action: .dragFiles(paths.map { URL(fileURLWithPath: $0) })))
                } else {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .dragFilesLeave))
                }

            case "drop_files", "drop-files":
                if let paths = e["paths"] as? [String] {
                    let urls = paths.map { URL(fileURLWithPath: $0) }
                    let hover = try parseScriptSeconds(from: e, key: "hover", default: 0.0)
                    if hover > 0 {
                        out.append(ScriptStep(t: t, position: pos, action: .dragFiles(urls)))
                        out.append(ScriptStep(t: t + hover, position: pos, action: .dropFiles(urls)))
                    } else {
                        out.append(ScriptStep(t: t, position: pos, action: .dropFiles(urls)))
                    }
                }

            case "menu-pick", "popup-pick":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .popupPick(e["id"] as? String)))

            case "menu-cancel", "popup-cancel":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .popupPick(nil)))

            case "pointer-motion":
                let dx = (e["dx"] as? NSNumber)?.floatValue ?? 0
                let dy = (e["dy"] as? NSNumber)?.floatValue ?? 0
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .pointerMotion(dx: dx, dy: dy)))

            case "file-dialog":
                let hasPath = e["path"].map { !($0 is NSNull) } ?? false
                let hasPaths = e["paths"].map { !($0 is NSNull) } ?? false
                if hasPath && hasPaths {
                    throw ToolingError.invalidArgument("file-dialog takes either \"path\" or \"paths\", not both")
                } else if hasPath {
                    guard let p = e["path"] as? String else {
                        throw ToolingError.invalidArgument("file-dialog \"path\" must be a string")
                    }
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .fileDialogAnswer(URL(fileURLWithPath: p))))
                } else if hasPaths {
                    guard let arr = e["paths"] as? [Any] else {
                        throw ToolingError.invalidArgument("file-dialog \"paths\" must be an array of strings")
                    }
                    let urls = try arr.map { item -> URL in
                        guard let p = item as? String else {
                            throw ToolingError.invalidArgument("file-dialog \"paths\" entries must be strings")
                        }
                        return URL(fileURLWithPath: p)
                    }
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .fileDialogFiles(urls)))
                } else {
                    throw ToolingError.invalidArgument("file-dialog needs a \"path\" or \"paths\" (file-dialog-cancel cancels)")
                }

            case "file-dialog-cancel":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .fileDialogAnswer(nil)))

            case "wheel":
                let dx = (e["dx"] as? NSNumber)?.floatValue ?? 0
                let dy = (e["dy"] as? NSNumber)?.floatValue ?? 0
                let phase = parseGesturePhase(e["phase"] as? String)
                if case .relative = pos {} else {
                    out.append(ScriptStep(t: t, position: pos, action: .move))
                }
                out.append(ScriptStep(t: t, position: pos, action: .wheel(WheelEvent(dx: dx, dy: dy, precise: e["precise"] as? Bool ?? true, phase: phase, mods: mods))))

            case "magnify", "rotate", "smart-magnify":
                if case .relative = pos {} else {
                    out.append(ScriptStep(t: t, position: pos, action: .move))
                }
                let phase = parseGesturePhase(e["phase"] as? String)
                let action: ScriptStep.Action
                switch ty {
                case "magnify":
                    let delta = (e["delta"] as? NSNumber)?.floatValue ?? 0
                    action = .magnify(MagnifyEvent(delta: delta, phase: phase))
                case "rotate":
                    let degrees = (e["degrees"] as? NSNumber)?.floatValue ?? 0
                    action = .rotate(RotateEvent(degrees: degrees, phase: phase))
                default:
                    action = .smartMagnify
                }
                out.append(ScriptStep(t: t, position: pos, action: action))

            case "scroll":
                let dx = (e["dx"] as? NSNumber)?.floatValue ?? 0
                let dy = (e["dy"] as? NSNumber)?.floatValue ?? 0
                let rawDur = scriptDouble(e["dur"]) ?? 0.2
                let (duration, steps) = try gestureSteps(dur: rawDur, gesture: "scroll")
                out.append(ScriptStep(t: t, position: pos, action: .move))
                var previous = Vec2.zero
                for index in 1...steps {
                    let fraction = Float(index) / Float(steps)
                    let distance = fraction * (2 - fraction)
                    let current = Vec2(dx * distance, dy * distance)
                    out.append(ScriptStep(
                        t: t + duration * Double(index) / Double(steps),
                        position: pos,
                        action: .scroll(dx: current.x - previous.x, dy: current.y - previous.y)
                    ))
                    previous = current
                }
                if e["fling"] as? Bool == true {
                    let vx = 2 * dx / Float(duration) * 0.25
                    let vy = 2 * dy / Float(duration) * 0.25
                    out.append(ScriptStep(t: t + duration + 0.0001, position: pos, action: .fling(vx: vx, vy: vy)))
                }

            case "fling":
                let vx = (e["vx"] as? NSNumber)?.floatValue ?? 0
                let vy = (e["v"] as? NSNumber)?.floatValue ?? (e["vy"] as? NSNumber)?.floatValue ?? 0
                out.append(ScriptStep(t: t, position: pos, action: .fling(vx: vx, vy: vy)))

            case "resize", "resize_delta":
                if ty == "resize_delta" || e["dw"] != nil || e["dh"] != nil || (e["w"] == nil && e["h"] == nil) {
                    let dw = (e["dw"] as? NSNumber)?.floatValue ?? 0
                    let dh = (e["dh"] as? NSNumber)?.floatValue ?? 0
                    let defaultDur: Double = (ty == "resize_delta") ? 0.01 : 0.3
                    let rawDur = scriptDouble(e["dur"]) ?? defaultDur
                    let (dur, steps) = try gestureSteps(dur: rawDur, gesture: "resize")
                    for s in 0...steps {
                        let f = Float(s) / Float(steps)
                        let eased = f * f * (3.0 - 2.0 * f)
                        out.append(ScriptStep(
                            t: t + dur * Double(s) / Double(steps),
                            position: .relative(0, 0),
                            action: .resizeDelta(dw: dw * eased, dh: dh * eased)
                        ))
                    }
                } else {
                    let w = (e["w"] as? NSNumber)?.floatValue ?? 800
                    let h = (e["h"] as? NSNumber)?.floatValue ?? 600
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .resize(Vec2(w, h))))
                }

            case "wait":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .move))

            case "mark":
                let markName = (e["name"] as? String) ?? ""
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .mark(markName)))

            default:
                break
            }
        }

        out.sort { $0.t < $1.t }
        return out
    }

    /// Runs `spec` deterministically under `args`, writing `--snap`, `--tree`, `--frames`, and `--strip` files if specified.
    @discardableResult
    public static func run<State>(
        _ spec: AppSpec<State>,
        args: ToolingArgs,
        chrome: Chrome = .standard,
        windowKey: String = "main",
        availableWindows: [String] = ["main"],
        shortcutRegistry: ShortcutRegistry? = nil
    ) throws -> Output {
        if RuneMultiWindow.openedScope == nil {
            return try RuneMultiWindow.withOpenedScope {
                try run(spec, args: args, chrome: chrome, windowKey: windowKey, availableWindows: availableWindows, shortcutRegistry: shortcutRegistry)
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
        chrome: Chrome = .standard,
        customTitlebar: Titlebar? = nil,
        windowKey: String = "main",
        availableWindows: [String] = ["main"],
        onReady: ((WindowHandle) -> Void)? = nil,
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
        onOpenFiles: ((inout State, [URL], inout Tx) -> Void)? = nil,
        onQuit: ((inout State, inout Tx) -> Void)? = nil,
        onReopen: ((inout State, Bool, inout Tx) -> Bool)? = nil,
        onOpenUrl: ((inout State, String, inout Tx) -> Void)? = nil,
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
            onOpenFiles: onOpenFiles,
            shortcutRegistry: shortcutRegistry,
            extraConfigure: { runtime, waker in
                runtime.fitHeight = fitContentHeight
                runtime.windowResting = true
                runtime.onQuit = onQuit
                runtime.onReopen = onReopen
                runtime.onOpenUrl = onOpenUrl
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
        if !app.childWindows.isEmpty {
            var rootApp = app
            rootApp.childWindows = []
            var rootSpec = AppWindowSpec.fromApp("main", rootApp)
            rootSpec.childWindows = app.childWindows
            return try RuneMultiWindow.runHeadless([rootSpec.boxed()], args: effectiveArgs)
        }
        let resolvedChrome = app.customTitlebar?.macChrome(app.chromeStyle) ?? app.chromeStyle
        let reports: FrameReports<State>? = (app.onFrameEncodedHook != nil || app.onFrameDrawnHook != nil || app.onFrameInspectHook != nil)
            ? FrameReports<State>(
                onFrameEncoded: app.onFrameEncodedHook,
                onFrameDrawn: app.onFrameDrawnHook,
                onInspectDrawn: app.onFrameInspectHook,
                drawnInterval: 0.0,
                windowKey: "main"
            )
            : nil
        return try runWithHooks(
            spec: app.intoSpec(),
            args: effectiveArgs,
            chrome: resolvedChrome,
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
            onPower: app.onPowerHook,
            onCloseRequest: app.onCloseRequestHook,
            onQuitRequest: app.onQuitRequestHook,
            onQuitRequestWithReason: app.onQuitRequestWithReasonHook,
            onOpenFiles: app.onOpenFilesHook,
            shortcutRegistry: shortcutRegistry,
            extraConfigure: { runtime, _ in
                runtime.fontSmoothing = app.fontSmoothingMode
                runtime.textDisplayPolicy = app.textDisplayPolicyValue
                if let info = app.displayRenderingInfoValue {
                    _ = runtime.setDisplayRenderingInfo(info)
                }
                runtime.onKeyCapture = app.onKeyCaptureHook
                runtime.onPopupMenu = app.onPopupMenuHook
                runtime.onFocus = app.onFocusHook
                runtime.onModifiers = app.onModifiersHook
                runtime.onVisibility = app.onVisibilityHook
                runtime.onIme = app.onImeHook
                runtime.onClose = app.onCloseHook
                runtime.onQuit = app.onQuitHook
                runtime.turnScope = app.turnScopeHook
                runtime.onReopen = app.onReopenHook
                runtime.onOpenUrl = app.onOpenUrlHook
                runtime.tabVisitsControls = app.tabVisitsControlsEnabled
                runtime.fitHeight = app.isFitContentHeight
                runtime.windowResting = true
                AppRuntimeConfigurer.configureShortcuts(
                    runtime: runtime,
                    entries: app.globalShortcuts,
                    allowUnmodified: app.allowUnmodifiedShortcutsEnabled,
                    sharedHandle: app.sharedHandle
                )
                if let pg = app.playgroundHost {
                    let spec = app.intoSpec()
                    pg.bindScenes(spec.scenes, sceneOrder: spec.sceneOrder, view: app.view)
                    runtime.playgroundHost = pg
                }
            }
        )
    }

    internal static func registerFonts(_ fonts: [Data]) {
        #if canImport(CoreText) && canImport(CoreGraphics)
        var changed = false
        for data in fonts {
            guard let provider = CGDataProvider(data: data as CFData),
                  let cgFont = CGFont(provider) else { continue }
            if CTFontManagerRegisterGraphicsFont(cgFont, nil) { changed = true }
        }
        if changed { FontFamiliesRegistry.bumpEpoch() }
        #elseif canImport(CRuneDesktopText)
        DesktopAppFonts.shared.register(fonts)
        #endif
    }

    private typealias CapturedHeadlessFrame = (refScene: RefScene?, renderFrame: RenderFrame?, surfaces: [RefSurfaceDraw])

    private enum HeadlessPrepareResult<State> {
        case early(Output)
        case prepared(HeadlessRunPrepared<State>)
    }

    private final class HeadlessRunPrepared<State> {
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
        let settleReady: (() -> Bool)?
        let settleTimeoutSeconds: Double
        let onPower: ((inout State, PowerEvent, inout Tx) -> Void)?
        let onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?
        let onQuitRequest: ((inout State, QuitReason, inout Tx) -> QuitResponse)?
        let onOpenFiles: ((inout State, [URL], inout Tx) -> Void)?
        let standardError: FileHandle

        let steps: [ScriptStep]
        let initialPublishedRun: HeadlessRun
        let wakeSignal: HeadlessWakeSignal
        let vp: Vec2
        let isDark: Bool
        let runtime: Runtime<State>
        let shortcutGuard: ShortcutGuard?
        let limits: ((Float, Float), (Float, Float)?)
        let surfaceW: Int
        let surfaceH: Int
        let gpu: OffscreenGPURenderer?
        let cpuBoot: CpuBootCapture?
        let devKey: DeviceKey
        var lastCompositedTime: Double?
        let marks: [String: Double]
        let resolvedAtTime: Double?
        let resolvedStartTime: Double
        let fps: Double
        let treeFrames: [(frame: Int, index: Int)]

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
            onQuitRequest: ((inout State, QuitReason, inout Tx) -> QuitResponse)?,
            onOpenFiles: ((inout State, [URL], inout Tx) -> Void)?,
            standardError: FileHandle,
            steps: [ScriptStep],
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
            marks: [String: Double],
            resolvedAtTime: Double?,
            resolvedStartTime: Double,
            fps: Double,
            treeFrames: [(frame: Int, index: Int)]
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
            self.onQuitRequest = onQuitRequest
            self.onOpenFiles = onOpenFiles
            self.standardError = standardError
            self.steps = steps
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
            self.marks = marks
            self.resolvedAtTime = resolvedAtTime
            self.resolvedStartTime = resolvedStartTime
            self.fps = fps
            self.treeFrames = treeFrames
        }

        func close() {
            shortcutGuard?.close()
            if let appShared {
                AppMenuBridge.markRunning(appShared, running: false, headless: false)
            }
        }

        func drainSharedUpdates(at now: Double) {
            shortcutGuard?.drain()
            if let appShared {
                _ = if let shortcutGuard {
                    shortcutGuard.withReceiving {
                        appShared.applyStateUpdates(to: runtime, at: now)
                    }
                } else {
                    appShared.applyStateUpdates(to: runtime, at: now)
                }
            }
        }

        @inline(never)
        func captureFrame(at now: Double) throws -> CapturedHeadlessFrame {
            if let gpu {
                return (nil, try gpu.frame(runtime, at: now), [])
            }
            let scene = runtime.frame(at: now)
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
        func renderAndReport(_ cap: CapturedHeadlessFrame, at now: Double, reportEncoded: Bool = true) throws -> Frame {
            let commitsBefore = runtime.viewCommitCount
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
                    updateMilliseconds: 0.0,
                    srgbBlend: runtime.srgbBlend,
                    runtime: runtime,
                    device: gpu?.metal.device,
                    commandQueue: gpu?.metal.commandQueue,
                    pixelFormat: runtime.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb,
                    renderer: gpu?.metal,
                    drawUI: { [self] in
                        drawCount += 1
                        rendered = try? renderCaptured(cap)
                    }
                )
                #else
                let compFrame = CompositorFrame<State>(
                    deviceKey: devKey,
                    pixelSize: (surfaceW, surfaceH),
                    dt: dt,
                    updateMilliseconds: 0.0,
                    srgbBlend: runtime.srgbBlend,
                    runtime: runtime,
                    drawUI: { [self] in
                        drawCount += 1
                        rendered = try? renderCaptured(cap)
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
                return try renderCaptured(cap)
            }()
            if reportEncoded, let reports {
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
                    frameMs: 0.0,
                    updateMs: 0.0,
                    encodeMs: 0.0,
                    committed: runtime.viewCommitCount != commitsBefore,
                    primitives: primCount,
                    glyphs: glyphCount,
                    animating: runtime.isAnimating,
                    compositorAnimating: compositor?.isAnimating ?? false,
                    drawCount: drawCount,
                    compositorSummary: compositor?.summary(),
                    at: now,
                    window: reports.windowKey ?? windowKey,
                    started: now,
                    refreshHz: args.fps
                )
                reports.record(encoded)
                runtime.updateIf(at: now) { s, tx in
                    reports.flush(state: &s, tx: &tx, at: now, force: true)
                }
                reports.inspect(runtime)
            }
            return outFrame
        }
    }

    internal static func runWithHooks<State>(
        spec: AppSpec<State>,
        args: ToolingArgs,
        chrome: Chrome = .standard,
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
        onOpenFiles: ((inout State, [URL], inout Tx) -> Void)? = nil,
        shortcutRegistry: ShortcutRegistry? = nil,
        standardError: FileHandle = .standardError,
        extraConfigure: ((Runtime<State>, Waker) -> Void)? = nil
    ) throws -> Output {
        let effectiveOnQuitRequest: ((inout State, QuitReason, inout Tx) -> QuitResponse)? =
            onQuitRequestWithReason ?? onQuitRequest.map { hook in
                { state, _, tx in hook(&state, &tx) }
            }
        switch try prepareHeadlessRun(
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
            onOpenFiles: onOpenFiles,
            shortcutRegistry: shortcutRegistry,
            standardError: standardError,
            extraConfigure: extraConfigure
        ) {
        case .early(let out):
            return out
        case .prepared(let ctx):
            defer { ctx.close() }
            try attachPlaygroundIfNeeded(ctx)
            return try executePreparedHeadlessRun(ctx)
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
        onOpenFiles: ((inout State, [URL], inout Tx) -> Void)?,
        shortcutRegistry: ShortcutRegistry?,
        standardError: FileHandle,
        extraConfigure: ((Runtime<State>, Waker) -> Void)?
    ) throws -> HeadlessPrepareResult<State> {
        try args.checkCaptureArguments()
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
        if let requestedWindow = args.windowName, !availableWindows.contains(requestedWindow) {
            throw ToolingError.unknownWindow(name: requestedWindow, available: availableWindows)
        }
        #if !os(WASI)
        // Allow a sampling profiler to attach before the configured run starts.
        if args.htmlPath == nil,
           let setting = ProcessInfo.processInfo.environment["RUNE_HEADLESS_WAIT"],
           let seconds = Double(setting),
           let bounded = Self.boundedDurationSeconds(seconds), bounded > 0 {
            Thread.sleep(forTimeInterval: bounded)
        }
        #endif
        if args.listScenes {
            for name in spec.scenes.keys.sorted() {
                print(name)
            }
            return .early(Output(finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]), treeJSON: Data("{}".utf8)))
        }
        if let htmlPath = args.htmlPath {
            registerFonts(spec.fonts)
            _ = try ToolingHTML.exportToFile(
                spec: spec,
                outputPath: htmlPath,
                widths: args.htmlWidths,
                height: args.viewportOverride?.y,
                scale: args.pixelScale,
                dark: args.darkOverride ?? spec.dark ?? true,
                fitHeight: fitContentHeight,
                document: webDocument,
                templatePath: args.htmlTemplatePath,
                sceneName: args.sceneName
            )
            let vp = args.viewportOverride ?? spec.size
            let w = max(1, Int((vp.x * args.pixelScale).rounded()))
            let h = max(1, Int((vp.y * args.pixelScale).rounded()))
            return .early(Output(
                finalFrame: Frame(width: w, height: h, rgba: [UInt8](repeating: 0, count: w * h * 4)),
                treeJSON: Data("{}".utf8),
                windowKeys: availableWindows
            ))
        }

        registerFonts(spec.fonts)

        // Load script steps upfront so `HeadlessRun.current` is populated before `spec.makeState()`.
        var steps: [ScriptStep] = []
        if let scriptArg = args.scriptArg {
            let data: Data
            let trimmed = scriptArg.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") {
                data = Data(trimmed.utf8)
            } else {
                data = try Data(contentsOf: URL(fileURLWithPath: scriptArg))
            }
            steps = try parseScript(jsonData: data)
        }

        let initialPublishedRun = HeadlessRun(
            scriptPath: args.scriptArg,
            events: steps.map(Self.headlessEvent(from:)),
            scale: args.pixelScale,
            fps: Float(args.fps),
            size: args.viewportOverride ?? spec.size,
            start: args.startTime,
            frames: args.frameCount ?? 1,
            end: steps.last?.t ?? 0.0,
            desktopPath: args.desktopPath
        )
        HeadlessRun.publish(initialPublishedRun)

        var initTx = Tx()
        // `App::into_parts` (`da870c76f`): `sceneHover`/`sceneFocus` recorded by the scene or the
        // initial state apply after the first layout.
        let (initialState, sceneSetup) = withSceneSetup {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) {
                var s = spec.makeState()
                if let sceneName = args.sceneName, let applyScene = spec.scenes[sceneName] {
                    applyScene(&s, &initTx)
                }
                return s
            }
        }

        let wakeSignal = HeadlessWakeSignal()
        let waker = Waker { wakeSignal.notify() }
        var vp = args.viewportOverride ?? spec.size
        let isDark = args.darkOverride ?? spec.dark ?? true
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
        runtime.windowTitle = spec.title
        runtime.srgbBlend = spec.srgbBlend
        runtime.poll = spec.poll
        runtime.onAppFileDrop = spec.onFileDrop
        runtime.onFileDrop = spec.onFileDropPhase
        runtime.shortcutRegistry = shortcutRegistry
        // The capture presets (`RUNE_CONTRAST`, `RUNE_INCREASE_CONTRAST`), never the machine's own
        // settings, so a headless snap shows an app in a contrast theme or under Increase Contrast (#981).
        runtime.applyCapturePresets()
        if args.tracePath != nil {
            runtime.traceChannels = [:]
        }
        runtime.applyTx(initTx, at: 0.0, markDirtyIfNotLiveOnly: false)
        extraConfigure?(runtime, waker)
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
        runtime.hotSetup = spec.setup
        runtime.mergeSceneSetup(sceneSetup)
        let ((), setupSceneSetup) = withSceneSetup {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) {
                spec.setup?(waker)
            }
        }
        runtime.mergeSceneSetup(setupSceneSetup)
        shortcutGuard?.drain()
        if let appShared {
            _ = if let shortcutGuard {
                shortcutGuard.withReceiving {
                    appShared.applyStateUpdates(to: runtime, at: 0.0)
                }
            } else {
                appShared.applyStateUpdates(to: runtime, at: 0.0)
            }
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
            let gpu = try OffscreenGPURenderer.selected(for: args)
            let cpuBoot = try args.cpuBootDirectory.map { directory in
                guard let gpu else { throw OffscreenRenderError.unavailable("--cpu-boot needs an offscreen GPU") }
                // Both painters must see the children of a cached layer, including on replay.
                try gpu.setLayerCacheBudget(0)
                return try CpuBootCapture(directory: directory, threads: args.cpuBootThreads, adapter: gpu.adapter,
                                          atlas: runtime.textSystem.glyphAtlas)
            }
            let devKey = gpu?.deviceKey ?? DeviceKey(rawValue: 0)

            // Collect script marks and resolve `--at mark:...` / `--start mark:...` / `--tree-at`
            var marks: [String: Double] = [:]
            for step in steps {
                if case .mark(let name) = step.action, !name.isEmpty {
                    marks[name] = step.t
                }
            }
            let resolvedAtTime: Double? = try {
                if let expr = args.atMarkExpr {
                    return try ToolingArgs.resolveMarkTime(expr, marks: marks)
                }
                if let m = args.atMark {
                    guard let base = marks[m.name] else {
                        throw ToolingError.unknownMark(name: m.name, known: Array(marks.keys).sorted())
                    }
                    return max(0.0, base + m.offset)
                }
                return args.atTime
            }()
            let resolvedStartTime: Double = try {
                if let expr = args.startMarkExpr {
                    return try ToolingArgs.resolveMarkTime(expr, marks: marks)
                }
                if let m = args.startMark {
                    guard let base = marks[m.name] else {
                        throw ToolingError.unknownMark(name: m.name, known: Array(marks.keys).sorted())
                    }
                    return max(0.0, base + m.offset)
                }
                return args.startTime
            }()
            let fps = max(1.0, args.fps)
            let treeFrames: [(frame: Int, index: Int)] = try args.treeAt.enumerated().map { idx, specTime in
                let t: Double
                switch specTime {
                case .seconds(let sec):
                    t = sec
                case .mark(let expr):
                    t = try ToolingArgs.resolveMarkTime(expr, marks: marks)
                }
                return (frame: max(0, Int((t * fps).rounded())), index: idx)
            }

            return .prepared(HeadlessRunPrepared(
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
                settleReady: settleReady,
                settleTimeoutSeconds: settleTimeoutSeconds,
                onPower: onPower,
                onCloseRequest: onCloseRequest,
                onQuitRequest: onQuitRequest,
                onOpenFiles: onOpenFiles,
                standardError: standardError,
                steps: steps,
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
                marks: marks,
                resolvedAtTime: resolvedAtTime,
                resolvedStartTime: resolvedStartTime,
                fps: fps,
                treeFrames: treeFrames
            ))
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
        _ = try PlaygroundAttach.attach(
            runtime: ctx.runtime,
            host: pg,
            scenes: ctx.spec.scenes,
            sceneOrder: ctx.spec.sceneOrder,
            makeState: ctx.spec.makeState,
            open: ctx.args.playgroundName,
            openRequested: true,
            variant: ctx.args.playgroundVariant,
            windowed: false
        )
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
        let settleReady = ctx.settleReady
        let settleTimeoutSeconds = ctx.settleTimeoutSeconds
        let onPower = ctx.onPower
        let onCloseRequest = ctx.onCloseRequest
        let onQuitRequest = ctx.onQuitRequest
        let onOpenFiles = ctx.onOpenFiles
        let standardError = ctx.standardError
        let steps = ctx.steps
        let initialPublishedRun = ctx.initialPublishedRun
        let wakeSignal = ctx.wakeSignal
        let vp = ctx.vp
        let isDark = ctx.isDark
        let runtime = ctx.runtime
        let limits = ctx.limits
        let surfaceW = ctx.surfaceW
        let surfaceH = ctx.surfaceH
        let gpu = ctx.gpu
        let cpuBoot = ctx.cpuBoot
        let marks = ctx.marks
        let resolvedAtTime = ctx.resolvedAtTime
        let resolvedStartTime = ctx.resolvedStartTime
        let fps = ctx.fps
        let treeFrames = ctx.treeFrames
        func drainSharedUpdates(at now: Double) { ctx.drainSharedUpdates(at: now) }
        func captureFrame(at now: Double) throws -> CapturedHeadlessFrame { try ctx.captureFrame(at: now) }
        func renderAndReport(_ cap: CapturedHeadlessFrame, at now: Double, reportEncoded: Bool = true) throws -> Frame {
            try ctx.renderAndReport(cap, at: now, reportEncoded: reportEncoded)
        }

        let dumpDir = args.outDir ?? args.framesDir
        let videoEncoder: ToolingVideoEncoder? = try args.videoPath.map {
            try ToolingVideoEncoder(outputPath: $0, width: surfaceW, height: surfaceH, fps: args.fps)
        }
        let traceWriter: ToolingTraceWriter? = args.tracePath.map {
            ToolingTraceWriter(path: $0, viewport: vp, fps: args.fps, scale: args.pixelScale, traceAll: args.traceAll)
        }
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
        var screencastKeycaps = Keycaps()
        var pointerRipples: [(x: Float, y: Float, t: Double)] = []
        func applyInputOverlay(_ frame: Frame, at simT: Double) -> Frame {
            var out = frame
            if args.showPointer {
                out = Self.paintPointerRipples(out, scale: args.pixelScale, presses: pointerRipples, at: simT)
            }
            if let corner = args.keysCorner {
                let caps = screencastKeycaps.visible(at: simT)
                if !caps.isEmpty {
                    let darkCaps = args.keysThemeDark ?? runtime.backdropDark() ?? isDark
                    out = Self.paintKeycapsOverlay(out, scale: args.pixelScale, caps: caps, corner: corner, dark: darkCaps)
                }
            }
            return out
        }

        func applyChromeOverlay(_ frame: Frame, at simT: Double = runtime.currentTime, lights: [[Float]]? = nil) -> Frame {
            let withInput = applyInputOverlay(frame, at: simT)
            guard let activeLights = lights ?? currentChromeLights() else { return withInput }
            return Self.paintTrafficLights(withInput, scale: args.pixelScale, lights: activeLights)
        }

        var windowFrameMove: WindowFrameMove? = nil
        var currentOuterFrame: [Float] = [0, 0, vp.x, vp.y]
        var scriptedResizeFrom: Vec2 = vp
        func stepWindowFrame(at now: Double) {
            if case .moving(let anim, _, _) = windowFrameMove {
                let (pos, _) = anim.sample(at: now)
                let snapped = WindowFrame.snap(pos, scale: args.pixelScale)
                let w = max(1.0, snapped[2])
                let h = max(1.0, snapped[3])
                currentOuterFrame = [snapped[0], snapped[1], w, h]
                runtime.stepViewport(Vec2(w, h), pixelScale: args.pixelScale)
                if anim.isDone(at: now) {
                    windowFrameMove = nil
                }
            }
        }
        func applyPendingWindowFrame(at now: Double) {
            guard let req = runtime.takeWindowFrameRequest() else { return }
            guard let reqSize = req.size else { return }
            let clamped = WindowFrame.clampSize(reqSize, min: limits.0, max: limits.1)
            let from: [Float] = [0, 0, runtime.viewport.x, runtime.viewport.y]
            let snappedTarget = WindowFrame.snap([0, 0, clamped.0, clamped.1], scale: args.pixelScale)
            if req.animate, let spring = req.spring {
                let prev = WindowFrameMove.takeMoving(&windowFrameMove)
                let anim = WindowFrameAnim.retarget(
                    previous: prev,
                    spring: spring,
                    now: now,
                    from: from,
                    to: snappedTarget
                )
                windowFrameMove = .moving(anim, origin: (0, 0))
            } else {
                currentOuterFrame = snappedTarget
                windowFrameMove = nil
                runtime.stepViewport(
                    Vec2(max(1.0, snappedTarget[2]), max(1.0, snappedTarget[3])),
                    pixelScale: args.pixelScale
                )
            }
        }

        let motionEnvironment = ProcessInfo.processInfo.environment
        let motionPath = motionEnvironment["RUNE_MOTION_GATE"]
        let motion = motionPath.map { _ in MotionGateSampler(runtime: runtime, hz: max(1, args.fps)) }

        // Mount at the origin of the virtual clock so scripted events reach the
        // initial layout before the clock advances to the requested capture.
        var lastCaptured = try captureFrame(at: 0)
        if runtime.hasPendingWindowFrame {
            _ = runtime.takeFitWindowHeld()
            applyPendingWindowFrame(at: 0)
        }
        if runtime.viewport != vp {
            lastCaptured = try captureFrame(at: 0)
        }
        var capturedStripFrames: [Frame] = []
        var dumpedFrameCount = 0
        var didFireReady = false
        var lastRenderedLoopFrame: Frame? = nil
        var capturedSnapTreeData: Data? = nil
        var writtenTreeAtPaths: [String] = []
        var settleOutcome: SettleOutcome? = nil
        var frameCpuSamples: [Double] = []
        var chromeOverlaps: [String] = []
        var recordedChromeOverlaps = false

        func runSettlePasses(at animNow: Double) throws {
            settleOutcome = nil
            var passes = 0
            while passes < Self.settlePasses && (runtime.hasPendingCommit || runtime.hasPendingActions) {
                lastCaptured = try captureFrame(at: animNow)
                passes += 1
            }
            if let settleReady {
                let startNs = RuneExecutionContext.uptimeNanoseconds
                if settleReady() {
                    settleOutcome = SettleOutcome(ready: true, timedOut: false, waitMs: 0.0)
                } else {
                    let timeoutNs = UInt64(max(0.0, settleTimeoutSeconds) * 1_000_000_000.0)
                    let deadlineNs = startNs &+ timeoutNs
                    while true {
                        let nowNs = RuneExecutionContext.uptimeNanoseconds
                        if nowNs < deadlineNs {
                            let remaining = Double(deadlineNs - nowNs) / 1_000_000_000.0
                            wakeSignal.wait(timeout: min(remaining, 0.002))
                        }
                        drainSharedUpdates(at: animNow)
                        let readyBefore = settleReady()
                        lastCaptured = try captureFrame(at: animNow)
                        var extraPasses = 0
                        while extraPasses < Self.settlePasses && (runtime.hasPendingCommit || runtime.hasPendingActions) {
                            lastCaptured = try captureFrame(at: animNow)
                            extraPasses += 1
                        }
                        if readyBefore {
                            let elapsedMs = Double(RuneExecutionContext.uptimeNanoseconds - startNs) / 1_000_000.0
                            settleOutcome = SettleOutcome(ready: true, timedOut: false, waitMs: elapsedMs)
                            break
                        }
                        if settleReady() {
                            drainSharedUpdates(at: animNow)
                            lastCaptured = try captureFrame(at: animNow)
                            var finalPasses = 0
                            while finalPasses < Self.settlePasses && (runtime.hasPendingCommit || runtime.hasPendingActions) {
                                lastCaptured = try captureFrame(at: animNow)
                                finalPasses += 1
                            }
                            let elapsedMs = Double(RuneExecutionContext.uptimeNanoseconds - startNs) / 1_000_000.0
                            settleOutcome = SettleOutcome(ready: true, timedOut: false, waitMs: elapsedMs)
                            break
                        }
                        if RuneExecutionContext.uptimeNanoseconds >= deadlineNs {
                            let elapsedMs = Double(RuneExecutionContext.uptimeNanoseconds - startNs) / 1_000_000.0
                            standardError.write(Data(String(format: "rune: --settle timed out after %.1f ms waiting for settle_ready (capture may be incomplete)\n", elapsedMs).utf8))
                            settleOutcome = SettleOutcome(ready: false, timedOut: true, waitMs: elapsedMs)
                            break
                        }
                    }
                }
            }
        }

        func writeTreeData(_ data: Data, to filePath: String) throws {
            let url = URL(fileURLWithPath: filePath)
            let dir = url.deletingLastPathComponent()
            if !dir.path.isEmpty {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try data.write(to: url, options: .runeOutput)
        }

        var selectedSnapshot: Frame?
        let needsLoop = cpuBoot != nil || motion != nil || !steps.isEmpty
            || resolvedAtTime != nil
            || args.durationOverride != nil
            || args.durationAuto
            || args.frameCount != nil
            || (resolvedAtTime ?? 0.0) > 0.0
            || dumpDir != nil
            || args.stripPath != nil
            || args.tracePath != nil
            || args.videoPath != nil
            || !treeFrames.isEmpty
            || args.settle
        var reportedInLoop = false

        if needsLoop {
            let dt = 1.0 / fps
            let startFrame = max(0, Int((resolvedStartTime * fps).rounded()))
            let lastEventTime = steps.last?.t ?? 0.0
            let endMarkOrTail = marks["end"] ?? (lastEventTime + 1.0)
            let autoFrameCount = max(0, Int((endMarkOrTail * fps).rounded()) - startFrame) + 1
            let hasOutput = dumpDir != nil || args.videoPath != nil
            let targetOutputFrames: Int? = {
                if let n = args.frameCount { return n }
                if let d = args.durationOverride { return max(1, Int((d * fps).rounded())) }
                if args.durationAuto || hasOutput { return autoFrameCount }
                return nil
            }()
            let snapT: Double = resolvedAtTime ?? {
                if let count = targetOutputFrames, count > 0 {
                    return Double(startFrame + count - 1) * dt
                }
                return steps.isEmpty ? 0.0 : (lastEventTime + 1.0)
            }()
            let snapFrame = max(0, Int((snapT * fps).rounded()))
            let lastOutputFrame = startFrame + max(1, targetOutputFrames ?? 1) - 1
            let maxTreeFrame = treeFrames.map(\.frame).max() ?? 0
            let lastFrame = max(max(snapFrame, lastOutputFrame), maxTreeFrame)
            initialPublishedRun.start = resolvedStartTime
            initialPublishedRun.frames = targetOutputFrames ?? max(1, lastFrame + 1)
            initialPublishedRun.end = endMarkOrTail
            let maxSimTime = Double(lastFrame) * dt + dt * 0.25

            var simStep = 0
            var simTime: Double = 0.0
            var stepCursor = 0
            var lastDown = Vec2.zero
            var dragTarget: Vec2? = nil
            var frameIndex = 0
            let dumpStride = max(1, args.stripEvery ?? 1)
            #if !os(WASI)
            let wallStart = Date()
            #endif

            if args.stripPath != nil, !args.cropRects.isEmpty {
                let frameW = max(1, Int((vp.x * args.pixelScale).rounded()))
                let frameH = max(1, Int((vp.y * args.pixelScale).rounded()))
                _ = try Self.cropsPx(args.cropRects, scale: args.pixelScale, frameWidth: frameW, frameHeight: frameH)
            }
            if let dumpDir {
                try FileManager.default.createDirectory(atPath: dumpDir, withIntermediateDirectories: true)
            }

            while simTime <= maxSimTime || (targetOutputFrames != nil && dumpedFrameCount < (targetOutputFrames ?? 0)) {
                #if !os(WASI)
                if args.realtime {
                    guard let boundedSim = Self.boundedDurationSeconds(simTime) else {
                        throw ToolingError.invalidArgument("--realtime frame \(simStep): \(simTime) s is beyond the clock")
                    }
                    let deadline = wallStart.addingTimeInterval(boundedSim)
                    while true {
                        let remaining = deadline.timeIntervalSinceNow
                        if remaining <= 0 { break }
                        if wakeSignal.wait(timeout: remaining) {
                            drainSharedUpdates(at: runtime.currentTime)
                        }
                    }
                }
                #endif
                let fillNsBeforeUpdate = cpuBoot.map { _ in runtime.textSystem.glyphAtlas.outlineFillStats.elapsedNs } ?? 0
                var frameClockStart = RuneExecutionContext.uptimeNanoseconds
                while stepCursor < steps.count && steps[stepCursor].t <= simTime + 1e-6 {
                    let s = steps[stepCursor]
                    stepCursor += 1
                    if case let .awaitKey(waitKey, waitS) = s.action {
                        if runtime.find(waitKey) == nil {
                            let startWaitNs = RuneExecutionContext.uptimeNanoseconds
                            let deadlineWaitNs = try Self.waitUntil(startNs: startWaitNs, seconds: waitS)
                            while true {
                                drainSharedUpdates(at: runtime.currentTime)
                                lastCaptured = try captureFrame(at: runtime.currentTime)
                                if runtime.find(waitKey) != nil {
                                    break
                                }
                                let nowNs = RuneExecutionContext.uptimeNanoseconds
                                if nowNs >= deadlineWaitNs {
                                    throw ToolingError.invalidArgument("script: no element with key \"\(waitKey)\" after \(waitS) s")
                                }
                                let remaining = Double(deadlineWaitNs - nowNs) / 1_000_000_000.0
                                wakeSignal.wait(timeout: min(remaining, 0.02))
                            }
                            frameClockStart = RuneExecutionContext.uptimeNanoseconds
                        }
                        continue
                    }

                    if let motion {
                        switch s.action {
                        case .mark, .selectWindow: break
                        default: motion.input("script")
                        }
                    }
                    if case .down = s.action {
                        dragTarget = nil
                    }

                    let resolvedPos: Vec2
                    switch s.position {
                    case .key(let k):
                        resolvedPos = try runtime.findShown(k)
                    case let .toward(k, fraction):
                        if dragTarget == nil {
                            dragTarget = try runtime.findShown(k)
                        }
                        let target = dragTarget ?? lastDown
                        resolvedPos = Vec2(
                            lastDown.x + (target.x - lastDown.x) * fraction,
                            lastDown.y + (target.y - lastDown.y) * fraction
                        )
                    case let .xy(x, y):
                        let zoom = runtime.zoom()
                        resolvedPos = Vec2(x / zoom, y / zoom)
                    case .relative where s.action.usesCurrentPointer:
                        resolvedPos = runtime.pointer() ?? .zero
                    case let .relative(dx, dy):
                        resolvedPos = Vec2(lastDown.x + dx, lastDown.y + dy)
                    }

                    // Input reaches the clock of the last drawn frame. The
                    // upcoming frame then advances newly retargeted springs.
                    let animNow = runtime.currentTime
                    switch s.action {
                    case .move:
                        runtime.pointerMove(to: resolvedPos, at: animNow)
                    case let .down(btn, mods):
                        lastDown = resolvedPos
                        pointerRipples.append((resolvedPos.x, resolvedPos.y, simTime))
                        runtime.pointerDown(at: resolvedPos, button: btn, mods: mods, at: animNow)
                    case let .up(btn, mods):
                        dragTarget = nil
                        runtime.pointerUp(at: resolvedPos, button: btn, mods: mods, at: animNow)
                    case let .pointerMotion(dx, dy):
                        let targetIdx: Int? = {
                            if let p = runtime.pressedPath, let i = runtime.nodeByPath[p], runtime.flatNodes[i].el.handlers.pointerLockHandler != nil {
                                return i
                            }
                            if let f = runtime.focusedPath, let i = runtime.nodeByPath[f], runtime.flatNodes[i].el.handlers.pointerLockHandler != nil {
                                return i
                            }
                            return runtime.flatNodes.firstIndex(where: { $0.el.handlers.pointerLockHandler != nil })
                        }()
                        if let targetIdx, let handler = runtime.flatNodes[targetIdx].el.handlers.pointerLockHandler {
                            runtime.update(at: animNow) { state, tx in
                                handler(&state, Vec2(dx, dy), &tx)
                            }
                        }
                    case .keyDown(let kev):
                        screencastKeycaps.key(at: s.t, event: kev)
                        runtime.keyDown(kev, at: animNow)
                    case .keyRepeat(let kev):
                        screencastKeycaps.key(at: s.t, event: kev)
                        runtime.keyDown(kev, isRepeat: true, at: animNow)
                    case .keyUp(let kev):
                        _ = runtime.keyUp(kev, at: animNow)
                    case .physical(let phys):
                        if case let .key(code, physMods, true, _) = phys {
                            if let mappedKey = Self.keyForPhysicalCode(code, mods: physMods) {
                                screencastKeycaps.key(at: s.t, event: KeyEvent(key: mappedKey, mods: physMods))
                            }
                        }
                        _ = runtime.physicalInput(phys, at: animNow)
                    case let .physicalKey(phys, fallback, baseChar):
                        screencastKeycaps.key(at: s.t, event: fallback)
                        _ = runtime.physicalInput(phys, fallbackKey: fallback, baseChar: baseChar, at: animNow)
                    case .shortcut(let chord):
                        let sev = KeyEvent(key: chord.key, mods: chord.mods)
                        screencastKeycaps.key(at: s.t, event: sev)
                        if runtime.activeModalPath == nil, let registry = runtime.shortcutRegistry {
                            if registry.dispatch(sev) != .unhandled {
                                runtime.dirtyCommit(at: animNow, why: CommitWhy.input)
                            }
                        }
                    case .paste(let clip):
                        runtime.paste(clip, at: animNow)
                    case .ime(let imeEv):
                        _ = runtime.ime(imeEv, at: animNow)
                    case let .scroll(dx, dy):
                        let zoom = runtime.zoom()
                        runtime.wheelXY(resolvedPos.x, resolvedPos.y, dx / zoom, dy / zoom, now: animNow)
                    case .wheel(let wev):
                        runtime.wheel(wev, at: resolvedPos, now: animNow)
                    case .magnify(let mev):
                        runtime.magnify(mev, at: resolvedPos, now: animNow)
                    case .rotate(let event):
                        runtime.rotate(event, at: resolvedPos, now: animNow)
                    case .smartMagnify:
                        runtime.smartMagnify(at: resolvedPos, now: animNow)
                    case let .fling(vx, vy):
                        let zoom = runtime.zoom()
                        runtime.fling(vx: vx / zoom, vy: vy / zoom, at: resolvedPos, now: animNow)
                    case .resize(let newVP):
                        windowFrameMove = nil
                        scriptedResizeFrom = newVP
                        currentOuterFrame = [currentOuterFrame[0], currentOuterFrame[1], newVP.x, newVP.y]
                        runtime.setViewport(newVP, pixelScale: args.pixelScale)
                    case let .resizeDelta(dw, dh):
                        if dw == 0.0 && dh == 0.0 {
                            scriptedResizeFrom = runtime.windowViewport()
                        }
                        let nextVP = Vec2(
                            max(1.0, scriptedResizeFrom.x + dw),
                            max(1.0, scriptedResizeFrom.y + dh)
                        )
                        windowFrameMove = nil
                        currentOuterFrame = [currentOuterFrame[0], currentOuterFrame[1], nextVP.x, nextVP.y]
                        runtime.setViewport(nextVP, pixelScale: args.pixelScale)
                    case .windowFocus(let foc):
                        runtime.windowFocused = foc
                    case .mark(let markName):
                        if args.realtime {
                            RuneStandardIO.output("rune-mark \(markName) \(s.t)\n")
                        }
                    case .reopen:
                        _ = runtime.dispatchReopen(hasVisibleWindows: true, at: animNow)
                    case .power(let ev):
                        if let onPower {
                            runtime.update(at: animNow) { state, tx in onPower(&state, ev, &tx) }
                        }
                    case .closeRequest:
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
                        var decision: QuitResponse = .quit
                        QuitLifecycle.withScopedQuit(.request(reason)) {
                            if let onQuitRequest {
                                runtime.update(at: animNow) { state, tx in decision = onQuitRequest(&state, reason, &tx) }
                            }
                        }
                        if decision == .quit {
                            QuitLifecycle.withScopedQuit(.quitting(reason)) {
                                runtime.dispatchQuit(at: animNow)
                            }
                        }
                    case .openUrl(let url):
                        runtime.dispatchOpenUrl(url, at: animNow)
                    case .openFiles(let urls):
                        if !urls.isEmpty, let onOpenFiles {
                            runtime.update(at: animNow) { state, tx in onOpenFiles(&state, urls, &tx) }
                        }
                    case .dragFiles(let urls):
                        runtime.dragFiles(urls, at: resolvedPos, at: animNow)
                    case .dropFiles(let urls):
                        runtime.dropFiles(urls, at: resolvedPos, at: animNow)
                    case .dragFilesLeave:
                        runtime.fileDrop(.exited, at: animNow)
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
                    case .awaitKey:
                        break
                    case .selectWindow(let key):
                        // A single hosted window: only its own key names an open window (`select_window`).
                        if key != windowKey {
                            throw ToolingError.invalidArgument("script: no open window with key \"\(key)\"")
                        }
                    case let .focusKey(key, ring):
                        runtime.scriptFocusKey(key, ring: ring, at: animNow)
                    }
                }

                let animNow = simTime * args.timeScale
                drainSharedUpdates(at: animNow)
                stepWindowFrame(at: animNow)
                runtime.windowResting = (windowFrameMove == nil && !runtime.hasPendingWindowFrame)
                motion?.before(runtime)
                lastCaptured = try captureFrame(at: animNow)
                let isSnapFrame = (simStep == snapFrame)
                let matchingTreeIndices = treeFrames.filter { $0.frame == simStep }.map(\.index)
                if args.settle && (isSnapFrame || !matchingTreeIndices.isEmpty) {
                    try runSettlePasses(at: animNow)
                }
                if runtime.hasPendingWindowFrame {
                    let shown = (frameIndex == 0 || runtime.takeFitWindowHeld()) ? 0.0 : (dt * args.timeScale)
                    applyPendingWindowFrame(at: animNow - shown)
                }
                let updateNs = RuneExecutionContext.uptimeNanoseconds - frameClockStart
                let frameCpuMs = Double(updateNs) / 1_000_000
                frameCpuSamples.append(frameCpuMs)
                let takeSnapshot = isSnapFrame && args.snapPath != nil
                if let cpuBoot, let frame = lastCaptured.renderFrame {
                    let fills = runtime.textSystem.glyphAtlas.outlineFillStats
                    // The upstream CPU stage owns mask raster and copy, even when layout requested them.
                    let updateFillNs = min(updateNs, fills.elapsedNs &- fillNsBeforeUpdate)
                    try cpuBoot.paint(frame, smoothing: runtime.fontSmoothing,
                                      atlasResets: Int(clamping: runtime.textSystem.glyphAtlas.resets),
                                      frameIndex: simStep, updateNs: updateNs - updateFillNs,
                                      snapshot: takeSnapshot, fills: fills)
                }
                traceWriter?.recordFrame(runtime: runtime, tMs: simTime * 1000.0, cpuMs: frameCpuMs)
                motion?.frame(runtime, awake: runtime.isAnimating || windowFrameMove != nil, renderFrame: lastCaptured.renderFrame)

                if args.realtime && !didFireReady {
                    didFireReady = true
                    onReady?(WindowHandle(key: windowKey))
                }

                let frameLights = currentChromeLights()
                if isSnapFrame, let lights = frameLights {
                    chromeOverlaps = Self.findTrafficLightOverlaps(runtime: runtime, lights: lights, standardError: standardError)
                    recordedChromeOverlaps = true
                }
                if isSnapFrame || !matchingTreeIndices.isEmpty {
                    let treeDataAtFrame = try runtime.enrichedTreeJSONData(
                        pretty: true,
                        realTime: simTime,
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

                var snapshotPixels: Frame?
                var drewFrame = false
                if takeSnapshot {
                    let rendered = try renderAndReport(lastCaptured, at: animNow)
                    reportedInLoop = true
                    snapshotPixels = rendered
                    drewFrame = true
                    try cpuBoot?.gpu(applyInputOverlay(rendered, at: simTime))
                    selectedSnapshot = try Self.snapshotCrop(applyChromeOverlay(rendered, at: simTime, lights: frameLights),
                                                             runtime: runtime, args: args)
                }
                if simStep >= startFrame && (targetOutputFrames.map { dumpedFrameCount < $0 } ?? true) {
                    let sample = targetOutputFrames != nil && frameIndex.isMultiple(of: dumpStride)
                    let needDump = dumpDir != nil && sample
                    let needVideo = videoEncoder != nil
                    let needStrip = args.stripPath != nil && sample
                    let hasFrameObservers = compositor != nil
                        || (reports?.wanted ?? false)
                        || (reports?.onFrameDrawn != nil)
                        || (reports?.onInspectDrawn != nil)
                    let needRender = needDump || needVideo || needStrip || (args.frameCount != nil && hasFrameObservers)
                    if needRender {
                        let renderedBase = try snapshotPixels ?? renderAndReport(lastCaptured, at: animNow)
                        drewFrame = true
                        reportedInLoop = true
                        let baseFrame = applyChromeOverlay(renderedBase, at: simTime, lights: frameLights)
                        lastRenderedLoopFrame = baseFrame
                        if needVideo {
                            try videoEncoder?.writeFrame(baseFrame)
                        }
                        if needDump, let dumpDir {
                            let outURL = URL(fileURLWithPath: dumpDir).appendingPathComponent(String(format: "frame_%04d.png", frameIndex))
                            try baseFrame.writePNG(to: outURL)
                        }
                        if needStrip {
                            capturedStripFrames.append(try tileCrops(baseFrame, cropRectsPt: args.cropRects, scale: args.pixelScale))
                        }
                    } else if reports != nil && !drewFrame {
                        _ = try renderAndReport(lastCaptured, at: animNow, reportEncoded: true)
                        drewFrame = true
                        reportedInLoop = true
                    }
                    if targetOutputFrames != nil { dumpedFrameCount += 1 }
                    frameIndex += 1
                }

                if cpuBoot != nil, !drewFrame, let gpu, let frame = lastCaptured.renderFrame {
                    if compositor != nil {
                        _ = try renderAndReport(lastCaptured, at: animNow)
                    } else {
                        _ = try gpu.submitOffscreen(frame)
                    }
                }
                let explicitLengthRequested = args.snapPath != nil || args.durationAuto
                    || args.durationOverride != nil
                    || resolvedAtTime != nil
                    || args.frameCount != nil
                    || hasOutput
                    || args.tracePath != nil
                    || !treeFrames.isEmpty
                    || args.settle
                if !explicitLengthRequested && stepCursor >= steps.count && !runtime.isAnimating && windowFrameMove == nil && simTime >= lastEventTime + dt {
                    break
                }
                if let targetCount = targetOutputFrames, dumpedFrameCount >= targetCount, simStep >= snapFrame, simStep >= maxTreeFrame {
                    break
                }
                simStep += 1
                simTime = Double(simStep) * dt
            }
        } else if args.realtime && !didFireReady {
            didFireReady = true
            onReady?(WindowHandle(key: windowKey))
        }

        let finalFrame: Frame
        if let selectedSnapshot {
            finalFrame = selectedSnapshot
        } else {
            let lastFrame = try lastRenderedLoopFrame ?? applyChromeOverlay(
                renderAndReport(lastCaptured, at: runtime.currentTime, reportEncoded: !reportedInLoop),
                at: runtime.currentTime
            )
            finalFrame = try Self.snapshotCrop(lastFrame, runtime: runtime, args: args)
        }
        if args.firstPixels {
            standardError.write(Data("rune: first pixels \(finalFrame.width)x\(finalFrame.height)\n".utf8))
        }
        if !recordedChromeOverlaps, let lights = currentChromeLights() {
            chromeOverlaps = Self.findTrafficLightOverlaps(runtime: runtime, lights: lights, standardError: standardError)
        }
        let treeData: Data
        if let capturedSnapTreeData {
            treeData = capturedSnapTreeData
        } else {
            treeData = try runtime.enrichedTreeJSONData(
                pretty: true,
                realTime: runtime.currentTime,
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
        if let stripPath = args.stripPath, !capturedStripFrames.isEmpty {
            guard let strip = Self.tiledStrip(frames: capturedStripFrames, cols: args.stripCols, gap: max(0, Int(4 * args.pixelScale))) else {
                throw ToolingError.invalidArgument("\(stripPath): the strip is too large to build")
            }
            try strip.writePNG(to: URL(fileURLWithPath: stripPath))
        }
        try traceWriter?.finish()
        try videoEncoder?.finish()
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
            standardError.write(Data("rune: open_url \(req.url) (headless: not opened)\n".utf8))
        }

        return Output(
            finalFrame: finalFrame,
            treeJSON: treeData,
            frameCount: dumpedFrameCount,
            marks: marks,
            windowKeys: [windowKey],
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
            return Int(px)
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
        let gap = max(0, Int((4.0 * Double(scale)).rounded(.towardZero)))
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
        guard w >= 0, h >= 0, gap >= 0 else { return nil }
        let colCount = max(1, min(frames.count, max(1, cols)))
        let rowCount = (frames.count + colCount - 1) / colCount
        guard let wCols = checkedMul(colCount, w),
              let hRows = checkedMul(rowCount, h),
              let colGap = checkedMul(max(0, colCount - 1), gap),
              let rowGap = checkedMul(max(0, rowCount - 1), gap),
              let totalW = checkedAdd(wCols, colGap),
              let totalH = checkedAdd(hRows, rowGap),
              totalW <= Int(UInt32.max),
              totalH <= Int(UInt32.max),
              let totalPixels = checkedMul(totalW, totalH),
              let totalBytes = checkedMul(totalPixels, 4),
              let strideW = checkedAdd(w, gap),
              let strideH = checkedAdd(h, gap),
              let rowBytes = checkedMul(w, 4) else {
            return nil
        }
        var out = [UInt8](repeating: 0, count: totalBytes)
        if gap > 0 {
            for idx in stride(from: 0, to: out.count, by: 4) {
                out[idx] = 128; out[idx + 1] = 128; out[idx + 2] = 128; out[idx + 3] = 255
            }
        }
        for (idx, frame) in frames.enumerated() where frame.width == w && frame.height == h {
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
        let w = frame.width
        let h = frame.height
        let colors: [[Float]] = [
            [255.0, 95.0, 87.0],
            [254.0, 188.0, 46.0],
            [40.0, 200.0, 64.0],
        ]
        func blend(_ x: Int, _ y: Int, _ c: [Float], _ a: Float) {
            guard x >= 0, y >= 0, x < w, y < h, a > 0 else { return }
            let i = (y * w + x) * 4
            for k in 0..<3 {
                let blended = Float(px[i + k]) * (1.0 - a) + c[k] * a
                px[i + k] = UInt8(max(0, min(255, Int(blended.rounded()))))
            }
        }
        for (r, c) in zip(lights, colors) where r.count == 4 {
            let cx = (r[0] + r[2] * 0.5) * scale
            let cy = (r[1] + r[3] * 0.5) * scale
            let rad = (r[2] * 0.5) * scale
            for y in Int((cy - rad - 1.0).rounded(.down))...Int((cy + rad + 1.0).rounded(.up)) {
                for x in Int((cx - rad - 1.0).rounded(.down))...Int((cx + rad + 1.0).rounded(.up)) {
                    let dx = Float(x) + 0.5 - cx
                    let dy = Float(y) + 0.5 - cy
                    let dist = sqrt(dx * dx + dy * dy)
                    let alpha = max(0.0, min(1.0, rad - dist + 0.5))
                    blend(x, y, c, alpha)
                }
            }
        }
        let zone = trafficLightZone(lights)
        let x0 = Int((zone[0] * scale).rounded(.down))
        let y0 = Int((zone[1] * scale).rounded(.down))
        let x1 = Int((zone[2] * scale).rounded(.up))
        let y1 = Int((zone[3] * scale).rounded(.up))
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
        return Frame(width: w, height: h, rgba: px)
    }

    internal static func findTrafficLightOverlaps<State>(runtime: Runtime<State>, lights: [[Float]], standardError: FileHandle) -> [String] {
        guard lights.count >= 3 else { return [] }
        let zone = trafficLightZone(lights)
        let zx0 = zone[0]
        let zy0 = zone[1]
        let zx1 = zone[2]
        let zy1 = zone[3]
        var overlaps: [String] = []
        for e in runtime.elements() {
            let drawn = e.text != nil || e.role == .icon || e.role == .button || e.role == .textInput
            let v = e.visible
            guard drawn, e.opacity > 0.01, v.count == 4, v[2] > 0.0, v[3] > 0.0 else { continue }
            if v[0] < zx1 && (v[0] + v[2]) > zx0 && v[1] < zy1 && (v[1] + v[3]) > zy0 {
                overlaps.append(e.key ?? e.path)
                standardError.write(Data("rune: chrome: \(e.path) overlaps the traffic lights at \(v)\n".utf8))
            }
        }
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
        case let .down(btn, mods): ev = .pointer(.down, button: btn, mods: mods)
        case let .up(btn, mods): ev = .pointer(.up, button: btn, mods: mods)
        case let .pointerMotion(dx, dy): ev = .pointerMotion(dx: dx, dy: dy)
        case .keyDown(let kev), .keyRepeat(let kev): ev = .keyDown(kev)
        case .keyUp(let kev): ev = .keyUp(kev)
        case let .physicalKey(_, kev, _): ev = .keyDown(kev)
        case let .physical(.key(code, mods, pressed, _)):
            let k = keyForPhysicalCode(code, mods: mods) ?? .text("")
            ev = pressed ? .keyDown(KeyEvent(key: k, mods: mods)) : .keyUp(KeyEvent(key: k, mods: mods))
        case .physical: ev = .mark("physical")
        case .shortcut(let chord): ev = .shortcut(chord.description)
        case .paste(let c): ev = .paste(c.text)
        case .ime: ev = .mark("ime")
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
        case let .awaitKey(k, w): ev = .awaitKey(key: k, waitS: w)
        case .selectWindow(let k): ev = .window(k)
        case let .focusKey(k, ring): ev = .focusKey(key: k, ring: ring)
        }
        return HeadlessTimedEvent(t: step.t, position: pos, event: ev)
    }

    private static func keyForPhysicalCode(_ code: PhysicalKeyCode, mods: Mods) -> Key? {
        switch code {
        case .space: return .space
        case .enter: return .enter
        case .tab: return .tab
        case .escape: return .escape
        case .backspace: return .backspace
        case .delete: return .delete
        case .arrowLeft: return .arrowLeft
        case .arrowRight: return .arrowRight
        case .arrowUp: return .arrowUp
        case .arrowDown: return .arrowDown
        case .home: return .home
        case .end: return .end
        case .pageUp: return .pageUp
        case .pageDown: return .pageDown
        case .f1: return .f(1); case .f2: return .f(2); case .f3: return .f(3); case .f4: return .f(4)
        case .f5: return .f(5); case .f6: return .f(6); case .f7: return .f(7); case .f8: return .f(8)
        case .f9: return .f(9); case .f10: return .f(10); case .f11: return .f(11); case .f12: return .f(12)
        case .keyA: return mods.cmd ? .command("a") : .text("a")
        case .digit0: return .text("0"); case .digit1: return .text("1"); case .digit2: return .text("2")
        case .digit3: return .text("3"); case .digit4: return .text("4"); case .digit5: return .text("5")
        case .digit6: return .text("6"); case .digit7: return .text("7"); case .digit8: return .text("8")
        case .digit9: return .text("9")
        default: return nil
        }
    }

    private static func paintPointerRipples(
        _ frame: Frame,
        scale: Float,
        presses: [(x: Float, y: Float, t: Double)],
        at now: Double
    ) -> Frame {
        let active = presses.filter { now >= $0.t - 1e-6 && (now - $0.t) <= 0.35 }
        guard !active.isEmpty else { return frame }
        var px = frame.rgba
        let w = frame.width
        let h = frame.height
        for p in active {
            let age = Float(max(0.0, min(1.0, (now - p.t) / 0.35)))
            let cx = p.x * scale
            let cy = p.y * scale
            let outerR = (8.0 + 18.0 * age) * scale
            let innerR = max(0.0, outerR - 2.5 * scale)
            let alpha = (1.0 - age) * 0.72
            let minX = max(0, Int((cx - outerR - 1).rounded(.down)))
            let maxX = min(w - 1, Int((cx + outerR + 1).rounded(.up)))
            let minY = max(0, Int((cy - outerR - 1).rounded(.down)))
            let maxY = min(h - 1, Int((cy + outerR + 1).rounded(.up)))
            guard minX <= maxX, minY <= maxY else { continue }
            for y in minY...maxY {
                for x in minX...maxX {
                    let dx = Float(x) + 0.5 - cx
                    let dy = Float(y) + 0.5 - cy
                    let dist = sqrt(dx * dx + dy * dy)
                    if dist >= innerR && dist <= outerR {
                        let edge = min(1.0, min(outerR - dist + 0.5, dist - innerR + 0.5))
                        let a = max(0.0, min(1.0, alpha * edge))
                        let idx = (y * w + x) * 4
                        px[idx] = UInt8(max(0, min(255, Int((Float(px[idx]) * (1 - a) + 96.0 * a).rounded()))))
                        px[idx + 1] = UInt8(max(0, min(255, Int((Float(px[idx + 1]) * (1 - a) + 178.0 * a).rounded()))))
                        px[idx + 2] = UInt8(max(0, min(255, Int((Float(px[idx + 2]) * (1 - a) + 255.0 * a).rounded()))))
                    }
                }
            }
        }
        return Frame(width: w, height: h, rgba: px)
    }

    private static func paintKeycapsOverlay(
        _ frame: Frame,
        scale: Float,
        caps: [Keycap],
        corner: KeycapsCorner,
        dark: Bool
    ) -> Frame {
        guard !caps.isEmpty else { return frame }
        var px = frame.rgba
        let w = frame.width
        let h = frame.height
        let marginPx = Int((16.0 * scale).rounded())
        let gapPx = Int((8.0 * scale).rounded())
        let pillH = max(12, Int((26.0 * scale).rounded()))
        let widths: [Int] = caps.map { cap in
            max(Int((28.0 * scale).rounded()), Int((Float(cap.label.count * 10 + 18) * scale).rounded()))
        }
        let totalW = widths.reduce(0, +) + max(0, widths.count - 1) * gapPx
        let startY: Int
        switch corner {
        case .topLeft, .top, .topRight:
            startY = min(max(0, marginPx), max(0, h - pillH))
        case .bottomLeft, .bottom, .bottomRight:
            startY = max(0, h - marginPx - pillH)
        }
        var curX: Int
        switch corner {
        case .topLeft, .bottomLeft:
            curX = min(max(0, marginPx), max(0, w - totalW))
        case .top, .bottom:
            curX = max(0, (w - totalW) / 2)
        case .topRight, .bottomRight:
            curX = max(0, w - marginPx - totalW)
        }

        let fill: [Float] = dark ? [24.0, 26.0, 32.0] : [245.0, 246.0, 250.0]
        let border: [Float] = dark ? [88.0, 94.0, 110.0] : [188.0, 194.0, 208.0]
        let ink: [Float] = dark ? [240.0, 243.0, 250.0] : [26.0, 28.0, 34.0]
        let fillAlpha: Float = 0.88
        for (idx, pillW) in widths.enumerated() {
            let x0 = max(0, curX)
            let x1 = min(w - 1, curX + pillW - 1)
            let y0 = max(0, startY)
            let y1 = min(h - 1, startY + pillH - 1)
            if x0 <= x1 && y0 <= y1 {
                for y in y0...y1 {
                    for x in x0...x1 {
                        let isBorder = (x == x0 || x == x1 || y == y0 || y == y1)
                        let c = isBorder ? border : fill
                        let pIdx = (y * w + x) * 4
                        for k in 0..<3 {
                            let blended = Float(px[pIdx + k]) * (1.0 - fillAlpha) + c[k] * fillAlpha
                            px[pIdx + k] = UInt8(max(0, min(255, Int(blended.rounded()))))
                        }
                    }
                }
                let barY0 = min(y1, y0 + pillH / 2 - max(1, Int(scale.rounded())))
                let barY1 = min(y1, y0 + pillH / 2 + max(1, Int(scale.rounded())))
                let barX0 = min(x1, x0 + max(3, Int((6.0 * scale).rounded())))
                let barX1 = max(barX0, x1 - max(3, Int((6.0 * scale).rounded())))
                if barX0 <= barX1 && barY0 <= barY1 && idx < caps.count {
                    for y in barY0...barY1 {
                        for x in barX0...barX1 where ((x - barX0) / max(2, Int((2.0 * scale).rounded()))) % 2 == 0 {
                            let pIdx = (y * w + x) * 4
                            for k in 0..<3 {
                                px[pIdx + k] = UInt8(max(0, min(255, Int(ink[k].rounded()))))
                            }
                        }
                    }
                }
            }
            curX += pillW + gapPx
        }
        return Frame(width: w, height: h, rgba: px)
    }
}

// MARK: - Runtime Headless Inspection & Tree Enrichment (`elements.rs`, `tooling/trace.rs`)

public extension Runtime {
    /// Centre of the visible portion of the element keyed `key`, clipped to ancestor clips and the window
    /// (`Runtime::find_shown`). Throws a descriptive `ToolingError.invalidArgument` if missing or not shown.
    func findShown(_ key: String) throws -> Vec2 {
        let els = elements()
        guard let el = els.first(where: { !$0.exiting && selectsElementSelector(key, path: $0.path, key: $0.key) }),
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
        guard pointerPosition.x >= 0,
              pointerPosition.y >= 0,
              pointerPosition.x < viewport.x,
              pointerPosition.y < viewport.y else {
            return nil
        }
        if let tp = pressedPath, let idx = nodeByPath[tp], !flatNodes[idx].effectiveInert {
            return flatNodes[idx].path
        }
        if let held = heldHover(), let idx = held, flatNodes.indices.contains(idx) {
            return flatNodes[idx].path
        }
        if let hp = hoveredPath, let idx = hoverLive(hp), flatNodes.indices.contains(idx) {
            return flatNodes[idx].path
        }
        if let hit = hitTest(at: pointerPosition, predicate: { _ in true }) {
            return hit.node.path
        }
        return nil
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
            var list = presentedLoopShadows(for: node.nodeId, authored: node.el.shadows)
            if let stickyShadows = node.el.stickyConfig?.shadows,
               let stuck = infoByPath[node.path]?.stuck {
                let factor = StickyMath.stuckShadowFactor(shift: abs(stuck))
                if factor > 0.001 {
                    for var sh in stickyShadows {
                        sh.color.a *= factor
                        list.append(sh)
                    }
                }
            }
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
        while count < maxPasses && (hasPendingCommit || hasPendingActions) {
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
        func r2(_ v: Float) -> Double { (Double(v) * 100.0).rounded() / 100.0 }
        func r3(_ v: Float) -> Double { (Double(v) * 1000.0).rounded() / 1000.0 }

        var tree = treeJSON(realTime: realTime)
        let els = elements()
        let shadowsByPath = presentedShadowsByPath(elements: els)
        let cursorName = currentCursor().cssName ?? "default"
        let cursorPath = currentCursorPath()

        var ancestryLayerOp: [Float] = []
        ancestryLayerOp.reserveCapacity(flatNodes.count)
        var flatByPath: [String: (el: El<State>, layerOpacity: Float)] = [:]
        flatByPath.reserveCapacity(flatNodes.count)
        for node in flatNodes {
            let parentOp: Float = node.parentIndex.flatMap { ancestryLayerOp.indices.contains($0) ? ancestryLayerOp[$0] : nil } ?? 1.0
            let effOp = parentOp * node.el.elLayerOpacity
            ancestryLayerOp.append(effOp)
            flatByPath[node.path] = (node.el, effOp)
        }

        if var jsonEls = tree["elements"] as? [[String: Any]] {
            let count = min(jsonEls.count, els.count)
            for idx in 0..<count {
                let e = els[idx]
                let flat = flatByPath[e.path]
                var obj = jsonEls[idx]
                let layerOp = e.layerOpacity != 1.0 ? e.layerOpacity : (flat?.layerOpacity ?? 1.0)
                let backdropBlur = e.backdropBlur != 0.0 ? e.backdropBlur : (flat?.el.backdropBlur ?? 0.0)
                obj["layerOpacity"] = r3(layerOp)
                obj["backdropBlur"] = r2(backdropBlur)
                obj["radius"] = r2(e.radius)
                if let bc = e.borderColor ?? flat.flatMap({ ($0.el.borderWidth > 0 && $0.el.borderColor.a > 0) ? $0.el.borderColor : nil }) {
                    obj["borderColor"] = bc.hexString()
                }
                let resolvedTextStyle: ResolvedTextStyle? = e.textStyle ?? flat.flatMap { entry -> ResolvedTextStyle? in
                    let hasText = e.text != nil || entry.el.plainText != nil || !(entry.el._cold?.richSpans?.isEmpty ?? true)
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
                    if let fam = ts.family {
                        styleObj["family"] = fam
                    }
                    obj["textStyle"] = styleObj
                }
                if abs(e.stuck) > 0.001 {
                    obj["stuck"] = r2(e.stuck)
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
                            "color": sh.color.hexString(),
                            "inset": sh.inset,
                        ]
                    }
                }
                if e.secure {
                    obj.removeValue(forKey: "caret")
                }
                if cursorPath == e.path {
                    obj["cursor"] = cursorName
                }
                jsonEls[idx] = obj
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

public enum TraceClockMode: String, Sendable {
    case virtual
    case wall
}

/// Source reporting drawable presentation timestamps for trace timing (`frame::present_time::Source`).
public protocol TracePresentSource: AnyObject, Sendable {
    func take() -> [(seq: UInt64, atNs: UInt64?)]
}

/// Per-frame display target and drawable correlation metadata (`tooling::trace::FrameTiming`).
public struct TraceFrameTiming: Sendable, Equatable {
    public var targetMs: Double?
    public var drawable: UInt64?
    public var continuous: Bool
    /// The display's current refresh rate, when known.
    public var hz: Double?

    public init(targetMs: Double? = nil, drawable: UInt64? = nil, continuous: Bool = false, hz: Double? = nil) {
        self.targetMs = targetMs
        self.drawable = drawable
        self.continuous = continuous
        self.hz = hz
    }
}

/// Nearest-rank percentiles over a sample (`frame::present_time::Spread`).
public struct TracePresentSpread: Sendable, Equatable {
    public var p50: Double
    public var p95: Double
    public var max: Double

    public static func of(_ values: [Double]) -> TracePresentSpread? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        func rank(_ p: Double) -> Double {
            let idx = Swift.max(1, Swift.min(sorted.count, Int((p * Double(sorted.count)).rounded(.up)))) - 1
            return sorted[idx]
        }
        return TracePresentSpread(p50: rank(0.5), p95: rank(0.95), max: sorted[sorted.count - 1])
    }
}

/// Summary of drawable present cadence in a wall-clock trace (`frame::present_time::Summary`).
public struct TracePresentSummary: Sendable, Equatable {
    public static let bunchedMs: Double = 2.0

    public var hz: Double
    public var frames: Int
    public var presented: Int
    public var skipped: Int
    public var interval: TracePresentSpread?
    public var bunched: Int
    public var missed: Int
    public var lag: TracePresentSpread?

    public static func ofTrace(_ text: String) -> TracePresentSummary? {
        var samples: TracePresentSamples?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(rawLine.utf8)) as? [String: Any] else { continue }
            if samples == nil {
                samples = TracePresentSamples(hz: (obj["hz"] as? NSNumber)?.doubleValue ?? 60)
            } else if obj["t"] != nil {
                if let rate = (obj["hz"] as? NSNumber)?.doubleValue, rate.isFinite, rate > 0 {
                    samples?.updateHz(rate)
                }
                let at = (obj["present_ms"] as? NSNumber)?.doubleValue
                samples?.append(at: at, skipped: obj["present_ms"] != nil && at == nil,
                                interval: (obj["present_dt_ms"] as? NSNumber)?.doubleValue,
                                target: (obj["target_ms"] as? NSNumber)?.doubleValue)
            }
        }
        return samples?.summary()
    }

    internal var displayDescription: String {
        func spread(_ sample: TracePresentSpread?) -> String {
            guard let sample else { return "none" }
            return String(format: "p50 %.2f p95 %.2f max %.2f ms", sample.p50, sample.p95, sample.max)
        }
        return String(format: "present: %d frames, %d presented, %d skipped at %.0f Hz; interval %@; %d bunched (<2 ms), %d missed (>%.2f ms); lag %@",
                      frames, presented, skipped, hz, spread(interval), bunched, missed, 1500 / hz, spread(lag))
    }
}

private struct TracePresentSamples {
    var hz: Double
    private var frames = 0
    private var presented = 0
    private var skipped = 0
    private var intervals: [Double] = []
    private var lags: [Double] = []

    init(hz: Double) { self.hz = hz > 0 && hz.isFinite ? hz : 60 }

    mutating func updateHz(_ rate: Double) {
        if rate.isFinite && rate > 0 {
            self.hz = rate
        }
    }

    mutating func append(at: Double?, skipped: Bool, interval: Double?, target: Double?) {
        frames += 1
        if skipped { self.skipped += 1 }
        guard let at else { return }
        presented += 1
        if let interval { intervals.append(interval) }
        if let target { lags.append(at - target) }
    }

    func summary() -> TracePresentSummary? {
        guard presented + skipped > 0 else { return nil }
        return TracePresentSummary(
            hz: hz, frames: frames, presented: presented, skipped: skipped, interval: TracePresentSpread.of(intervals),
            bunched: intervals.count { $0 < TracePresentSummary.bunchedMs },
            missed: intervals.count { $0 > 1500 / hz }, lag: TracePresentSpread.of(lags)
        )
    }
}

private final class TracePresentsQueue {
    private static let waitFrames: UInt32 = 32

    private enum Present {
        case noDrawable
        case waiting(seq: UInt64)
        case landed(seq: UInt64, at: Double)
        case skipped(seq: UInt64)

        var seq: UInt64? {
            switch self {
            case .noDrawable: return nil
            case .waiting(let seq), .landed(let seq, _), .skipped(let seq): return seq
            }
        }
    }

    private struct Pending {
        var lineWithoutBrace: String
        var present: Present
        var continuous: Bool
        var targetMs: Double?
        var age: UInt32
    }

    private enum Cadence {
        case broken
        case after(Double)
    }

    private let source: any TracePresentSource
    private let startNs: UInt64
    private var pending: [Pending] = []
    private var cadence: Cadence = .broken

    private var samples: TracePresentSamples
    var summary: TracePresentSummary? { samples.summary() }

    init(source: any TracePresentSource, startNs: UInt64, hz: Double) {
        samples = TracePresentSamples(hz: hz)
        self.source = source
        self.startNs = startNs
    }

    func updateHz(_ rate: Double) {
        samples.updateHz(rate)
    }

    private static func r3(_ v: Double) -> Double {
        (v * 1000.0).rounded() / 1000.0
    }

    private static func msSince(startNs: UInt64, atNs: UInt64) -> Double {
        let diff = Int64(bitPattern: atNs) &- Int64(bitPattern: startNs)
        return r3(Double(diff) / 1_000_000.0)
    }

    func push(lineWithoutBrace: String, seq: UInt64?, continuous: Bool, targetMs: Double?, into out: inout [String]) {
        for i in pending.indices {
            pending[i].age &+= 1
        }
        let present: Present = seq.map { .waiting(seq: $0) } ?? .noDrawable
        pending.append(Pending(lineWithoutBrace: lineWithoutBrace, present: present, continuous: continuous, targetMs: targetMs, age: 0))
        poll()
        writeReady(into: &out, all: false)
    }

    func flush(into out: inout [String]) {
        poll()
        writeReady(into: &out, all: true)
    }

    func hasOutstandingPresents() -> Bool {
        poll()
        return pending.contains { if case .waiting = $0.present { true } else { false } }
    }

    private func poll() {
        for (seq, atNs) in source.take() {
            guard let idx = pending.firstIndex(where: { $0.present.seq == seq }) else { continue }
            if let atNs {
                pending[idx].present = .landed(seq: seq, at: Self.msSince(startNs: startNs, atNs: atNs))
            } else {
                pending[idx].present = .skipped(seq: seq)
            }
        }
    }

    private func writeReady(into out: inout [String], all: Bool) {
        while let first = pending.first {
            let ready: Bool
            if all || first.age >= Self.waitFrames {
                ready = true
            } else if case .waiting = first.present {
                ready = false
            } else {
                ready = true
            }
            guard ready else { break }
            let item = pending.removeFirst()
            out.append(finishLine(item))
        }
    }

    private func finishLine(_ item: Pending) -> String {
        var line = item.lineWithoutBrace
        let last: Double?
        if case .after(let prev) = cadence, item.continuous {
            last = prev
        } else {
            last = nil
        }
        switch item.present {
        case .landed(_, let at):
            cadence = .after(at)
            samples.append(at: at, skipped: false, interval: last.map { Self.r3(at - $0) }, target: item.targetMs)
            line.append(",\"present_ms\":\(at)")
            if let last {
                line.append(",\"present_dt_ms\":\(Self.r3(at - last))")
            }
        case .skipped:
            cadence = .broken
            samples.append(at: nil, skipped: true, interval: nil, target: nil)
            line.append(",\"present_ms\":null")
        case .noDrawable, .waiting:
            cadence = .broken
            samples.append(at: nil, skipped: false, interval: nil, target: nil)
        }
        line.append("}")
        return line
    }
}

#if !os(WASI) && canImport(Dispatch)
/// Off-thread trace file writer matching `tooling/trace.rs::TraceOut` so frame submission never blocks on disk I/O.
private final class TraceBackgroundWriter: @unchecked Sendable {
    private final class HandleBox: @unchecked Sendable {
        var fileHandle: FileHandle?
        init(_ fh: FileHandle) { self.fileHandle = fh }
    }

    private let queue = DispatchQueue(label: "rune.trace.writer", qos: .utility)
    private let box: HandleBox
    private let path: String

    init(path: String) throws {
        self.path = path
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        if !dir.path.isEmpty {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        FileManager.default.createFile(atPath: path, contents: nil)
        self.box = HandleBox(try FileHandle(forWritingTo: url))
    }

    func enqueue(_ batch: [String]) {
        guard !batch.isEmpty else { return }
        let payload = Data((batch.joined(separator: "\n") + "\n").utf8)
        let handleBox = box
        queue.async {
            guard let fh = handleBox.fileHandle else { return }
            try? fh.write(contentsOf: payload)
        }
    }

    func flushAndClose() {
        let handleBox = box
        queue.sync {
            if let fh = handleBox.fileHandle {
                try? fh.synchronize()
                try? fh.close()
                handleBox.fileHandle = nil
            }
        }
    }

    deinit {
        flushAndClose()
    }
}
#endif

internal final class ToolingTraceWriter {
    private let hz: Double
    private var lastHz: Double
    var presentSummary: TracePresentSummary? { presents?.summary }
    private let path: String
    private let traceAll: Bool
    private var lines: [String] = []
    private var nextId: UInt32 = 1
    private var ids: [String: UInt32] = [:]
    private var nodeIdToPath: [NodeId: String] = [:]
    private var described: [UInt32: (String, String, String, String)] = [:]
    private var states: [UInt32: [Int]] = [:]
    private var scrolled: [UInt32: [Int]] = [:]
    private var effects: [UInt32: [String]] = [:]
    private var goals: [UInt32: [Int64]] = [:]
    private var channels = TraceChannels()
    private var presents: TracePresentsQueue?
    private var receiveLines: (([String]) -> Void)?
    #if !os(WASI) && canImport(Dispatch)
    private var backgroundWriter: TraceBackgroundWriter?
    #endif

    convenience init(path: String, viewport: Vec2, fps: Double, scale: Float, traceAll: Bool) {
        self.init(path: path, viewport: viewport, fps: fps, scale: scale, traceAll: traceAll, clock: .virtual)
    }

    static func openClock(
        path: String,
        viewport: Vec2,
        fps: Double,
        scale: Float,
        traceAll: Bool = false,
        clock: TraceClockMode = .wall
    ) -> ToolingTraceWriter {
        ToolingTraceWriter(path: path, viewport: viewport, fps: fps, scale: scale, traceAll: traceAll, clock: clock)
    }

    init(path: String, viewport: Vec2, fps: Double, scale: Float, traceAll: Bool, clock: TraceClockMode) {
        self.hz = fps
        self.lastHz = Self.r2Double(fps)
        self.path = path
        self.traceAll = traceAll
        var header: [String: Any] = [
            "type": "header",
            "launch": "rune",
            "width": viewport.x,
            "height": viewport.y,
            "hz": fps,
            "scale": scale,
            "platform": "rune",
            "units": "pt",
            "clock": clock.rawValue,
        ]
        if clock != .virtual {
            header["timestamp"] = "cpu-submit"
        }
        if let json = Self.encodeJSONLine(header) {
            lines.append(json)
        }
    }

    /// Enables non-blocking background disk writing on native platforms (`TraceOut`).
    func enableBackgroundWriter() throws {
        #if !os(WASI) && canImport(Dispatch)
        guard backgroundWriter == nil else { return }
        let writer = try TraceBackgroundWriter(path: path)
        backgroundWriter = writer
        if !lines.isEmpty {
            writer.enqueue(lines)
            lines.removeAll(keepingCapacity: false)
        }
        #endif
    }

    func recordPresents(source: any TracePresentSource, startNs: UInt64) {
        presents = TracePresentsQueue(source: source, startNs: startNs, hz: hz)
    }

    /// A live window can run indefinitely. Deliver ready JSONL in submission order,
    /// including the header, while the trace is open.
    func streamLines(to receiver: @escaping ([String]) -> Void) {
        receiveLines = receiver
        sendReadyLines()
    }

    private func sendReadyLines() {
        guard !lines.isEmpty else { return }
        if let receiveLines {
            receiveLines(lines)
            lines.removeAll(keepingCapacity: false)
            return
        }
        #if !os(WASI) && canImport(Dispatch)
        if let backgroundWriter {
            backgroundWriter.enqueue(lines)
            lines.removeAll(keepingCapacity: false)
        }
        #endif
    }

    func recordFrame<State>(runtime: Runtime<State>, tMs: Double, cpuMs: Double) {
        frameTimed(runtime: runtime, tMs: tMs, cpuMs: cpuMs, timing: TraceFrameTiming())
    }

    func frameTimed<State>(runtime: Runtime<State>, tMs: Double, cpuMs: Double, timing: TraceFrameTiming = TraceFrameTiming()) {
        defer { sendReadyLines() }
        let els = runtime.elements()
        func isTraced(_ e: ElementInfo) -> Bool {
            (traceAll || e.key != nil || e.traceName != nil) && !e.virtualExtent
        }
        func idFor(_ path: String) -> UInt32 {
            if let existing = ids[path] { return existing }
            let id = nextId
            nextId &+= 1
            ids[path] = id
            return id
        }

        for node in runtime.flatNodes {
            nodeIdToPath[node.nodeId] = node.path
        }

        let blank = runtime.blankLeaves()
        var metas: [[String: Any]] = []
        var changed: [[Any]] = []
        var scrolledRows: [[Any]] = []
        var seen = Set<UInt32>()

        for e in els where isTraced(e) {
            let id = idFor(e.path)
            let name = e.traceName ?? e.path
            let cls = e.traceNamespace?.className ?? "rune"
            let host = e.traceNamespace?.host ?? "rune"
            seen.insert(id)
            if described[id] == nil
                || described[id]?.0 != name
                || described[id]?.1 != cls
                || described[id]?.2 != host
                || described[id]?.3 != e.role.rawValue {
                described[id] = (name, cls, host, e.role.rawValue)
                var meta: [String: Any] = [
                    "id": id,
                    "cls": cls,
                    "nm": name,
                    "host": host,
                    "role": e.role.rawValue,
                ]
                if let pIdx = e.parentIndex, els.indices.contains(pIdx), isTraced(els[pIdx]) {
                    meta["pv"] = idFor(els[pIdx].path)
                }
                metas.append(meta)
            }

            let effNames = ["\(name).scale", "\(name).blur"]
            channels.sample(name: effNames[0], kind: .position, value: e.scale)
            channels.owner(name: effNames[0], owner: id, unit: "ratio")
            channels.sample(name: effNames[1], kind: .position, value: e.blur)
            channels.owner(name: effNames[1], owner: id, unit: "pt")
            if let prevEff = effects.updateValue(effNames, forKey: id) {
                for oldName in prevEff where !effNames.contains(oldName) {
                    channels.remove(name: oldName)
                }
            }

            let r = e.rect.count == 4 ? e.rect : [Float](repeating: 0, count: 4)
            let v = e.visible.count == 4 ? e.visible : r
            let clipped = zip(r, v).contains { abs($0 - $1) > 0.5 }
            let flags = (e.moving ? Int(TraceFlags.animated) : 0)
                | (clipped ? Int(TraceFlags.clipped) : 0)
                | (blank.contains(e.path) ? Int(TraceFlags.blank) : 0)
            let q = [
                Int((Double(r[0]) * 100.0).rounded()),
                Int((Double(r[1]) * 100.0).rounded()),
                Int((Double(r[2]) * 100.0).rounded()),
                Int((Double(r[3]) * 100.0).rounded()),
                Int((Double(e.opacity) * 1000.0).rounded()),
                Int((Double(e.radius) * 100.0).rounded()),
                flags,
                Int((Double(v[0]) * 100.0).rounded()),
                Int((Double(v[1]) * 100.0).rounded()),
                Int((Double(v[2]) * 100.0).rounded()),
                Int((Double(v[3]) * 100.0).rounded()),
            ]
            if states[id] != q {
                states[id] = q
                var row: [Any] = [
                    id,
                    Self.r2(r[0]),
                    Self.r2(r[1]),
                    Self.r2(r[2]),
                    Self.r2(r[3]),
                    Self.r3(e.opacity),
                    Self.r2(e.radius),
                    flags,
                ]
                if clipped {
                    row.append(contentsOf: [Self.r2(v[0]), Self.r2(v[1]), Self.r2(v[2]), Self.r2(v[3])])
                }
                changed.append(row)
            }
            let sc = e.carriedScrolled.count == 2 ? e.carriedScrolled : [0, 0]
            let qsc = [Int((Double(sc[0]) * 100.0).rounded()), Int((Double(sc[1]) * 100.0).rounded())]
            if (scrolled[id] ?? [0, 0]) != qsc {
                scrolledRows.append([id, Self.r2(sc[0]), Self.r2(sc[1])])
                if qsc == [0, 0] {
                    scrolled.removeValue(forKey: id)
                } else {
                    scrolled[id] = qsc
                }
            }
        }

        let gone = states.keys.filter { !seen.contains($0) }.sorted()
        for id in gone {
            states.removeValue(forKey: id)
            described.removeValue(forKey: id)
            scrolled.removeValue(forKey: id)
            if let oldNames = effects.removeValue(forKey: id) {
                for n in oldNames {
                    channels.remove(name: n)
                }
            }
        }

        var handoverRows: [[String: Any]] = []
        for h in runtime.takeRawMatchedHandovers() {
            let fromPath = nodeIdToPath[h.from]
            let toPath = nodeIdToPath[h.to]
            let fromId: UInt32? = fromPath.flatMap { ids[$0] }
            let toId: UInt32? = toPath.flatMap { ids[$0] }
            guard fromId != nil || toId != nil else { continue }
            let fromRect: [Float] = [h.start.left, h.start.top, h.start.right - h.start.left, h.start.bottom - h.start.top]
            let toRect: [Float]
            if let toPath, let presented = runtime.presentedRectByPath[toPath] {
                toRect = [presented.left, presented.top, presented.right - presented.left, presented.bottom - presented.top]
            } else {
                toRect = [h.end.left, h.end.top, h.end.right - h.end.left, h.end.bottom - h.end.top]
            }
            handoverRows.append([
                "from": fromId.map { $0 as Any } ?? NSNull(),
                "to": toId.map { $0 as Any } ?? NSNull(),
                "from_rect": fromRect.map(Self.r2),
                "to_rect": toRect.map(Self.r2),
            ])
        }
        if !gone.isEmpty {
            ids = ids.filter { seen.contains($0.value) }
        }

        var retargetRows: [[Any]] = []
        for (path, goal) in runtime.traceGoals() {
            guard let id = ids[path], goal.count == 7 else { continue }
            let q = goal.map { Int64((Double($0) * 10000.0).rounded()) }
            if let old = goals.updateValue(q, forKey: id), old.count == 7 {
                let scaleBit = (old[6] != q[6]) ? 15 : 0
                let posBits = ((old[0] != q[0] || old[4] != q[4]) ? 1 : 0)
                    | ((old[1] != q[1] || old[5] != q[5]) ? 2 : 0)
                let ownBits = posBits | scaleBit | ((old[2] != q[2]) ? 4 : 0) | ((old[3] != q[3]) ? 8 : 0)
                if ownBits != 0 {
                    retargetRows.append([id, ownBits, posBits | scaleBit])
                }
            }
        }
        goals = goals.filter { seen.contains($0.key) }

        let (edges, positionError) = runtime.scene.samplingError()
        let retargetAudit = runtime.takeRetargetAudit()
        let why = AnimSource.names(runtime.isAnimating ? runtime.animSources : 0)

        var line: [String: Any] = [
            "t": (tMs * 1000.0).rounded() / 1000.0,
            "n": 1,
            "quality": [
                "cpu_ms": (cpuMs * 1000.0).rounded() / 1000.0,
                "scene_edges": edges,
                "position_error_px": Self.r3(positionError),
                "retarget_lanes": retargetAudit.lanes,
                "velocity_error_pt_s": Self.r3(retargetAudit.maxVelocityError),
                "animating": runtime.isAnimating,
                "why": why,
            ],
        ]
        if let targetMs = timing.targetMs {
            line["target_ms"] = Self.r3(targetMs)
        }
        if runtime.pressedPath != nil {
            line["k"] = 1
        }
        if !retargetRows.isEmpty {
            line["retarget"] = retargetRows
        }
        let touched = runtime.touchedTracks()
        if !touched.isEmpty {
            line["tk"] = touched.map { (path, prop, active) -> [Any] in
                let who: Any = ids[path] ?? path
                return [who, prop, active ? 1 : 0]
            }
        }
        if !runtime.traceEvents.isEmpty {
            line["ev"] = runtime.traceEvents
            runtime.traceEvents.removeAll()
        }
        if !metas.isEmpty { line["m"] = metas }
        if !changed.isEmpty { line["e"] = changed }
        if !gone.isEmpty { line["g"] = gone }
        if !handoverRows.isEmpty { line["handover"] = handoverRows }
        if !scrolledRows.isEmpty { line["sc"] = scrolledRows }

        if let runtimeChannels = runtime.traceChannels {
            for (name, sample) in runtimeChannels {
                channels.sample(name: name, kind: sample.kind, value: sample.value)
            }
        }

        if var json = Self.encodeJSONLine(line) {
            if json.hasSuffix("}") {
                json.removeLast()
                channels.writeJSON(into: &json)
                if let rawHz = timing.hz, rawHz.isFinite, rawHz > 0 {
                    let roundedHz = Self.r2Double(rawHz)
                    if roundedHz > 0 && roundedHz != lastHz {
                        lastHz = roundedHz
                        presents?.updateHz(roundedHz)
                        json.append(",\"hz\":\(roundedHz)")
                    }
                }
                if let presents {
                    presents.push(
                        lineWithoutBrace: json,
                        seq: timing.drawable,
                        continuous: timing.continuous,
                        targetMs: timing.targetMs.map { Self.r3($0) },
                        into: &lines
                    )
                    return
                }
                json.append("}")
            }
            lines.append(json)
        }
    }

    var awaitingPresentations: Bool { presents?.hasOutstandingPresents() == true }

    func finish(waitForPresents seconds: Double = 0) throws {
        #if canImport(QuartzCore) && !os(watchOS)
        if seconds > 0 {
            let deadline = ProcessInfo.processInfo.systemUptime + seconds
            while awaitingPresentations && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        #endif
        presents?.flush(into: &lines)
        if receiveLines != nil {
            sendReadyLines()
            return
        }
        #if !os(WASI) && canImport(Dispatch)
        if let backgroundWriter {
            sendReadyLines()
            backgroundWriter.flushAndClose()
            return
        }
        #endif
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        try Data(body.utf8).write(to: url, options: .runeOutput)
    }

    private static func r2(_ v: Float) -> Double {
        r2Double(Double(v))
    }

    private static func r2Double(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }

    private static func r3<T: BinaryFloatingPoint>(_ v: T) -> Double {
        (Double(v) * 1000.0).rounded() / 1000.0
    }

    private static func encodeJSONLine(_ obj: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

package final class ToolingVideoEncoder {
    private let width: Int
    private let height: Int
    private let outputPath: String
    #if os(macOS) || os(Linux) || os(Windows)
    private let process: Process
    private let stdinPipe: Pipe
    private var finished = false
    #endif

    static func ffmpegArgs(outputPath: String, width: Int, height: Int, fps: Double) throws -> [String] {
        let url = URL(fileURLWithPath: outputPath)
        let ext = url.pathExtension.lowercased()
        let codecArgs: [String]
        let evenFilter = "pad=ceil(iw/2)*2:ceil(ih/2)*2,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p"
        let colorTags = ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709"]
        switch ext {
        case "mp4":
            codecArgs = ["-c:v", "libx264", "-preset", "medium", "-crf", "18", "-vf", evenFilter] + colorTags + ["-movflags", "+faststart"]
        case "mov":
            codecArgs = ["-c:v", "prores_ks", "-profile:v", "4444", "-pix_fmt", "yuva444p10le", "-vf", "scale=out_color_matrix=bt709:out_range=tv", "-vendor", "apl0"] + colorTags
        case "webm":
            codecArgs = ["-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4", "-vf", evenFilter] + colorTags
        default:
            throw ToolingError.unsupportedVideoContainer(ext: ext)
        }
        let safeOutput = (!outputPath.hasPrefix("/") && outputPath.hasPrefix("-")) ? "./\(outputPath)" : outputPath
        let fpsString = fps.rounded() == fps ? String(Int(fps)) : String(fps)
        return [
            "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
            "-f", "rawvideo", "-pix_fmt", "rgba",
            "-s", "\(width)x\(height)", "-r", fpsString, "-i", "-",
        ] + codecArgs + [safeOutput]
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

    #if os(macOS) || os(Linux) || os(Windows)
    package convenience init(outputPath: String, width: Int, height: Int, fps: Double) throws {
        let args = try Self.ffmpegArgs(outputPath: outputPath, width: width, height: height, fps: fps)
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
        self.init(process: proc, stdinPipe: pipe, outputPath: outputPath, width: width, height: height)
    }
    #else
    package init(outputPath: String, width: Int, height: Int, fps: Double) throws {
        self.width = width
        self.height = height
        self.outputPath = outputPath
        let _ = try Self.ffmpegArgs(outputPath: outputPath, width: width, height: height, fps: fps)
        throw ToolingError.ffmpegUnavailable
    }
    #endif

    #if os(macOS) || os(Linux) || os(Windows)
    init(process: Process, stdinPipe: Pipe, outputPath: String, width: Int, height: Int) {
        self.width = width
        self.height = height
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
        #if os(macOS) || os(Linux) || os(Windows)
        guard frame.width == width, frame.height == height else { return }
        if !process.isRunning {
            try? stdinPipe.fileHandleForWriting.close()
            finished = true
            process.waitUntilExit()
            throw ToolingError.encoderError(message: "video encoder stopped reading (status \(process.terminationStatus))")
        }
        do {
            try writePixels(frame.rgba)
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
