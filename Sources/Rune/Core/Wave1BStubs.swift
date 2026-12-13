import Foundation
import RuneMotion

// =============================================================================
// Wave 1B Shared Public Types, Enums & Subsystem Stubs
//
// Landed in Wave 1A so all 7 parallel Wave 1B workers can implement their
// subsystems via Swift `extension` files inside their own owned subdirectories
// without ever editing frozen Wave 1A core files.
// =============================================================================

// MARK: - App & Lifecycle Types (`rune::app`, `rune::power`)

/// Answer from `App.onCloseRequest` deciding whether a window closes (`rune::CloseResponse`).
public enum CloseResponse: String, Sendable, Hashable, Codable {
    case close
    case `defer`
}

/// Answer from `App.onQuitRequest` deciding whether the app quits (`rune::QuitResponse`).
public enum QuitResponse: String, Sendable, Hashable, Codable {
    case quit
    case `defer`
}

/// Why the application was asked to quit or is quitting (`rune::QuitReason`, `#2926`).
public enum QuitReason: String, Sendable, Equatable, Hashable, Codable {
    /// Interactive user quit or app-initiated exit (⌘Q, Dock Quit, closing last main window, `Tx.quit`, etc.).
    case user = "user"
    /// The operating system is ending the login session, restarting, or shutting down.
    case sessionEnd = "session_end"
    /// The quit source could not be determined.
    case unknown = "unknown"

    /// Returns `true` when the operating system is ending the session, restarting, or shutting down.
    public var isSessionEnd: Bool {
        self == .sessionEnd
    }

    /// Combines an already-captured reason with a follow-up start or duplicate OS quit request:
    /// concrete reasons never downgrade to `.unknown`, and `.sessionEnd` outranks `.user`.
    public func merged(with next: QuitReason) -> QuitReason {
        switch (self, next) {
        case (.sessionEnd, _), (_, .sessionEnd):
            return .sessionEnd
        case (.user, _), (_, .user):
            return .user
        case (.unknown, .unknown):
            return .unknown
        }
    }
}

/// Stage at which browser GPU initialization fell back to CPU (`rune::GpuFallbackStage`).
public enum GpuFallbackStage: String, Sendable, Hashable, Codable {
    case `init`
    case shader
    case handoverTimeout
    case deviceLost
}

/// Diagnostic payload delivered to `App.onGpuFallback` (`rune::GpuFallback`).
public struct GpuFallback: Sendable, Equatable, Hashable {
    public var stage: GpuFallbackStage
    public var reason: String

    public init(stage: GpuFallbackStage, reason: String) {
        self.stage = stage
        self.reason = reason
    }
}

/// Sleep, wake, screen lock and console session changes delivered to `App.onPower`.
public enum PowerEvent: Sendable, Equatable, Hashable {
    case willSleep
    case didWake(user: Bool)
    case screenLocked
    case screenUnlocked
    /// The console returned to this user, for example after Fast User Switching.
    /// Reported by macOS and by headless scripts on every platform.
    case sessionActive
    /// The console switched away from this user without necessarily locking.
    /// Reported by macOS and by headless scripts on every platform.
    case sessionInactive
}

// MARK: - Window, Display & Platform Types (`rune::window`, `rune::platform`, `rune::overlay`)

/// Requested window light/dark appearance (`rune::ColorScheme`).
public enum ColorScheme: String, Sendable, Hashable, Codable {
    case system
    case light
    case dark

    public static let `default`: ColorScheme = .system
}

/// CPU-first launch rasterization policy (`rune::CpuFirst`).
public enum CpuFirst: String, Sendable, Hashable, Codable {
    case auto
    /// Start on the CPU and hand over to hardware in the background.
    /// Automatic Linux and Windows selection defers idle software GPUs.
    /// Pinned adapters and surfaces requiring a GPU still hand over.
    case gpu
    case only
    case off

    public static let `default`: CpuFirst = .auto
}

/// Keyboard input delivery policy (`rune::KeyboardDispatch`).
public enum KeyboardDispatch: String, Sendable, Hashable, Codable {
    case batched
    case immediate

    public static let `default`: KeyboardDispatch = .batched
}

/// Pointer input delivery policy (`rune::PointerDispatch`).
public enum PointerDispatch: String, Sendable, Hashable, Codable {
    case batched
    case immediate

    public static let `default`: PointerDispatch = .batched
}

/// Live window resize synchronization strategy (`rune::ResizeSync`).
public enum ResizeSync: String, Sendable, Hashable, Codable {
    case auto
    case on
    case off

    public static let `default`: ResizeSync = .auto
}

/// Whole-window behind-window backdrop material (`rune::WindowBackdrop`).
public enum WindowBackdrop: String, Sendable, Hashable, Codable {
    case none
    case mica
    case micaAlt
    case acrylic
    case blur

    public static let `default`: WindowBackdrop = .none
}

/// Reported window geometry snapshot (`rune::WindowGeometry`).
public struct WindowGeometry: Sendable, Equatable, Hashable {
    public var physicalSize: (width: UInt32, height: UInt32)
    public var scaleFactor: Double
    public var hasOutput: Bool
    public var maximized: Bool
    public var fullScreen: Bool

    public init(
        physicalSize: (width: UInt32, height: UInt32) = (0, 0),
        scaleFactor: Double = 1.0,
        hasOutput: Bool = true,
        maximized: Bool = false,
        fullScreen: Bool = false
    ) {
        self.physicalSize = physicalSize
        self.scaleFactor = scaleFactor
        self.hasOutput = hasOutput
        self.maximized = maximized
        self.fullScreen = fullScreen
    }

    public static func == (lhs: WindowGeometry, rhs: WindowGeometry) -> Bool {
        lhs.physicalSize.width == rhs.physicalSize.width
            && lhs.physicalSize.height == rhs.physicalSize.height
            && lhs.scaleFactor == rhs.scaleFactor
            && lhs.hasOutput == rhs.hasOutput
            && lhs.maximized == rhs.maximized
            && lhs.fullScreen == rhs.fullScreen
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(physicalSize.width)
        hasher.combine(physicalSize.height)
        hasher.combine(scaleFactor.bitPattern)
        hasher.combine(hasOutput)
        hasher.combine(maximized)
        hasher.combine(fullScreen)
    }
}

/// Display topology hotplug event (`rune::DisplayEvent`).
public enum DisplayEvent: Sendable, Equatable {
    case added(DisplayInfo)
    case removed(DisplayInfo)
    case changed(DisplayInfo)
}

/// Guard handle returned by `watchDisplayQueue` (`rune::DisplayQueueWatch`).
public final class DisplayQueueWatch: @unchecked Sendable {
    public let id: UInt64
    private let lock = NSLock()
    private var onDrop: (@Sendable () -> Void)?

    public init(id: UInt64 = 0, onDrop: (@Sendable () -> Void)? = nil) {
        self.id = id
        self.onDrop = onDrop
    }

    public func cancel() {
        let fn = lock.withLock {
            defer { onDrop = nil }
            return onDrop
        }
        fn?()
    }

    deinit {
        cancel()
    }
}

/// Negotiated window decoration mode (`rune::DecorationMode`).
public enum DecorationMode: String, Sendable, Hashable, Codable {
    case unknown
    case server
    case client

    public static let `default`: DecorationMode = .unknown
}

/// Which edges of a window are tiled by the window manager (`rune::TiledEdges`).
public struct TiledEdges: Sendable, Equatable, Hashable, Codable {
    public var top: Bool
    public var right: Bool
    public var bottom: Bool
    public var left: Bool

    public static let none = TiledEdges()

    public init(top: Bool = false, right: Bool = false, bottom: Bool = false, left: Bool = false) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    public var isAny: Bool { top || right || bottom || left }
}

/// Window manager advertised capabilities (`rune::WindowActions`).
public struct WindowActions: Sendable, Equatable, Hashable, Codable {
    public var windowMenu: Bool?
    public var maximize: Bool?
    public var minimize: Bool?
    public var fullscreen: Bool?
    public var close: Bool?

    public static let unknown = WindowActions()

    public init(
        windowMenu: Bool? = nil,
        maximize: Bool? = nil,
        minimize: Bool? = nil,
        fullscreen: Bool? = nil,
        close: Bool? = nil
    ) {
        self.windowMenu = windowMenu
        self.maximize = maximize
        self.minimize = minimize
        self.fullscreen = fullscreen
        self.close = close
    }
}

/// Combined window manager state (`rune::WindowManagerState`).
public struct WindowManagerState: Sendable, Equatable, Hashable, Codable {
    public var decorationMode: DecorationMode
    public var tiledEdges: TiledEdges?
    public var actions: WindowActions

    public static let `default` = WindowManagerState()

    public init(
        decorationMode: DecorationMode = .unknown,
        tiledEdges: TiledEdges? = nil,
        actions: WindowActions = .unknown
    ) {
        self.decorationMode = decorationMode
        self.tiledEdges = tiledEdges
        self.actions = actions
    }
}

/// macOS backing color space selection (`rune::MacColorSpace`).
public enum MacColorSpace: String, Sendable, Hashable, Codable {
    case srgb
    case unmanaged

    public static let `default`: MacColorSpace = .srgb
}

/// Anchor point preserved during programmatic window resize (`rune::ResizeAnchor`).
public enum ResizeAnchor: String, Sendable, Hashable, Codable {
    case topLeft
    case top
    case topRight
    case left
    case center
    case right
    case bottomLeft
    case bottom
    case bottomRight

    public static let `default`: ResizeAnchor = .topLeft
}

/// Window edge or corner for interactive drag-resize (`rune::ResizeEdge`).
public enum ResizeEdge: String, Sendable, Hashable, Codable {
    case north
    case south
    case east
    case west
    case northEast
    case northWest
    case southEast
    case southWest
}

/// Windows-specific window creation options (`rune::WindowsWindowOptions`).
public struct WindowsWindowOptions: Sendable, Equatable, Hashable, Codable {
    public var excludeFromCapture: Bool?
    public var noActivate: Bool
    public var toolWindow: Bool
    /// Hide the taskbar button without changing the window frame or Alt-Tab behavior.
    public var skipTaskbar: Bool
    public var undecoratedShadow: Bool?
    /// Places a transparent DX12 DirectComposition swap chain in the HWND's `topmost = true`
    /// target slot (`IDCompositionDevice::CreateTargetForHwnd(hwnd, true)`), reserving
    /// `topmost = false` for an external compositor and disabling built-in Windows system
    /// materials on this window (`WindowsWindowOptions::composition_topmost`, `#2970`).
    public var compositionTopmost: Bool

    public static let `default` = WindowsWindowOptions()

    public init(
        excludeFromCapture: Bool? = nil,
        noActivate: Bool = false,
        toolWindow: Bool = false,
        skipTaskbar: Bool = false,
        undecoratedShadow: Bool? = nil,
        compositionTopmost: Bool = false
    ) {
        self.excludeFromCapture = excludeFromCapture
        self.noActivate = noActivate
        self.toolWindow = toolWindow
        self.skipTaskbar = skipTaskbar
        self.undecoratedShadow = undecoratedShadow
        self.compositionTopmost = compositionTopmost
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            excludeFromCapture: try values.decodeIfPresent(Bool.self, forKey: .excludeFromCapture),
            noActivate: try values.decodeIfPresent(Bool.self, forKey: .noActivate) ?? false,
            toolWindow: try values.decodeIfPresent(Bool.self, forKey: .toolWindow) ?? false,
            skipTaskbar: try values.decodeIfPresent(Bool.self, forKey: .skipTaskbar) ?? false,
            undecoratedShadow: try values.decodeIfPresent(Bool.self, forKey: .undecoratedShadow),
            compositionTopmost: try values.decodeIfPresent(Bool.self, forKey: .compositionTopmost) ?? false
        )
    }

    public func excludeFromCapture(_ exclude: Bool) -> Self {
        var copy = self; copy.excludeFromCapture = exclude; return copy
    }
    public func noActivate(_ on: Bool = true) -> Self {
        var copy = self; copy.noActivate = on; return copy
    }
    public func toolWindow(_ on: Bool = true) -> Self {
        var copy = self; copy.toolWindow = on; return copy
    }
    public func skipTaskbar(_ skip: Bool = true) -> Self {
        var copy = self; copy.skipTaskbar = skip; return copy
    }
    public func undecoratedShadow(_ on: Bool) -> Self {
        var copy = self; copy.undecoratedShadow = on; return copy
    }
    public func compositionTopmost(_ enabled: Bool = true) -> Self {
        var copy = self; copy.compositionTopmost = enabled; return copy
    }
}

/// XDG/desktop portal setting value (`rune::DesktopSetting`).
public enum DesktopSetting: Sendable, Equatable, Hashable {
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case str(String)
}

/// Guard handle for desktop setting change watches (`rune::DesktopSettingWatch`).
public final class DesktopSettingWatch: @unchecked Sendable {
    public let id: UInt64
    private let lock = NSLock()
    private var onDrop: (@Sendable () -> Void)?

    public init(id: UInt64 = 0, onDrop: (@Sendable () -> Void)? = nil) {
        self.id = id
        self.onDrop = onDrop
    }

    public func cancel() {
        let fn = lock.withLock {
            defer { onDrop = nil }
            return onDrop
        }
        fn?()
    }

    deinit {
        cancel()
    }
}

/// Overlay content-driven auto-sizing mode (`rune::overlay::ContentSizing`).
public enum ContentSizing: String, Sendable, Hashable, Codable {
    case fixed
    case fit
    case fitHeight
    case fitWidth

    public static let `default`: ContentSizing = .fixed
}

/// System appearance snapshot (`rune::platform::Appearance`).
public struct Appearance: Sendable, Equatable, Hashable, Codable {
    public var dark: Bool?
    public var reducedMotion: Bool

    public init(dark: Bool? = nil, reducedMotion: Bool = false) {
        self.dark = dark
        self.reducedMotion = reducedMotion
    }
}

// MARK: - Text & Edit Stubs (`wave1b-rune-text-edit`)

/// Vertical alignment of an inline embedded box relative to the line's baseline (`rune_text::InlineAlign`).
public enum InlineAlign: String, Sendable, Hashable, Codable {
    case baseline
    case textCenter
    case middle
    case textTop
    case textBottom

    public static let `default`: InlineAlign = .baseline
}

/// Inline embedded child box reserved inside a text run (`rune_text::InlineBox`).
public struct InlineBox: Sendable, Equatable, Hashable, Codable {
    public var width: Float
    public var height: Float
    public var align: InlineAlign
    public var baseline: Float?

    public init(width: Float, height: Float, align: InlineAlign = .baseline, baseline: Float? = nil) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.align = align
        self.baseline = baseline
    }

    public static func new(width: Float, height: Float) -> InlineBox {
        InlineBox(width: width, height: height)
    }

    public func align(_ align: InlineAlign) -> Self {
        var copy = self; copy.align = align; return copy
    }

    public func baseline(_ baseline: Float) -> Self {
        var copy = self; copy.baseline = baseline; return copy
    }
}

/// Inline span background / border box styling (`rune_text::SpanBox`).
public struct SpanBox: Sendable, Equatable, Hashable, Codable {
    public var bg: Color?
    public var padLeft: Float
    public var padRight: Float
    public var padTop: Float
    public var padBottom: Float
    public var corners: [Float]
    public var borderColor: Color?
    public var borderWidth: Float
    public private(set) var isOpenStart: Bool
    public private(set) var isOpenEnd: Bool

    internal static func nonnegative(_ x: Float) -> Float { x.isFinite ? max(0, x) : 0 }

    public init(
        bg: Color? = nil,
        padLeft: Float = 0,
        padRight: Float = 0,
        padTop: Float = 1,
        padBottom: Float = 1,
        corners: [Float] = [0, 0, 0, 0],
        borderColor: Color? = nil,
        borderWidth: Float = 0
    ) {
        self.bg = bg
        self.padLeft = Self.nonnegative(padLeft)
        self.padRight = Self.nonnegative(padRight)
        self.padTop = Self.nonnegative(padTop)
        self.padBottom = Self.nonnegative(padBottom)
        self.corners = corners.count == 4 ? corners.map(Self.nonnegative) : [0, 0, 0, 0]
        self.borderColor = borderColor
        self.borderWidth = Self.nonnegative(borderWidth)
        self.isOpenStart = false
        self.isOpenEnd = false
    }

    /// Archives from before vertical padding always used a one-point inset.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(bg: values.decodeIfPresent(Color.self, forKey: .bg),
                      padLeft: values.decode(Float.self, forKey: .padLeft),
                      padRight: values.decode(Float.self, forKey: .padRight),
                      padTop: values.decodeIfPresent(Float.self, forKey: .padTop) ?? 1,
                      padBottom: values.decodeIfPresent(Float.self, forKey: .padBottom) ?? 1,
                      corners: values.decode([Float].self, forKey: .corners),
                      borderColor: values.decodeIfPresent(Color.self, forKey: .borderColor),
                      borderWidth: values.decode(Float.self, forKey: .borderWidth))
        isOpenStart = try values.decodeIfPresent(Bool.self, forKey: .isOpenStart) ?? false
        isOpenEnd = try values.decodeIfPresent(Bool.self, forKey: .isOpenEnd) ?? false
    }

    public static func new() -> SpanBox { SpanBox() }
    public func bg(_ color: Color) -> Self { var c = self; c.bg = color; return c }
    public func pad(_ points: Float) -> Self { padX(points, points) }
    public func padX(_ points: Float) -> Self { pad(points) }
    public func pad(_ left: Float, _ right: Float) -> Self { padX(left, right) }
    public func padX(_ left: Float, _ right: Float) -> Self {
        var copy = self
        copy.padLeft = Self.nonnegative(left)
        copy.padRight = Self.nonnegative(right)
        return copy
    }
    public func padY(_ top: Float, _ bottom: Float) -> Self {
        var copy = self
        copy.padTop = Self.nonnegative(top)
        copy.padBottom = Self.nonnegative(bottom)
        return copy
    }
    public func vpad(_ points: Float) -> Self { padY(points, points) }
    public func radius(_ r: Float) -> Self { corners(r, r, r, r) }
    public func corners(_ tl: Float, _ tr: Float, _ br: Float, _ bl: Float) -> Self {
        var copy = self
        copy.corners = [tl, tr, br, bl].map(Self.nonnegative)
        return copy
    }
    public func border(_ color: Color, width: Float = 1.0) -> Self {
        var copy = self
        copy.borderWidth = Self.nonnegative(width)
        copy.borderColor = copy.borderWidth > 0 ? color : nil
        return copy
    }
    public func withOpenEdges(start: Bool, end: Bool) -> Self {
        var copy = self
        copy.isOpenStart = copy.isOpenStart || start
        copy.isOpenEnd = copy.isOpenEnd || end
        return copy
    }
}

/// Spatial text over an already rendered page, or explicitly styled Swift
/// entries that supply their own glyphs. Copies share immutable page geometry.
public struct PositionedText: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var text: String
        public var x: Float
        public var y: Float
        public var style: TextStyle
        public var color: Color?

        public init(text: String, x: Float, y: Float, style: TextStyle = TextStyle(), color: Color? = nil) {
            self.text = text
            self.x = x
            self.y = y
            self.style = style
            self.color = color
        }
    }

    /// Explicit draw commands. Assigning a new list replaces any page overlay.
    public var entries: [Entry] {
        didSet { page = nil }
    }
    internal var page: PositionedTextGeometry?
    public var viewBox: Vec2?

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.page === rhs.page && lhs.entries == rhs.entries && lhs.viewBox == rhs.viewBox
    }

    public init(entries: [Entry] = [], viewBox: Vec2? = nil) {
        self.entries = entries
        self.viewBox = viewBox
    }

    public var isEmpty: Bool { page?.text.isEmpty ?? entries.isEmpty }

    public func viewBox(_ width: Float, _ height: Float) -> Self {
        var copy = self
        copy.viewBox = (width > 0 && height > 0) ? Vec2(width, height) : nil
        return copy
    }
}

/// Multi-caret range inside `TextEdit` (`rune_edit::Caret`).
public struct Caret: Sendable, Equatable, Hashable, Codable {
    public var anchor: Int
    public var focus: Int

    public init(anchor: Int, focus: Int) {
        self.anchor = anchor
        self.focus = focus
    }

    public var isCollapsed: Bool { anchor == focus }
    public var range: Range<Int> { min(anchor, focus)..<max(anchor, focus) }
}

/// Hardware media control key (`rune_edit::MediaKey`).
/// Kept as a standalone public enum in Wave 1A to preserve exhaustive switches on `enum Key` in `RuneKit`.
public enum MediaKey: String, Sendable, Hashable, Codable {
    case playPause
    case play
    case pause
    case next
    case previous
    case stop
    case fastForward
    case rewind
}

/// Full-width background band / accent bar spanning a byte range of lines (`rune::el::LineFill`).
public struct LineFill: Sendable, Equatable, Hashable {
    public var start: Int
    public var end: Int
    public var bg: Color?
    public var leftBarWidth: Float {
        didSet { leftBarWidth = Self.points(leftBarWidth) }
    }
    public var leftBarColor: Color?
    public var radius: Float {
        didSet { radius = Self.points(radius) }
    }
    public private(set) var outsetX: Float
    public private(set) var outsetY: Float

    @inline(__always)
    private static func points(_ value: Float) -> Float { value.isFinite && value > 0 ? value : 0 }

    public init(
        start: Int,
        end: Int,
        bg: Color? = nil,
        leftBarWidth: Float = 0,
        leftBarColor: Color? = nil,
        radius: Float = 0,
        outsetX: Float = 0,
        outsetY: Float = 0
    ) {
        self.start = Int(clamping: UInt32(clamping: start))
        self.end = max(self.start, Int(clamping: UInt32(clamping: end)))
        self.bg = bg
        self.leftBarWidth = Self.points(leftBarWidth)
        self.leftBarColor = leftBarColor
        self.radius = Self.points(radius)
        self.outsetX = Self.points(outsetX)
        self.outsetY = Self.points(outsetY)
    }

    /// The Rune constructor uses a six-point radius. The original Swift
    /// member initializer continues to default to a square band.
    public static func new(start: Int, end: Int) -> LineFill {
        LineFill(start: start, end: end, radius: 6)
    }

    public static func new(_ start: Int, _ end: Int) -> LineFill { new(start: start, end: end) }
    public var range: Range<Int> { max(0, start)..<max(0, start, end) }

    public func bg(_ color: Color) -> Self { var result = self; result.bg = color; return result }

    public func leftBar(width: Float, color: Color) -> Self {
        var result = self
        result.leftBarWidth = width
        result.leftBarColor = result.leftBarWidth > 0 ? color : nil
        return result
    }

    public func leftBar(_ width: Float, _ color: Color) -> Self { leftBar(width: width, color: color) }

    public func radius(_ r: Float) -> Self {
        var result = self
        result.radius = r
        return result
    }

    /// Expand the painted band in points without changing line breaking,
    /// glyph placement, selection geometry or the element's measured size.
    public func outset(_ x: Float, _ y: Float) -> Self {
        var result = self
        result.outsetX = Self.points(x)
        result.outsetY = Self.points(y)
        return result
    }

    public func outsetX(_ x: Float) -> Self { outset(x, outsetY) }
    public func outsetY(_ y: Float) -> Self { outset(outsetX, y) }
    internal var isVisible: Bool { start < end && (bg != nil || (leftBarColor != nil && leftBarWidth > 0)) }
}

/// Inline raster image embedded in a text run or pill (`rune::el::InlineImage`).
public struct InlineImage: Sendable, Equatable, Hashable {
    public var pixels: Pixels
    public var width: Float
    public var ascent: Float
    public var descent: Float
    public var rise: Float
    public var bleed: Float
    public var label: String?

    public init(
        pixels: Pixels,
        width: Float,
        ascent: Float,
        descent: Float,
        rise: Float = 0,
        bleed: Float = 0,
        label: String? = nil
    ) {
        self.pixels = pixels
        self.width = max(0, width)
        self.ascent = max(0, ascent)
        self.descent = max(0, descent)
        self.rise = rise
        self.bleed = max(0, bleed)
        self.label = label
    }

    public static func new(pixels: Pixels, width: Float, ascent: Float, descent: Float) -> InlineImage {
        InlineImage(pixels: pixels, width: width, ascent: ascent, descent: descent)
    }

    public func rise(_ points: Float) -> Self { var c = self; c.rise = points; return c }
    public func bleed(_ points: Float) -> Self { var c = self; c.bleed = max(0, points); return c }
    public func label(_ text: String) -> Self { var c = self; c.label = text; return c }

    public static func == (lhs: InlineImage, rhs: InlineImage) -> Bool {
        lhs.pixels === rhs.pixels
            && lhs.width == rhs.width
            && lhs.ascent == rhs.ascent
            && lhs.descent == rhs.descent
            && lhs.rise == rhs.rise
            && lhs.bleed == rhs.bleed
            && lhs.label == rhs.label
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(pixels))
        hasher.combine(width.bitPattern)
        hasher.combine(ascent.bitPattern)
        hasher.combine(descent.bitPattern)
        hasher.combine(rise.bitPattern)
        hasher.combine(bleed.bitPattern)
        hasher.combine(label)
    }
}

/// Resolved typography of a laid-out text element (`ElementInfo.textStyle`, `rune::ResolvedTextStyle`).
public struct ResolvedTextStyle: Sendable, Equatable, Hashable, Codable {
    public var family: String?
    public var size: Float
    public var weight: Float
    public var lineHeight: Float
    public var tracking: Float
    public var italic: Bool

    public init(
        family: String? = nil,
        size: Float = 14,
        weight: Float = 400,
        lineHeight: Float = 17.5,
        tracking: Float = 0,
        italic: Bool = false
    ) {
        self.family = family
        self.size = size
        self.weight = weight
        self.lineHeight = lineHeight
        self.tracking = tracking
        self.italic = italic
    }
}

/// Visual line metrics returned by `Tx.textLine` (`rune::TextLine`).
public struct TextLine: Sendable, Equatable, Hashable {
    public var rect: [Float]
    public var start: Int
    public var prev: Int?
    public var next: Int?

    public init(rect: [Float], start: Int, prev: Int? = nil, next: Int? = nil) {
        self.rect = rect
        self.start = start
        self.prev = prev
        self.next = next
    }
}

// MARK: - Image, Media & Audio Stubs (`wave1b-rune-image-media`)

/// Sampling filter for `El.pixels` / `El.image` (`rune_image::ImageFilter`).
public enum ImageFilter: String, Sendable, Hashable, Codable {
    case linear
    case nearest

    public static let `default`: ImageFilter = .linear
}

/// Edge wrapping mode for tiled/wrapped `El.pixelsWrap` (`rune_image::PixelsWrap`).
public enum PixelsWrap: String, Sendable, Hashable, Codable {
    case `repeat`
    case mirror
    case extend
}

/// Resource limits for decoding raster/animated images (`rune_image::ImageLimits`).
public struct ImageLimits: Sendable, Equatable, Hashable, Codable {
    public var maxSide: UInt32
    public var maxPixels: UInt64
    public var maxAlloc: UInt64
    public var streamAnimationsOver: UInt64?
    private var sourceSideLimit: UInt32?
    private var sourcePixelLimit: UInt64?
    private var sourceAllocationLimit: UInt64?
    private var stillOnly: Bool?
    private var generateMips: Bool?
    private var releaseAfterUpload: Bool?
    // Internal limits used only during preflight or a scaled decode. Never decoded from user data.
    internal private(set) var usesSourceBudget = false

    private func promoted(allocation: UInt64) -> Self {
        var result = self
        result.maxSide = maxSourceSide
        result.maxPixels = maxSourcePixels
        result.maxAlloc = allocation
        result.usesSourceBudget = true
        return result
    }

    internal var forSourceDecode: Self { promoted(allocation: maxSourceAlloc) }
    internal var forWebScaledPreflight: Self { promoted(allocation: .max) }
    internal var forProbe: Self {
        // A streaming or scaled DCT decoder can read large rasters without a full source buffer.
        // An explicit byte limit still applies to the probe, even if the pixel limit was raised.
        let liftDefault = sourcePixelLimit != nil && effectiveMaxAlloc == IMAGE_MAX_ALLOC
        return promoted(allocation: sourceAllocationLimit ?? (liftDefault ? .max : effectiveMaxAlloc))
    }

    /// Scaled loads can opt into a larger source budget without raising the final raster limits.
    public var maxSourceSide: UInt32 {
        get { sourceSideLimit ?? effectiveMaxSide }
        set { sourceSideLimit = newValue }
    }
    public var maxSourcePixels: UInt64 {
        get { sourcePixelLimit ?? min(maxPixels, IMAGE_MAX_PIXELS) }
        set { sourcePixelLimit = newValue }
    }
    public var maxSourceAlloc: UInt64 {
        get { sourceAllocationLimit ?? effectiveMaxAlloc }
        set { sourceAllocationLimit = newValue }
    }
    /// Generate sub-mips for linear-light minification. Disable for stills drawn 1:1.
    public var mips: Bool {
        get { generateMips ?? true }
        set { generateMips = newValue ? nil : false }
    }

    /// Release CPU pixels after upload for reloadable still images. Metadata survives.
    public var gpuOnly: Bool {
        get { releaseAfterUpload ?? false }
        set { releaseAfterUpload = newValue ? true : nil }
    }

    public var firstFrameOnly: Bool {
        get { stillOnly ?? false }
        set { stillOnly = newValue ? true : nil }
    }

    private enum CodingKeys: String, CodingKey {
        case maxSide, maxPixels, maxAlloc, streamAnimationsOver
        case sourceSideLimit = "maxSourceSide"
        case sourcePixelLimit = "maxSourcePixels"
        case sourceAllocationLimit = "maxSourceAlloc"
        case stillOnly = "firstFrameOnly"
        case generateMips = "mips"
        case releaseAfterUpload = "gpuOnly"
    }

    public static let `default` = ImageLimits()

    public init(
        maxSide: UInt32 = 16_384,
        maxPixels: UInt64 = 64 * 1024 * 1024,
        maxAlloc: UInt64 = 256 * 1024 * 1024,
        streamAnimationsOver: UInt64? = 16 * 1024 * 1024,
        maxSourceSide: UInt32? = nil,
        maxSourcePixels: UInt64? = nil,
        maxSourceAlloc: UInt64? = nil,
        firstFrameOnly: Bool = false,
        mips: Bool = true,
        gpuOnly: Bool = false
    ) {
        self.maxSide = maxSide
        self.maxPixels = maxPixels
        self.maxAlloc = maxAlloc
        self.streamAnimationsOver = streamAnimationsOver
        sourceSideLimit = maxSourceSide
        sourcePixelLimit = maxSourcePixels
        sourceAllocationLimit = maxSourceAlloc
        stillOnly = firstFrameOnly ? true : nil
        generateMips = mips ? nil : false
        releaseAfterUpload = gpuOnly ? true : nil
    }
}

/// PCM sample format (`rune_media::audio::SampleFormat`).
public enum SampleFormat: String, Sendable, Hashable, Codable {
    case i16
    case f32

    public var bytesPerSample: Int {
        switch self {
        case .i16: return 2
        case .f32: return 4
        }
    }
}

/// Native audio backend selection (`rune_media::audio::AudioBackend`).
public enum AudioBackend: String, Sendable, Hashable, Codable {
    case pulseAudio
    case alsa
    case coreAudio
    case wasapi
    case silent
}

/// Playback state of an `AudioOutput` stream (`rune_media::audio::AudioOutputState`).
public enum AudioOutputState: Sendable, Equatable, Hashable {
    case paused
    case playing
    case draining
    case ended
    case deviceLost(String)
}

/// Asynchronous audio stream event (`rune_media::audio::AudioEvent`).
public enum AudioEvent: Sendable, Equatable, Hashable {
    case underrun
    case deviceChanged(sampleRate: UInt32, channels: UInt16)
    case ended
    case deviceLost(String)
}

/// Audio playback clock position (`rune_media::audio::AudioPosition`).
public struct AudioPosition: Sendable, Equatable, Hashable {
    public var heardFrames: UInt64
    public var acceptedFrames: UInt64
    public var sampleRate: UInt32
    public var queuedFrames: UInt64
    public var latencySeconds: Double {
        didSet {
            if oldValue != latencySeconds {
                latency = Self.latency(fromSeconds: latencySeconds, sampleRate: sampleRate)
            }
        }
    }
    /// Time already accepted by the device but not heard, at nanosecond precision.
    public private(set) var latency: Duration

    /// Playback time for the frames heard, truncated to whole nanoseconds.
    public var duration: Duration {
        AudioMachine.framesToDuration(heardFrames, sampleRate: sampleRate)
    }

    public init(heardFrames: UInt64 = 0, acceptedFrames: UInt64? = nil, sampleRate: UInt32 = 48_000, queuedFrames: UInt64 = 0, latencySeconds: Double = 0) {
        self.heardFrames = heardFrames
        self.acceptedFrames = max(heardFrames, acceptedFrames ?? heardFrames)
        self.sampleRate = sampleRate
        self.queuedFrames = queuedFrames
        self.latencySeconds = latencySeconds
        self.latency = Self.latency(fromSeconds: latencySeconds, sampleRate: sampleRate)
    }

    internal init(heardFrames: UInt64, acceptedFrames: UInt64, sampleRate: UInt32,
                  queuedFrames: UInt64, latencyFrames: UInt64) {
        self.heardFrames = heardFrames
        self.acceptedFrames = max(heardFrames, acceptedFrames)
        self.sampleRate = sampleRate
        self.queuedFrames = queuedFrames
        self.latencySeconds = AudioMachine.framesToSeconds(latencyFrames, sampleRate: sampleRate)
        self.latency = AudioMachine.framesToDuration(latencyFrames, sampleRate: sampleRate)
    }

    private static func latency(fromSeconds seconds: Double, sampleRate: UInt32) -> Duration {
        // Preserve exact frame boundaries when reconstructing a public snapshot.
        if let frames = UInt64(exactly: (seconds * Double(sampleRate)).rounded()),
           AudioMachine.framesToSeconds(frames, sampleRate: sampleRate) == seconds {
            return AudioMachine.framesToDuration(frames, sampleRate: sampleRate)
        }
        return MediaDuration.durationFromSeconds(seconds)
    }

    public var heardSeconds: Double {
        sampleRate > 0 ? Double(heardFrames) / Double(sampleRate) : 0
    }
}

/// Errors opening an `AudioOutput` (`rune_media::audio::AudioOutputError`).
public enum AudioOutputError: Error, Sendable, Equatable {
    case invalidSpec(String)
    case unsupported
    case openFailed(String)
}

/// Errors pushing samples into an `AudioOutput` (`rune_media::audio::AudioPushError`).
public enum AudioPushError: Error, Sendable, Equatable {
    case pullMode
    case full
    case draining
    case deviceLost
    case formatMismatch
    case unaligned
}

/// Configuration for opening an `AudioOutput` (`rune_media::audio::AudioOutputSpec`).
public struct AudioOutputSpec: Sendable {
    public var format: SampleFormat
    public var sampleRate: UInt32
    public var channels: UInt16
    public var bufferDurationSeconds: Double
    public var targetLatencySeconds: Double?
    public var negotiatesFormat: Bool
    public var renderCallback: AudioRenderCallback?
    public var volume: Float
    public var muted: Bool
    public var appName: String
    public var streamName: String
    public var waker: Waker?

    public init(
        format: SampleFormat = .f32,
        sampleRate: UInt32 = 48_000,
        channels: UInt16 = 2,
        bufferDurationSeconds: Double = Double(AUDIO_DEFAULT_BUFFER_MS) / 1_000,
        volume: Float = 1.0,
        muted: Bool = false,
        appName: String = "Rune",
        streamName: String = "Audio",
        waker: Waker? = nil,
        targetLatencySeconds: Double? = nil,
        negotiatesFormat: Bool = false,
        renderCallback: AudioRenderCallback? = nil
    ) {
        self.format = format
        self.sampleRate = sampleRate
        self.channels = channels
        self.bufferDurationSeconds = bufferDurationSeconds
        self.volume = volume
        self.muted = muted
        self.appName = appName
        self.streamName = streamName
        self.waker = waker
        self.targetLatencySeconds = targetLatencySeconds
        self.negotiatesFormat = negotiatesFormat
        self.renderCallback = renderCallback
    }
}

/// Audio PCM output stream handle (`rune_media::audio::AudioOutput`).
/// Wave 1B (`rune-image-media`) implements platform backends via `extension AudioOutput`.
public final class AudioOutput: @unchecked Sendable {
    internal let requestedSpec: AudioOutputSpec
    /// The original format request and the currently installed event callback.
    public var spec: AudioOutputSpec {
        guard let engine = lock.withLock({ backendStorage }) else { return requestedSpec }
        return requestedSpec.waker(engine.shared.currentWaker)
    }
    internal let lock = NSLock()
    internal var volumeStorage: Float
    internal var mutedStorage: Bool
    internal var backendStorage: AudioOutputEngine?

    public init(spec: AudioOutputSpec) {
        self.requestedSpec = spec
        self.volumeStorage = spec.volume
        self.mutedStorage = spec.muted
    }

    public var state: AudioOutputState { engine?.shared.currentState ?? .paused }
    public var position: AudioPosition { currentPosition() }
}

/// Seek precision for video thumbnail extraction (`rune_media::video::ThumbnailPrecision`).
public enum ThumbnailPrecision: String, Sendable, Hashable, Codable {
    case exact
    case nearestKeyframe

    public static let `default`: ThumbnailPrecision = .exact
}

/// Batch video thumbnail request (`rune_media::video::ThumbnailRequest`).
public struct ThumbnailRequest: Sendable {
    public var source: MediaSource
    public var headers: [(String, String)]
    public var times: [Double]
    public var maxSize: UInt32
    public var precision: ThumbnailPrecision
    public var waker: Waker?

    public init(
        source: MediaSource,
        headers: [(String, String)] = [],
        times: [Double] = [],
        maxSize: UInt32 = 320,
        precision: ThumbnailPrecision = .exact,
        waker: Waker? = nil
    ) {
        self.source = source
        self.headers = headers
        self.times = times
        self.maxSize = maxSize
        self.precision = precision
        self.waker = waker
    }
}

/// Error describing why a requested video thumbnail failed (`rune_media::video::Thumbnail`).
public struct ThumbnailError: Error, Sendable, Equatable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let message: String

    public init(_ message: String) { self.message = message }
    public init(stringLiteral value: String) { self.message = value }
    public var description: String { message }
}

/// Single requested video thumbnail slot (`rune_media::video::Thumbnail`).
public final class Thumbnail: @unchecked Sendable {
    public let requestedTime: Double
    public let pixels: Pixels
    internal let lock = NSLock()
    internal var outcomeStorage: Result<Double, ThumbnailError>? = nil

    public init(requestedTime: Double, pixels: Pixels = Pixels()) {
        self.requestedTime = requestedTime
        self.pixels = pixels
    }

    public var outcome: Result<Double, ThumbnailError>? { lock.withLock { outcomeStorage } }
    /// Errors are settled but have no picture ready for display.
    public var isReady: Bool { hasSucceeded }
    public var isSettled: Bool { outcome != nil }
}

/// Handle to a running video thumbnail extraction batch (`rune_media::video::Thumbnails`).
/// Wave 1B (`rune-image-media`) implements extraction via `extension Thumbnails`.
public final class Thumbnails: @unchecked Sendable {
    public let items: [Thumbnail]
    internal let batchState: ThumbnailBatchState?

    public init(items: [Thumbnail] = []) {
        self.items = items
        self.batchState = nil
    }

    internal init(state: ThumbnailBatchState) {
        self.items = state.frames
        self.batchState = state
    }

    /// Remaining queued slots settle immediately. A running decoder checks
    /// cancellation on both sides of every frame extraction.
    public func cancel() { batchState?.cancel() }

    deinit { batchState?.cancel() }
}

// MARK: - GPU, Render, System Material & Frame Profiling Stubs (`wave1b-rune-gpu-render`)

/// GPU allocator memory vs. performance policy (`rune_gpu::GpuMemoryPolicy`).
public enum GpuMemoryPolicy: Sendable, Equatable, Hashable {
    case memoryUsage
    case performance
    case manual(blockSize: Range<UInt64>)

    public static let `default`: GpuMemoryPolicy = .memoryUsage
}

/// Device-loss recovery policy (`rune::GpuLossPolicy`).
public enum GpuLossPolicy: String, Sendable, Hashable, Codable {
    case recover
    case terminal

    public static let `default`: GpuLossPolicy = .recover
}

/// Bitset of effect pipelines to prewarm at startup (`rune::PrewarmEffects`).
public struct PrewarmEffects: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let none = PrewarmEffects([])
    public static let blur = PrewarmEffects(rawValue: 1 << 0)
    public static let backdrop = PrewarmEffects(rawValue: 1 << 1)
    public static let layers = PrewarmEffects(rawValue: 1 << 2)
    public static let video = PrewarmEffects(rawValue: 1 << 3)
    public static let all: PrewarmEffects = [.blur, .backdrop, .layers, .video]
}

/// Active rendering engine kind (`rune::RendererKind`).
public enum RendererKind: String, Sendable, Hashable, Codable {
    case gpu
    case cpu

    public static let `default`: RendererKind = .gpu
}

/// Per-element overrides for `El.systemMaterialWith` (`rune::MaterialParams`).
public struct MaterialParams: Sendable, Equatable, Hashable, Codable {
    public var tint: Color?
    public var tintOpacity: Float? {
        didSet { tintOpacity = Self.bounded(tintOpacity, max: 1) }
    }
    public var luminosityOpacity: Float? {
        didSet { luminosityOpacity = Self.bounded(luminosityOpacity, max: 1) }
    }
    public var saturation: Float? {
        didSet { saturation = Self.bounded(saturation, max: Self.maxSaturation) }
    }

    private static func bounded(_ value: Float?, max: Float) -> Float? {
        value.flatMap { clampParam($0, max: max) }
    }

    public static let `default` = MaterialParams()

    public init(
        tint: Color? = nil,
        tintOpacity: Float? = nil,
        luminosityOpacity: Float? = nil,
        saturation: Float? = nil
    ) {
        self.tint = tint
        self.tintOpacity = Self.bounded(tintOpacity, max: 1)
        self.luminosityOpacity = Self.bounded(luminosityOpacity, max: 1)
        self.saturation = Self.bounded(saturation, max: Self.maxSaturation)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            tint: values.decodeIfPresent(Color.self, forKey: .tint),
            tintOpacity: values.decodeIfPresent(Float.self, forKey: .tintOpacity),
            luminosityOpacity: values.decodeIfPresent(Float.self, forKey: .luminosityOpacity),
            saturation: values.decodeIfPresent(Float.self, forKey: .saturation)
        )
    }

    public func tint(_ color: Color) -> Self { var c = self; c.tint = color; return c }
    public func tintOpacity(_ opacity: Float) -> Self { var c = self; c.tintOpacity = opacity; return c }
    public func luminosityOpacity(_ opacity: Float) -> Self { var c = self; c.luminosityOpacity = opacity; return c }
    public func saturation(_ sat: Float) -> Self { var c = self; c.saturation = sat; return c }
}

/// One frame's list of native system material regions (`rune::MaterialFrame`).
public struct MaterialFrame: Sendable, Equatable {
    public var draws: [MaterialDraw]
    public var scale: Float

    public init(draws: [MaterialDraw] = [], scale: Float = 1.0) {
        self.draws = draws
        self.scale = scale
    }
}

/// Presentation completion timestamp event (`rune::FramePresented`).
public struct FramePresented: Sendable, Equatable {
    public var seq: UInt64
    public var window: String?
    public var presentedAt: Double?

    public init(seq: UInt64, window: String? = nil, presentedAt: Double? = nil) {
        self.seq = seq
        self.window = window
        self.presentedAt = presentedAt
    }
}

/// Start/end boundary for a profiled frame stage (`rune::StageBoundary`).
public enum StageBoundary: String, Sendable, Hashable, Codable {
    case begin
    case end
}

/// Fine-grained frame pipeline stage (`rune::FrameStage`).
public enum FrameStage: String, Sendable, Hashable, Codable {
    case redraw
    case displayLink
    case acquire
    case runtime
    case view
    case commit
    case layout
    case text
    case glyphAtlas
    case paint
    case apply
    case upload
    case encode
    case submit
    case present
    case textWarm
    case systemFontFallback
    /// Drain queued input and actions.
    case input
    /// Step animation, scroll, deferred text and post-paint layout reports.
    case motion
    /// Diff the accessibility tree and dispatch changes to the native adapter.
    case a11y
}

/// Event emitted to `App.onFrameStage` (`rune::FrameStageEvent`).
public struct FrameStageEvent: Sendable, Equatable {
    public var at: Double
    public var stage: FrameStage
    public var boundary: StageBoundary
    public var window: String?
    public var seq: UInt64?

    public init(at: Double, stage: FrameStage, boundary: StageBoundary, window: String? = nil, seq: UInt64? = nil) {
        self.at = at
        self.stage = stage
        self.boundary = boundary
        self.window = window
        self.seq = seq
    }
}

/// Window-level key timing event (`rune::WindowKeyEvent`).
public struct WindowKeyEvent: Sendable, Equatable {
    public var at: Double
    public var inputTime: Double?
    public var window: String?
    public var pressed: Bool
    public var isRepeat: Bool
    public var hasFocus: Bool

    public init(
        at: Double,
        inputTime: Double? = nil,
        window: String? = nil,
        pressed: Bool,
        isRepeat: Bool = false,
        hasFocus: Bool = true
    ) {
        self.at = at
        self.inputTime = inputTime
        self.window = window
        self.pressed = pressed
        self.isRepeat = isRepeat
        self.hasFocus = hasFocus
    }
}

/// Window-level focus timing event (`rune::WindowFocusEvent`).
public struct WindowFocusEvent: Sendable, Equatable {
    public var at: Double
    public var window: String?
    public var focused: Bool

    public init(at: Double, window: String? = nil, focused: Bool) {
        self.at = at
        self.window = window
        self.focused = focused
    }
}

/// Per-thread CPU time mark in nanoseconds (`rune::ThreadCpuMark`).
public struct ThreadCpuMark: Sendable, Equatable, Hashable {
    #if os(Windows)
    // Windows may only know the conversion rate after this sample.
    // Keep raw marks distinct from explicit nanosecond inputs.
    internal var units: UInt64
    internal var usesCycles: Bool

    public var nanoseconds: UInt64 {
        get { usesCycles ? UInt64((Self.rawCPUTime(units) ?? 0).rounded()) : units }
        set { units = newValue; usesCycles = false }
    }

    internal init(cycles: UInt64) {
        units = cycles
        usesCycles = true
    }

    public init(nanoseconds: UInt64 = 0) {
        units = nanoseconds
        usesCycles = false
    }
    #else
    public var nanoseconds: UInt64

    public init(nanoseconds: UInt64 = 0) {
        self.nanoseconds = nanoseconds
    }
    #endif
}

// MARK: - Services, Clipboard, Dialog, Popup & Web Stubs (`wave1b-rune-app-services`, `wave1b-rune-platform-web-android`)

/// Errors from the system credential store (`rune::credentials::CredentialError`).
public enum CredentialError: Error, Sendable, Equatable, CustomStringConvertible {
    case empty
    case invalid
    case unsupported
    case denied
    case failed(String)

    public var description: String {
        switch self {
        case .empty: return "empty service or account name"
        case .invalid: return "the credential can't be stored"
        case .unsupported: return "this platform has no credential store"
        case .denied: return "access to the credential store was denied"
        case .failed(let why): return "credential store failed: \(why)"
        }
    }
}

/// Stored credential holding an account name and secret bytes (`rune::credentials::Credential`).
/// `description` and `debugDescription` redact the secret bytes.
public struct Credential: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let account: String
    private let storage: Storage

    /// Always return a caller-owned copy. The allocation shared by credential
    /// values is immutable until its last owner releases and wipes it.
    public var secret: [UInt8] { storage.bytes.withUnsafeBufferPointer { Array($0) } }
    public var secretData: Data { Data(storage.bytes) }
    public var secretString: String? { String(bytes: storage.bytes, encoding: .utf8) }

    private final class Storage: @unchecked Sendable {
        private(set) var bytes: [UInt8]
        init(_ bytes: UnsafeBufferPointer<UInt8>) { self.bytes = Array(bytes) }
        deinit {
            bytes.withUnsafeMutableBufferPointer { buffer in
                if let p = buffer.baseAddress { wipeSecret(p, buffer.count) }
            }
        }
    }

    public init(account: String, secret: [UInt8]) {
        self.account = account
        self.storage = secret.withUnsafeBufferPointer(Storage.init)
    }

    public init(account: String, secretData: Data) {
        self.account = account
        self.storage = secretData.withUnsafeBytes { Storage($0.bindMemory(to: UInt8.self)) }
    }

    init(account: String, copyingSecret bytes: UnsafeBufferPointer<UInt8>) {
        self.account = account
        self.storage = Storage(bytes)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.account.utf8.elementsEqual(rhs.account.utf8) else { return false }
        return lhs.storage.bytes.withUnsafeBufferPointer { a in
            rhs.storage.bytes.withUnsafeBufferPointer { b in equalSecrets(a, b) }
        }
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["account": account, "secret": "<redacted>"])
    }

    public var description: String {
        "Credential(account: \"\(account)\", secret: [redacted \(storage.bytes.count) bytes])"
    }

    public var debugDescription: String { description }
}

/// Impact intensity for `Haptic.impact` (`rune::haptics::ImpactStrength`).
public enum ImpactStrength: String, Sendable, Hashable, Codable {
    case light
    case medium
    case heavy
    case soft
    case rigid
}

/// Tactile feedback cue requested via `Tx.haptic(_:)` (`rune::haptics::Haptic`).
public enum Haptic: Sendable, Equatable, Hashable {
    case selection
    case impact(ImpactStrength)
    case success
    case warning
    case error
    case alignment
    case levelChange
}

/// Outcome of a haptic trigger request (`rune::haptics::HapticOutcome`).
public enum HapticOutcome: String, Sendable, Hashable, Codable {
    case performed
    case throttled
    case unsupported
}

/// Validation or platform error from `Tx.openPath` / `Tx.revealPath` (`rune::open_path::OpenPathError`).
public enum OpenPathError: Error, Sendable, Equatable, CustomStringConvertible {
    case empty
    case invalid
    case unsupported
    case failed(String)

    public var description: String {
        switch self {
        case .empty: return "empty path"
        case .invalid: return "not a valid path"
        case .unsupported: return "opening local paths is not supported on this platform"
        case .failed(let why): return "couldn't open the path: \(why)"
        }
    }
}

/// Action requested for a local path (`rune::open_path::PathAction`).
public enum PathAction: String, Sendable, Hashable, Codable {
    case open
    case reveal
}

/// Queued local path open/reveal request (`rune::open_path::PathRequest`).
public struct PathRequest: Sendable, Equatable, Hashable {
    public var path: String
    public var action: PathAction

    public init(path: String, action: PathAction) {
        self.path = path
        self.action = action
    }
}

/// Error from registering a custom URL scheme (`rune::open_url::UrlSchemeError`).
public enum UrlSchemeError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalid
    case unsupported(String)
    case failed(String)

    public var description: String {
        switch self {
        case .invalid: return "not a URL scheme"
        case .unsupported(let why): return "can't claim a URL scheme here: \(why)"
        case .failed(let why): return "couldn't claim the URL scheme: \(why)"
        }
    }
}

/// Handle to a dynamic URL scheme registration (`rune::open_url::RegisterUrlScheme`).
public final class RegisterUrlScheme: @unchecked Sendable {
    public let scheme: String
    internal let lock = NSLock()
    internal var outcomeStorage: Result<Void, UrlSchemeError>? = nil
    internal var waiters: [CheckedContinuation<Result<Void, UrlSchemeError>, Never>] = []

    public init(scheme: String) {
        self.scheme = scheme
    }

    public var isDone: Bool { lock.withLock { outcomeStorage != nil } }
}

/// Provider abstraction backing a sandboxed / portal `RuneFileHandle` (`rune::file_dialog::FileHandleProvider`).
public protocol FileHandleProvider: Sendable {
    func readData() throws -> Data
    /// Return up to length bytes from the requested offset, or empty data at EOF.
    func readRange(offset: UInt64, length: Int) throws -> Data
    func writeData(_ data: Data) throws
    /// MIME type reported by the source, when known (`FileHandle::mime`, bf28c3b5a).
    var mime: String? { get }
    /// Byte size reported by the source, when known (`FileHandle::size`, bf28c3b5a).
    var size: UInt64? { get }
}

public extension FileHandleProvider {
    func writeData(_ data: Data) throws {
        throw NSError(domain: "RuneFileHandle", code: 1, userInfo: [NSLocalizedDescriptionKey: "this file handle is read-only"])
    }
}

/// Sandboxed or disk-backed file handle returned by file dialogs (`rune::file_dialog::FileHandle`).
/// Named `RuneFileHandle` to avoid shadowing `Foundation.FileHandle` across `Rune`.
public struct RuneFileHandle: Sendable {
    public let name: String
    public let path: String?
    public let provider: (any FileHandleProvider)?

    public init(name: String, path: String? = nil, provider: (any FileHandleProvider)? = nil) {
        self.name = name
        self.path = path
        self.provider = provider
    }

    public func readData() throws -> Data {
        if let provider { return try provider.readData() }
        if let path { return try Data(contentsOf: URL(fileURLWithPath: path)) }
        throw NSError(domain: "RuneFileHandle", code: 2, userInfo: [NSLocalizedDescriptionKey: "no readable backing for \(name)"])
    }

    public func writeData(_ data: Data) throws {
        if let provider { try provider.writeData(data); return }
        if let path { try data.write(to: URL(fileURLWithPath: path), options: .runeFileWrite); return }
        throw NSError(domain: "RuneFileHandle", code: 3, userInfo: [NSLocalizedDescriptionKey: "no writable backing for \(name)"])
    }
}

extension Data.WritingOptions {
    /// WASI lacks the sibling temporary files required for Foundation's atomic replacement.
    static var runeFileWrite: Self {
        #if os(WASI)
        []
        #else
        .atomic
        #endif
    }
}

public typealias FileHandleResult = Result<RuneFileHandle?, FileDialogError>
public typealias FileHandlesResult = Result<[RuneFileHandle]?, FileDialogError>
public typealias FileDialogFilesResult = Result<[String]?, FileDialogError>

/// Alias matching upstream `rune::PopupEntry`.
public typealias PopupEntry = PopupMenuEntry

/// Visual styling for drawn pop-up menus (`rune::PopupMenuStyle`).
public struct PopupMenuStyle: Sendable, Equatable, Hashable {
    public var background: Color?
    public var text: Color?
    public var muted: Color?
    public var separator: Color?
    public var highlight: Color?
    public var fontFamily: String?
    public var fontSize: Float?
    public var lineHeight: Float?
    public var padding: Float?
    public var cornerRadius: Float?
    public var itemCornerRadius: Float?

    public static let `default` = PopupMenuStyle()

    public init(
        background: Color? = nil,
        text: Color? = nil,
        muted: Color? = nil,
        separator: Color? = nil,
        highlight: Color? = nil,
        fontFamily: String? = nil,
        fontSize: Float? = nil,
        lineHeight: Float? = nil,
        padding: Float? = nil,
        cornerRadius: Float? = nil,
        itemCornerRadius: Float? = nil
    ) {
        self.background = background
        self.text = text
        self.muted = muted
        self.separator = separator
        self.highlight = highlight
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.itemCornerRadius = itemCornerRadius
    }
}

/// App-drawn pop-up menu request handed to `App.onPopupMenu` (`rune::PopupMenuRequest`).
public struct PopupMenuRequest: Sendable, Equatable {
    internal let openSignal = PopupOpenSignal(true)

    /// Copies of this request close together. A later menu has its own flag.
    public func isOpen() -> Bool { openSignal.read() }

    public consuming func intoMenu() -> PopupMenu { menu }

    /// Shared by copies of a single presentation, independent of any
    /// other request with an equal menu, key or anchor.
    public var submenuOpenPath: [Int] {
        get { openSignal.submenu }
        nonmutating set { openSignal.submenu = newValue }
    }

    package func updateSubmenu(_ open: Bool?, at path: [Int]) {
        openSignal.update(open, at: path)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.menu == rhs.menu && lhs.anchor == rhs.anchor && lhs.point == rhs.point &&
            lhs.anchorRect == rhs.anchorRect && lhs.minWidth == rhs.minWidth && lhs.positioned == rhs.positioned
    }

    public var menu: PopupMenu
    public var anchor: PopupAnchor
    public var point: PointerPress
    public var anchorRect: [Float]?
    public var minWidth: Float
    public var positioned: String?

    public init(
        menu: PopupMenu,
        anchor: PopupAnchor,
        point: PointerPress,
        anchorRect: [Float]? = nil,
        minWidth: Float = 0,
        positioned: String? = nil
    ) {
        self.menu = menu
        self.anchor = anchor
        self.point = point
        self.anchorRect = anchorRect
        self.minWidth = max(0, minWidth)
        self.positioned = positioned
    }
}

/// Context passed to `El.fieldMenu` when customizing a text field's context menu (`rune::FieldMenuContext`).
public struct FieldMenuContext: Sendable, Equatable {
    public var point: PointerPress
    public var hitOffset: Int?
    public var caret: Int
    public var selection: Range<Int>
    public var misspelledWord: Range<Int>?

    public init(
        point: PointerPress,
        hitOffset: Int? = nil,
        caret: Int = 0,
        selection: Range<Int> = 0..<0,
        misspelledWord: Range<Int>? = nil
    ) {
        self.point = point
        self.hitOffset = hitOffset
        self.caret = caret
        self.selection = selection
        self.misspelledWord = misspelledWord
    }
}

/// Field context-menu interception request handed to `App.onFieldMenu` (`rune::FieldMenuRequest`).
public struct FieldMenuRequest: Sendable, Equatable {
    public var fieldKey: String?
    public var fieldPath: String
    public var point: PointerPress
    public var menu: PopupMenu

    public init(fieldKey: String? = nil, fieldPath: String, point: PointerPress, menu: PopupMenu) {
        self.fieldKey = fieldKey
        self.fieldPath = fieldPath
        self.point = point
        self.menu = menu
    }
}

/// Async clipboard copy error (`rune::CopyError`).
public enum CopyError: Error, Sendable, Equatable {
    case superseded
    case failed(String)
}

/// Async clipboard image copy error (`rune::CopyImageError`).
public enum CopyImageError: Error, Sendable, Equatable {
    case notReady
    case decodeFailed(ImageError)
    case tooLarge
    case superseded
    case failed(String)
}

/// Browser clipboard/dropped file handle (`rune::WebFile`).
public final class WebFile: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let name: String
    public let mimeType: String
    public var mime: String { mimeType }
    public let size: UInt64
    /// Browser identity for JavaScript interop. Native file fixtures have no id.
    public let id: UInt32?
    internal let bytesLoader: (@Sendable () -> Data?)?
    internal let asyncLoader: (@Sendable (Int) async -> Data?)?
    private let release: (@Sendable () -> Void)?

    public init(name: String, mimeType: String = "", size: UInt64 = 0, bytesLoader: (@Sendable () -> Data?)? = nil) {
        self.id = nil
        self.name = name
        self.mimeType = mimeType
        self.size = size
        self.bytesLoader = bytesLoader
        self.asyncLoader = nil
        self.release = nil
    }

    internal init(id: UInt32, name: String, mimeType: String, size: UInt64,
                  bytesLoader: @escaping @Sendable () -> Data?,
                  asyncLoader: (@Sendable (Int) async -> Data?)? = nil, release: (@Sendable () -> Void)?) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.size = size
        self.bytesLoader = bytesLoader
        self.asyncLoader = asyncLoader
        self.release = release
    }

    deinit { release?() }

    public func readBytes() -> Data? { bytesLoader?() }

    public static func == (a: WebFile, b: WebFile) -> Bool {
        a === b || (a.id != nil && a.id == b.id)
    }

    public var description: String { "WebFile(mime: \(mimeType), size: \(size))" }
    public var debugDescription: String { description }
}

/// Rounded clip entry for a DOM-hosted web image (`rune::WebImageClip`).
public struct WebImageClip: Sendable, Equatable {
    public var rect: [Float]
    public var radii: [Float]

    public init(rect: [Float], radii: [Float] = [0, 0, 0, 0]) {
        self.rect = rect
        self.radii = radii
    }
}

/// Paint record for a DOM-hosted `El.webImage` (`rune::WebImageDraw`).
public struct WebImageDraw: Sendable, Equatable {
    public var id: UInt64
    public var url: String
    public var rect: [Float]
    public var radii: [Float]
    public var clip: [Float]?
    public var roundedClips: [WebImageClip]
    public var fit: SurfaceFit?
    public var anchor: (Align, Align)
    public var unscaled: Bool
    public var nearest: Bool
    public var opacity: Float
    public var transform: [Float]?

    public init(
        id: UInt64,
        url: String,
        rect: [Float],
        radii: [Float] = [0, 0, 0, 0],
        clip: [Float]? = nil,
        roundedClips: [WebImageClip] = [],
        fit: SurfaceFit? = nil,
        anchor: (Align, Align) = (.center, .center),
        unscaled: Bool = false,
        nearest: Bool = false,
        opacity: Float = 1.0,
        transform: [Float]? = nil
    ) {
        self.id = id
        self.url = url
        self.rect = rect
        self.radii = radii
        self.clip = clip
        self.roundedClips = roundedClips
        self.fit = fit
        self.anchor = anchor
        self.unscaled = unscaled
        self.nearest = nearest
        self.opacity = opacity
        self.transform = transform
    }

    public static func == (lhs: WebImageDraw, rhs: WebImageDraw) -> Bool {
        lhs.id == rhs.id
            && lhs.url == rhs.url
            && lhs.rect == rhs.rect
            && lhs.radii == rhs.radii
            && lhs.clip == rhs.clip
            && lhs.roundedClips == rhs.roundedClips
            && lhs.fit == rhs.fit
            && lhs.anchor.0 == rhs.anchor.0
            && lhs.anchor.1 == rhs.anchor.1
            && lhs.unscaled == rhs.unscaled
            && lhs.nearest == rhs.nearest
            && lhs.opacity == rhs.opacity
            && lhs.transform == rhs.transform
    }
}

// MARK: - Core El / Runtime / Input / Drop / ARIA Types (`rune::el`, `rune::runtime`, `rune::input`)

/// Cause of the most recent scroll offset change (`rune::ScrollSource`).
public enum ScrollSource: String, Sendable, Hashable, Codable {
    case none
    case direct
    case momentum
    case edgeReturn
    case programmatic

    public static let `default`: ScrollSource = .none
}

/// Seeded layout snapshot for instant first-frame restore (`rune::LayoutSeed`).
public struct LayoutSeed: Sendable, Equatable, Codable {
    public var viewport: [Float]
    public var scale: Float
    public var zoom: Float
    public var rects: [String: [Float]?]

    public init(viewport: [Float] = [0, 0], scale: Float = 1.0, zoom: Float = 1.0, rects: [String: [Float]?] = [:]) {
        self.viewport = viewport
        self.scale = scale
        self.zoom = zoom
        self.rects = rects
    }
}

/// Matched-geometry handover record (`rune::MatchedHandover`).
public struct MatchedHandover: Sendable, Equatable {
    public var from: String
    public var to: String
    public var fromRect: [Float]
    public var toRect: [Float]

    public init(from: String, to: String, fromRect: [Float], toRect: [Float]) {
        self.from = from
        self.to = to
        self.fromRect = fromRect
        self.toRect = toRect
    }
}

/// Opt-in context menu metadata for an image element (`rune::ImageMenu`).
public struct ImageMenu: Sendable, Equatable {
    public enum SaveSource: Sendable, Equatable {
        case bytes(Data)
        case filePath(String)
    }

    public var pixels: Pixels?
    public var save: SaveSource?
    public var fileName: String?
    public var address: String?

    public init(
        pixels: Pixels? = nil,
        save: SaveSource? = nil,
        fileName: String? = nil,
        address: String? = nil
    ) {
        self.pixels = pixels
        self.save = save
        self.fileName = fileName
        self.address = address
    }

    public func saveBytes(_ bytes: Data, fileName: String? = nil) -> Self {
        var c = self; c.save = .bytes(bytes); if let fileName { c.fileName = fileName }; return c
    }

    public func saveFile(_ path: String, fileName: String? = nil) -> Self {
        var c = self; c.save = .filePath(path); if let fileName { c.fileName = fileName }; return c
    }

    public func fileName(_ name: String) -> Self {
        var c = self; c.fileName = name; return c
    }

    public func address(_ url: String) -> Self {
        var c = self; c.address = url; return c
    }

    public static func == (lhs: ImageMenu, rhs: ImageMenu) -> Bool {
        lhs.pixels === rhs.pixels && lhs.save == rhs.save && lhs.fileName == rhs.fileName && lhs.address == rhs.address
    }
}

/// Edge zone for `El.onEdgeDrag` (`rune::SwipeEdge`).
public enum SwipeEdge: String, Sendable, Hashable, Codable {
    case left
    case right
    case top
    case bottom
}

/// macOS Option-as-Alt mode for terminal/IME elements (`rune::OptionAsAlt`).
public enum OptionAsAlt: String, Sendable, Hashable, Codable {
    case none
    case left
    case right
    case both

    public static let `default`: OptionAsAlt = .none
}

/// Content purpose hint published to the platform input method while an `El.imeCursor` caret
/// holds the input method (`El.imePurpose(_:)`, `rune::ImePurpose`, `#2942`).
public enum ImePurpose: String, Sendable, Equatable, Hashable, Codable {
    /// Ordinary text input (the default).
    case normal
    /// Password or secret input.
    case password
    /// Terminal input (e.g. suppresses virtual-keyboard hold-key accent popups on Wayland).
    case terminal

    public static let `default`: ImePurpose = .normal
}

/// Wheel scroll delta in line or point units (`rune::WheelDelta`).
public enum WheelDelta: Sendable, Equatable {
    case lines(dx: Float, dy: Float)
    case points(dx: Float, dy: Float)
}

/// Normalized pointer input event (`rune::PointerInput`).
public enum PointerInput: Sendable, Equatable {
    case move(x: Float, y: Float)
    case down(x: Float, y: Float, button: PointerButton, mods: Mods)
    case up(x: Float, y: Float, button: PointerButton, mods: Mods)
    case wheel(x: Float, y: Float, delta: WheelDelta, mods: Mods, phase: GesturePhase)
    case leave
    case cancel
}

/// Kind of OS drag-and-drop badge description (`rune::DropDescriptionKind`).
public enum DropDescriptionKind: String, Sendable, Hashable, Codable {
    case none
    case copy
    case move
    case link
    case label
    case warning
    case noImage
}

/// Text badge shown beside the OS drag cursor (`rune::DropDescription`).
public struct DropDescription: Sendable, Equatable, Hashable {
    public var kind: DropDescriptionKind
    public var message: String
    public var insertText: String

    public init(kind: DropDescriptionKind, message: String, insertText: String = "") {
        self.kind = kind
        self.message = message
        self.insertText = insertText
    }

    public static func new(_ kind: DropDescriptionKind, _ message: String) -> DropDescription {
        DropDescription(kind: kind, message: message)
    }
    public func insert(_ text: String) -> Self { var c = self; c.insertText = text; return c }
    public static func copyTo(_ target: String) -> DropDescription {
        DropDescription(kind: .copy, message: "Copy to %1", insertText: target)
    }
    public static func moveTo(_ target: String) -> DropDescription {
        DropDescription(kind: .move, message: "Move to %1", insertText: target)
    }
    public static func linkIn(_ target: String) -> DropDescription {
        DropDescription(kind: .link, message: "Link in %1", insertText: target)
    }
    public static func none(_ message: String) -> DropDescription { DropDescription(kind: .none, message: message) }
    public static func label(_ message: String) -> DropDescription { DropDescription(kind: .label, message: message) }
    public static func warning(_ message: String) -> DropDescription { DropDescription(kind: .warning, message: message) }
}

/// Drop target negotiation response (`rune::DropFeedback`).
public struct DropFeedback: Sendable, Equatable, Hashable {
    public var operation: DragOperation?
    public var description: DropDescription?

    private var accepted: DragOperations?

    public init(operation: DragOperation? = nil, description: DropDescription? = nil, accepted: DragOperations? = nil) {
        self.operation = operation
        self.description = description
        self.accepted = accepted
    }

    public static func new(_ operation: DragOperation?) -> DropFeedback { DropFeedback(operation: operation) }
    public static func none() -> DropFeedback { DropFeedback(operation: nil) }
    public static func copy() -> DropFeedback { DropFeedback(operation: .copy) }
    public static func moveFiles() -> DropFeedback { DropFeedback(operation: .move) }
    public static func link() -> DropFeedback { DropFeedback(operation: .link) }
    public static func ask() -> DropFeedback { DropFeedback(operation: .ask) }

    /// Operations accepted by the target, defaulting to just the preferred operation.
    public var acceptedOperations: DragOperations { accepted ?? operation ?? [] }
    public func prefers(_ operation: DragOperation) -> Self { withOperation(operation) }
    public func accepts(_ operations: DragOperations) -> Self { withAccepted(operations) }
    public func withAccepted(_ operations: DragOperations?) -> Self { var c = self; c.accepted = operations; return c }

    internal func constrained(to allowed: DragOperations) -> Self {
        var result = self
        let intersection = accepted?.intersection(allowed)
        result.accepted = intersection
        if let operation, !(intersection ?? allowed).contains(operation) { result.operation = nil }
        return result
    }

    internal func resolvedOperation(_ mods: Mods) -> DragOperation? {
        operation ?? accepted?.resolve(mods)
    }

    public func withOperation(_ operation: DragOperation?) -> Self { var c = self; c.operation = operation; return c }
    public func description(_ description: DropDescription) -> Self { var c = self; c.description = description; return c }
    public func withDescription(_ description: DropDescription?) -> Self { var c = self; c.description = description; return c }
}

/// Alias matching upstream `rune::DragOperations` (Swift's `DragOperation` is already an `OptionSet`).
public typealias DragOperations = DragOperation

public extension DragOperation {
    static let none: Self = []
    /// Concrete actions only. The source can separately offer `.ask`.
    static let all: Self = [.copy, .move, .link]

    static func fromOperation(_ action: DragOperation) -> Self { action }
    func with(_ action: DragOperation) -> Self { union(action) }

    /// Alt or Ctrl+Shift prefers Link, Shift prefers Move, and Ctrl prefers
    /// Copy. Swift also recognizes Command as a Move request. Ask and the
    /// Swift-specific generic target apply only without a concrete operation.
    func resolve(_ mods: Mods) -> DragOperation? {
        if isEmpty { return nil }
        if (mods.alt || (mods.ctrl && mods.shift)) && contains(.link) { return .link }
        if mods.shift && !mods.ctrl && contains(.move) { return .move }
        if mods.ctrl && !mods.shift && contains(.copy) { return .copy }
        if mods.cmd && !mods.ctrl && !mods.alt && contains(.move) { return .move }
        if contains(.copy) { return .copy }
        if contains(.move) { return .move }
        if contains(.link) { return .link }
        if contains(.ask) { return .ask }
        if contains(.generic) { return .generic }
        return nil
    }
}

/// Snapshot of an incoming OS file drag handed to `El.acceptsDrag` / `El.dropFeedback` (`rune::DropInfo`).
public struct DropInfo: Sendable, Equatable {
    public var paths: [URL]
    public var point: PointerEvent?
    public var mods: Mods
    public var allowed: DragOperations
    /// Monotonic identifier of the active file drag (`DropInfo::drag_id`, 08dee131e).
    public var dragId: FileDragId?

    public init(paths: [URL] = [], point: PointerEvent? = nil, mods: Mods = .none, allowed: DragOperations = .copy, dragId: FileDragId? = nil) {
        self.paths = paths
        self.point = point
        self.mods = mods
        self.allowed = allowed
        self.dragId = dragId
    }

    public var defaultOperation: DragOperation? { allowed.resolve(mods) }
}

// MARK: - ARIA / Accessibility Enums (`rune::el::a11y`, `rune::el::input`)

/// ARIA `aria-haspopup` value (`rune::HasPopup`).
public enum HasPopup: String, Sendable, Hashable, Codable {
    case menu
    case listbox
    case tree
    case grid
    case dialog
}

/// ARIA `aria-orientation` value (`rune::Orientation`).
public enum Orientation: String, Sendable, Hashable, Codable {
    case horizontal
    case vertical
}

/// ARIA `aria-autocomplete` value (`rune::AutoComplete`).
public enum AutoComplete: String, Sendable, Hashable, Codable {
    case inline
    case list
    case both
}

/// ARIA `aria-current` value (`rune::Current`).
public enum Current: String, Sendable, Hashable, Codable {
    case page
    case step
    case location
    case date
    case time
    case `true`
}

/// Virtual keyboard hint for text fields (`rune::InputMode`, HTML `inputmode`).
public enum InputMode: String, Sendable, Hashable, Codable {
    case text
    case decimal
    case numeric
    case tel
    case search
    case email
    case url
    case none

    public var htmlValue: String { rawValue }
}

/// The HTML `enterkeyhint` action for the virtual keyboard's Return key.
public enum EnterKeyHint: String, Sendable, Hashable, Codable, CaseIterable {
    case enter, done, go, next, previous, search, send

    public var htmlValue: String { rawValue }
}

/// Autofill / credential hint for text fields (`rune::Autofill`, HTML `autocomplete`).
public enum Autofill: String, Sendable, Hashable, Codable {
    case off
    case name
    case givenName = "given-name"
    case familyName = "family-name"
    case email
    case username
    case newPassword = "new-password"
    case currentPassword = "current-password"
    case oneTimeCode = "one-time-code"
    case organization
    case streetAddress = "street-address"
    case postalCode = "postal-code"
    case country
    case tel
    case url

    public var htmlValue: String { rawValue }
}

/// Protocol for lazily materialized variable-height virtual list items (`rune::VirtualItems`).
public protocol VirtualItems<State>: AnyObject {
    associatedtype State
    var count: Int { get }
    func key(at index: Int) -> String
    func estimatedHeight(at index: Int) -> Float
    func build(at index: Int) -> El<State>
}

public extension VirtualItems {
    func estimatedHeight(at index: Int) -> Float { 44.0 }
}

/// Type-erased wrapper around a `VirtualItems` source stored on `ElColdData`.
public final class AnyVirtualItems<State> {
    private let _count: () -> Int
    private let _key: (Int) -> String
    private let _estimatedHeight: (Int) -> Float
    private let _build: (Int) -> El<State>
    public let identity: ObjectIdentifier

    internal let window: WindowedItemSource<State>?

    internal init(window: WindowedItemSource<State>) {
        self.window = window
        self.identity = window.identity
        self._count = { window.keys().count }
        self._key = { window.keys()[$0] }
        self._estimatedHeight = { _ in 0 }
        self._build = { window.build(window.keys()[$0]) }
    }

    public init<Source: VirtualItems>(_ source: Source) where Source.State == State {
        self.window = nil
        self.identity = ObjectIdentifier(source)
        self._count = { source.count }
        self._key = { source.key(at: $0) }
        self._estimatedHeight = { source.estimatedHeight(at: $0) }
        self._build = { source.build(at: $0) }
    }

    public var count: Int { _count() }
    public func key(at index: Int) -> String { _key(index) }
    public func estimatedHeight(at index: Int) -> Float { _estimatedHeight(index) }
    public func build(at index: Int) -> El<State> { _build(index) }
}
