import Foundation
import RuneMotion
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Env & Commit Generation (`crates/rune/src/runtime/cx.rs`)

/// Immutable view environment snapshot passed to view functions (`rune::Env`).
public struct Env: Sendable, Equatable {
    public var systemDark: Bool
    public var scale: Float

    public init(systemDark: Bool = true, scale: Float = 1.0) {
        self.systemDark = systemDark
        self.scale = scale
    }
}

/// Storage owned by the current native event thread or WebAssembly reactor.
package func runeExecutionLocal<Value: AnyObject>(forKey key: String, create: () -> Value) -> Value {
    let locals = RuneExecutionContext.locals
    if let existing = locals[key] as? Value { return existing }
    let value = create()
    locals[key] = value
    return value
}

enum CommitGenerationStore {
    private final class State { var counter: UInt64 = 0 }

    private static var state: State {
        runeExecutionLocal(forKey: "rune.commitGeneration", create: State.init)
    }

    static func current() -> UInt64 { state.counter }

    @discardableResult
    static func increment() -> UInt64 {
        let current = state
        current.counter &+= 1
        return current.counter
    }
}

/// How many view commits have started on this thread (`rune::commit_generation`).
public func commitGeneration() -> UInt64 {
    CommitGenerationStore.current()
}

// MARK: - View Defaults & Outline (`cx.rs`, `el::Outline`)

/// Focus ring outline geometry and color (`rune::el::Outline`).
public struct Outline: Sendable, Equatable {
    public var width: Float
    public var offset: Float
    public var color: Color

    public init(width: Float, offset: Float, color: Color) {
        self.width = width
        self.offset = offset
        self.color = color
    }
}

/// Default styles and interaction modes declared by a view via `Cx` (`rune::runtime::ViewDefaults`).
public struct ViewDefaults: Sendable, Equatable {
    public var foreground: Color?
    // An unstyled Rust TextSpec starts white until the view supplies a foreground.
    internal var textForeground: Color { foreground ?? .white }
    public var focusRing: Outline?
    public var help: HelpLook?
    public var pressCursor: Cursor?
    public var disabledCursor: Cursor?
    public var webFocus: Bool = false
    public var keyboardFocusOnly: Bool = false
    /// End focus when the current control leaves or loses eligibility.
    public var noFocusRescue: Bool = false
    /// Window-wide Return activation opt-in (`Cx::press_on_return`).
    public var pressOnReturn: Bool = false
    public var forceFocusRings: Bool = false

    public init(
        foreground: Color? = nil,
        focusRing: Outline? = nil,
        help: HelpLook? = nil,
        pressCursor: Cursor? = nil,
        disabledCursor: Cursor? = nil,
        webFocus: Bool = false,
        keyboardFocusOnly: Bool = false,
        pressOnReturn: Bool = false,
        forceFocusRings: Bool = false,
        noFocusRescue: Bool = false
    ) {
        self.foreground = foreground
        self.focusRing = focusRing
        self.help = help
        self.pressCursor = pressCursor
        self.disabledCursor = disabledCursor
        self.webFocus = webFocus
        self.keyboardFocusOnly = keyboardFocusOnly
        self.noFocusRescue = noFocusRescue
        self.pressOnReturn = pressOnReturn
        self.forceFocusRings = forceFocusRings
    }
}

// MARK: - HelpLook (`runtime/input/help_look.rs` — defined in Runtime/HelpTooltip.swift)

// MARK: - ScrollBars (`platform/scroll_bars.rs`, defined in PlatformCommon.swift)

enum SystemScrollBarsScope {
    @TaskLocal static var current: SystemScrollBars?
}

public func systemScrollBars() -> ScrollBars {
    (SystemScrollBarsScope.current ?? SystemScrollBars.current()).bars
}

public func systemScrollerOverlay() -> Bool {
    (SystemScrollBarsScope.current ?? SystemScrollBars.current()).scrollerOverlay
}

public func systemScrollerJumps() -> Bool {
    (SystemScrollBarsScope.current ?? SystemScrollBars.current()).jumpToClick
}

// MARK: - ZoomState (`runtime/zoom.rs`)

/// Page-zoom state (`rune::runtime::zoom::Zoom`).
public struct ZoomState: Sendable, Equatable {
    public var k: Float
    public var window: Vec2
    public var windowScale: Float

    public init(k: Float = 1.0, window: Vec2 = .zero, windowScale: Float = 1.0) {
        self.k = Self.clamp(k)
        self.window = window
        self.windowScale = windowScale
    }

    public static func clamp(_ k: Float) -> Float {
        k.isFinite ? min(max(k, 0.1), 10.0) : 1.0
    }

    public func view() -> (viewport: Vec2, scale: Float) {
        (Vec2(window.x / k, window.y / k), windowScale * k)
    }
}

// MARK: - CxEnvironmentState & Cx Extensions (`runtime/cx.rs`)

final class CxReadsLog: @unchecked Sendable {
    var caretRead: Bool = false
    var selectionRectsRead: Bool = false
    var windowManagerRead = false
    var primaryPointerRead = false
    var layoutReads: [MemoRead] = []

    init() {}

    init(copying other: CxReadsLog) {
        self.caretRead = other.caretRead
        self.selectionRectsRead = other.selectionRectsRead
        self.windowManagerRead = other.windowManagerRead
        self.primaryPointerRead = other.primaryPointerRead
        self.layoutReads = other.layoutReads
    }
}

/// Primary pointer capability reported by browser `(hover: none)` / `(pointer: coarse)` (`platform/web.rs::PrimaryPointer`).
/// Natively `.hover` so `hoverNone` and `touchControls` both return `false`.
public enum PrimaryPointer: Sendable, Equatable, Hashable {
    case hover
    case noHover
    case touch

    public var hoverNone: Bool { self != .hover }
    public var touchControls: Bool { self == .touch }

    public static func from(hover: Bool, coarse: Bool) -> PrimaryPointer {
        switch (hover, coarse) {
        case (false, true): return .touch
        case (false, _): return .noHover
        default: return .hover
        }
    }
}

struct CxEnvironmentState {
    var accessibility: AccessibilityActivity?
    var edr: EdrReadSignal?
    var network: NetworkReadSignal?
    var shaderStatuses: ShaderStatusStore?
    var systemChrome: SystemChromeSignal?
    var wallClock: ViewWallClock?
    var webPage: WebPageState?
    var keymap: KeymapReadSignal?
    var popupOpen: PopupOpenSignal?
    var windowKey: String?
    var titlebarInset: Float = 0.0
    var chrome: ChromeInsets = .zero
    var captionColor: Color? = nil
    var defaults: ViewDefaults = ViewDefaults()
    var titlebar: TitlebarSet = TitlebarSet()
    var systemAccent: SystemAccent = .default
    var systemContrast: SystemContrast? = nil
    var systemIncreasedContrast: Bool = false
    var accessibilityTraits: AccessibilityVisualTraits = []
    var systemReducedTransparency: Bool = false
    var systemTextScale: Float = 1.0
    var systemScrollBars: SystemScrollBars = .default
    var systemReducedMotion: Bool = false
    var systemLanguages: [String]?
    var systemHourCycle: HourCycle?
    var locale: String? = nil
    var safeAreaInsets: SIMD4<Float> = .zero
    var displayFeatures: [DisplayFeature]?
    var keyboardInset: Float = 0.0
    var keyboardInsetTarget: Float = 0
    var keyboardRead: KeyboardReadLatch?
    var primaryPointer: PrimaryPointer = .hover
    var pointerLocked: Bool = false
    var pointerMode: PointerMode = .free
    var isMaximized: Bool = false
    var isFullScreen: Bool = false
    var windowBackdrop: WindowBackdrop = .none
    var keepAwake: Bool = false
    var supportedBackdrops: WindowBackdropSupport = []
    var rendererKind: RendererKind = .gpu
    var renderTier: RenderTier?
    var hasNativeMenubar = false
    var wmState: WindowManagerState = .default
    var reducedMotionOverride: Bool? = nil
    var timeScale: Float = 1.0
    var zoom: Float = 1.0
    /// `Cx.windowSize` (`CxCore::window_size`, `61151c174`): set by the runtime and by a nested stage; `nil` reads
    /// the window's own view-point size.
    var windowSize: Vec2? = nil
    var viewportMetrics: ViewportMetrics?
    var caret: (keyPath: String, rect: [Float])? = nil
    var selectionRects: [[Float]] = []
    var fieldSelectionRects: [String: [[Float]]] = [:]
    var anchorPlacements: [String: (side: Side, align: Align)] = [:]
    var markedTexts: [SelectionMark] = []
    var theme: JsonTheme? = nil
    var reads = CxReadsLog()
}

/// Per-`Runtime` shell environment & clock settings (`runtime/cx.rs`, `system_settings.rs`, `zoom.rs`).
struct RuntimeShellSettings {
    var viewportState = HostViewportState()
    var zoomState: ZoomState
    var isApplyingZoom: Bool = false
    var hasScaledClock: Bool = false
    var lastHostTime: Double = 0.0
    var lastScaleHostTime: Double = 0.0
    var scaledTimeBase: Double = 0.0
    var hostReducedMotion: Bool = false
    var viewTimeScale: Float = 1.0
    var viewDefaults: ViewDefaults = ViewDefaults()
    var captionColor: Color? = nil
    var titlebarInset: Float = 0.0
    var fullScreenTopInset: Float = 0.0
    /// What the native window's controls take of the titlebar, in window points, as the host
    /// last set it (`Runtime::set_chrome_insets`); `nil` until a host sets it, when the
    /// headless derivation from `App::titlebar` stands in (`Runtime::headless_chrome`).
    var hostChromeInsets: ChromeInsets? = nil
    /// A commit's `Cx::set_titlebar` / `Cx::titlebar_height` differed from the last
    /// (`titlebar.set_changed`), for the shell to re-sync its chrome (`take_titlebar_changed`).
    var titlebarSetChanged: Bool = false
    var baseTitlebar: Titlebar? = nil
    var titlebarOverride: TitlebarSet = TitlebarSet()
    var systemAccent: SystemAccent = .default
    var systemContrast: SystemContrast? = nil
    var systemIncreasedContrast: Bool = false
    var accessibilityTraits: AccessibilityVisualTraits = []
    var systemReducedTransparency: Bool = false
    var systemTextScale: Float = 1.0
    var systemLanguages: [String]?
    var systemHourCycle: HourCycle?
    var systemLanguagesOverride = false
    var systemHourCycleOverride = false
    var hourCycleSettingGeneration: UInt64 = 0
    var languagesSettingGeneration: UInt64 = 0
    var languagesGen: UInt64 = 0
    var scrollBarsState: SystemScrollBars = .default
    var safeAreaInsets: SIMD4<Float> = .zero
    var displayFeatures: [DisplayFeature]?
    var keyboard = KeyboardInsetTracker()
    let keyboardRead = KeyboardReadLatch()
    var keyboardInset: Float { keyboard.current }
    var primaryPointer: PrimaryPointer = .hover
    var pointerLocked: Bool = false
    var pointerMode: PointerMode = .free
    var isMaximized: Bool = false
    var isFullScreen: Bool = false
    var windowBackdrop: WindowBackdrop = .none
    var supportedBackdrops: WindowBackdropSupport = []
    var rendererKind: RendererKind = .gpu
    var renderTier: RenderTier?
    var hasNativeMenubar = false
    var wmState: WindowManagerState = .default
    var fullKeyboardAccess: Bool = true
    var windowManagerReadByView = false
    var primaryPointerReadByView = false
    var caretReadByView: Bool = false
    var lastCommittedCaret: (keyPath: String, rect: [Float])? = nil
    var selectionRectsReadByView: Bool = false
    var lastCommittedSelectionRects: [[Float]] = []
    var fieldSelectionReads: [String: [[Float]]] = [:]
    var lastCommittedFieldSelectionRects: [String: [[Float]]] = [:]
    var lastCommittedAnchorPlacements: [String: (side: Side, align: Align)] = [:]
    var theme: JsonTheme? = nil
    var themeRevision: UInt64 = 0

    init(viewport: Vec2 = .zero, pixelScale: Float = 2.0, reducedMotion: Bool = false) {
        self.zoomState = ZoomState(k: 1.0, window: viewport, windowScale: max(pixelScale, 0.5))
        self.hostReducedMotion = reducedMotion
    }

    func scaledTime(at hostNow: Double) -> Double {
        let clampedNow = max(lastHostTime, hostNow)
        if !hasScaledClock && viewTimeScale == 1.0 {
            return clampedNow
        }
        return scaledTimeBase + max(0.0, clampedNow - lastScaleHostTime) * Double(viewTimeScale)
    }

    mutating func advanceClock(to hostNow: Double) -> Double {
        let clampedNow = max(lastHostTime, hostNow)
        lastHostTime = clampedNow
        return scaledTime(at: clampedNow)
    }

    mutating func setSplitAnchor(hostTime: Double, animTime: Double) {
        lastHostTime = hostTime
        lastScaleHostTime = hostTime
        scaledTimeBase = animTime
        hasScaledClock = true
    }

    mutating func setTimeScale(_ newScale: Float, at hostNow: Double) {
        let clamped = min(max(newScale.isFinite ? newScale : 1.0, 0.0), 8.0)
        guard clamped != viewTimeScale || hasScaledClock else { return }
        if !hasScaledClock && clamped == 1.0 { return }
        let anchor = max(lastScaleHostTime, max(lastHostTime, hostNow))
        if !hasScaledClock {
            scaledTimeBase = anchor
            lastScaleHostTime = anchor
            hasScaledClock = true
        } else {
            scaledTimeBase += max(0.0, anchor - lastScaleHostTime) * Double(viewTimeScale)
            lastScaleHostTime = anchor
        }
        viewTimeScale = clamped
    }
}

extension Cx {
    /// Re-tags this context for a nested sub-view over another state type (`Cx::retype`).
    public func retype<T>() -> Cx<T> {
        var out = Cx<T>(
            viewport: untrackedViewport,
            pixelScale: pixelScale,
            systemDark: systemDark,
            reducedMotion: reducedMotion,
            windowFocused: windowFocused,
            focusedKey: snapshotFocusedKey,
            hoveredKey: snapshotHoveredKey,
            pressedKey: snapshotPressedKey,
            waker: waker,
            helpLook: helpLook,
            scrollLookup: scrollLookup,
            scrollMaxLookup: scrollMaxLookup,
            viewportSizeLookup: viewportSizeLookup,
            contentSizeLookup: contentSizeLookup,
            layoutRectLookup: layoutRectLookup,
            layoutCollector: layoutCollector
        )
        out.tabIntoViewEnabled = tabIntoViewEnabled
        out.focusIntoPopoversEnabled = focusIntoPopoversEnabled
        out.optionTabEnabled = optionTabEnabled
        out.pointerReads = pointerReads
        out.providedScope = providedScope
        out.envState = envState
        out.envState.markedTexts = []
        out.envState.reads = CxReadsLog(copying: envState.reads)
        return out
    }

    /// Takes back settings and read dependencies from a `retype`d sub-view without overwriting outer chrome (`Cx::absorb`).
    public mutating func absorb<T>(_ other: Cx<T>) {
        self.reducedMotion = other.reducedMotion
        if let subHelp = other.helpLook {
            self.helpLook = subHelp
        }
        self.envState.reducedMotionOverride = other.envState.reducedMotionOverride
        self.envState.timeScale = other.envState.timeScale
        self.envState.zoom = other.envState.zoom
        self.envState.defaults = other.envState.defaults
        tabIntoViewEnabled = other.tabIntoViewEnabled
        focusIntoPopoversEnabled = other.focusIntoPopoversEnabled
        optionTabEnabled = other.optionTabEnabled
        if other.envState.reads.windowManagerRead { envState.reads.windowManagerRead = true }
        if other.envState.reads.primaryPointerRead { envState.reads.primaryPointerRead = true }
        if other.envState.reads.caretRead {
            self.envState.reads.caretRead = true
        }
        if other.envState.reads.selectionRectsRead {
            self.envState.reads.selectionRectsRead = true
        }
        if !other.envState.markedTexts.isEmpty {
            self.envState.markedTexts.append(contentsOf: other.envState.markedTexts)
        }
        for read in other.envState.reads.layoutReads {
            if let idx = self.envState.reads.layoutReads.firstIndex(where: { $0.sameTarget(as: read) }) {
                self.envState.reads.layoutReads[idx] = read
            } else {
                self.envState.reads.layoutReads.append(read)
            }
        }
    }

    mutating func clearChrome() {
        envState.windowKey = nil
        envState.wmState = .default
        envState.titlebarInset = 0.0
        envState.chrome = .zero
        envState.isMaximized = false
        envState.isFullScreen = false
        envState.windowBackdrop = .none
        envState.supportedBackdrops = []
        envState.rendererKind = .gpu
        envState.renderTier = nil
        envState.hasNativeMenubar = false
    }

    /// Immutable view environment snapshot (`Cx::env`).
    public func env() -> Env {
        Env(systemDark: systemDark, scale: pixelScale)
    }

    /// Live hot-reloadable JSON theme attached to this runtime, if any.
    public func theme() -> JsonTheme? {
        envState.theme
    }

    /// System dark appearance flag (`Cx::system_dark`).
    public func getSystemDark() -> Bool {
        systemDark
    }

    /// Leading inset of the macOS traffic lights (`Cx::titlebar_inset`).
    public func titlebarInset() -> Float {
        envState.titlebarInset
    }

    /// Window chrome control insets in current zoomed view points (`Cx::chrome_insets`).
    public func chromeInsets() -> ChromeInsets {
        envState.chrome
    }

    /// Windows caption button symbol color override (`Cx::caption_color`).
    public mutating func captionColor(_ color: Color) {
        envState.captionColor = color
    }

    /// Default foreground color for unstyled text, icons, and text inputs (`Cx::foreground`).
    public mutating func foreground(_ color: Color) {
        envState.defaults.foreground = color
    }

    /// Default keyboard focus ring style (`Cx::focus_ring`).
    public mutating func focusRing(_ width: Float, _ offset: Float, _ color: Color) {
        envState.defaults.focusRing = Outline(width: width, offset: offset, color: color)
    }

    /// Labelled overload for `focusRing(width:offset:color:)`.
    public mutating func focusRing(width: Float, offset: Float, color: Color) {
        envState.defaults.focusRing = Outline(width: width, offset: offset, color: color)
    }

    /// Tooltip surface, placement, and animation configuration (`Cx::help_look`).
    public mutating func helpLook(_ look: HelpLook) {
        self.helpLook = look
        envState.defaults.help = look
    }

    /// Forces keyboard focus rings on every focusable control during this commit (`Cx::force_focus_rings`).
    public mutating func forceFocusRings() {
        envState.defaults.forceFocusRings = true
    }

    /// Enables web-style tab-stop and focus behavior (`Cx::web_focus`).
    public mutating func webFocus() {
        envState.defaults.webFocus = true
    }

    /// Keep pointer presses from moving keyboard focus onto non-text controls.
    /// Text fields, explicit focus requests, keyboard and reader navigation keep
    /// their own semantics. Override the default with El.focusOnPress().
    public mutating func keyboardFocusOnly(_ enabled: Bool = true) {
        envState.defaults.keyboardFocusOnly = enabled
    }

    /// End keyboard focus when its owner disappears or becomes disabled instead of
    /// moving to a nearby Tab stop. Applies to this window for the current view pass.
    /// Explicit requests, Tab navigation and focus returns continue to work.
    public mutating func noFocusRescue(_ enabled: Bool = true) {
        envState.defaults.noFocusRescue = enabled
    }

    /// Unmodified Return activates any focused focusable control with `onPress` / `onClick`
    /// window-wide, without enabling `webFocus()`'s click-to-focus or Tab-stop changes
    /// (`Cx::press_on_return`).
    public mutating func pressOnReturn() {
        envState.defaults.pressOnReturn = true
    }

    /// Sets the custom titlebar height in window points (`Cx::titlebar_height`).
    public mutating func titlebarHeight(_ points: Float) {
        envState.titlebar.height = max(1.0, points)
    }

    /// Replaces the window's custom titlebar geometry during this commit (`Cx::set_titlebar`).
    public mutating func setTitlebar(_ titlebar: Titlebar) {
        envState.titlebar.titlebar = titlebar
    }

    /// User's system accent color for the current window appearance (`Cx::accent`).
    public func accent() -> Color {
        envState.systemAccent.accent(dark: systemDark)
    }

    /// Keyboard focus ring color for the current window appearance (`Cx::focus_color`).
    public func focusColor() -> Color {
        envState.systemAccent.focus(dark: systemDark)
    }

    /// The OS text selection highlight in the current window appearance.
    public func selectionColor() -> Color {
        envState.systemAccent.selection(dark: systemDark)
    }

    /// Safe-area insets in host points, ordered top, right, bottom, left (`Cx::safe_area`).
    public func safeArea() -> [Float] {
        let insets = envState.safeAreaInsets
        return [insets.x, insets.y, insets.z, insets.w]
    }

    /// The primary pointer can't hover: a browser's `(hover: none)`, a phone's or tablet's touch
    /// screen. What a mouse would reveal on hover (a code block's Copy, a row's actions) should
    /// show without it. False natively. A change re-runs the view (`Cx::hover_none`).
    public func hoverNone() -> Bool {
        envState.reads.primaryPointerRead = true
        return envState.primaryPointer.hoverNone
    }

    /// A page's primary pointer is coarse and can't hover. Use this for a phone or tablet's
    /// controls rather than the viewport width: a narrow window can still have a mouse.
    /// False natively. A change re-runs the view (`Cx::touch_controls`).
    public func touchControls() -> Bool {
        envState.reads.primaryPointerRead = true
        return envState.primaryPointer.touchControls
    }

    /// System high-contrast forced-colors theme, if active (`Cx::system_contrast`).
    public func systemContrast() -> SystemContrast? {
        envState.systemContrast
    }
    /// Whether the system asks for more contrast: macOS's Increase Contrast, or a Windows contrast
    /// theme (when `systemContrast()` is also there). A view can draw its stronger edges for it
    /// while keeping its own colours. A change re-runs the view (`Cx::system_increased_contrast`).
    public func systemIncreasedContrast() -> Bool {
        envState.systemIncreasedContrast
    }

    /// Host OS reduced-motion preference independent of per-commit override (`Cx::system_reduced_motion`).
    public func systemReducedMotion() -> Bool {
        envState.systemReducedMotion
    }

    /// User's "Show scroll bars" preference (`Cx::scroll_bars`).
    public func scrollBars() -> ScrollBars {
        envState.systemScrollBars.bars
    }

    /// Whether scroll bars currently overlay and fade out at rest (`Cx::overlay_scroll_bars`).
    public func overlayScrollBars() -> Bool {
        envState.systemScrollBars.isOverlay
    }

    /// Effective reduced-motion flag for this commit (`Cx::is_reduced_motion`).
    public func isReducedMotion() -> Bool {
        envState.reducedMotionOverride ?? reducedMotion
    }

    /// Overrides reduced-motion for this commit (`Cx::reduced_motion`).
    public mutating func reducedMotion(_ on: Bool) {
        envState.reducedMotionOverride = on
        self.reducedMotion = on
    }

    /// Scales the window's animation clock (`Cx::time_scale`, clamped to `0...8`).
    public mutating func timeScale(_ scale: Float) {
        envState.timeScale = scale.isNaN ? 1.0 : min(max(scale, 0.0), 8.0)
    }

    /// Sets UI page zoom (`Cx::zoom`, clamped to `0.1...10.0`).
    public mutating func zoom(_ k: Float) {
        envState.zoom = ZoomState.clamp(k)
    }

    /// Top inset reserved in macOS fullscreen for the menu bar/notch (`Cx::full_screen_top_inset`).
    public func fullScreenTopInset() -> Float {
        envState.chrome.top
    }

    /// Negotiated window decoration mode (`Cx::decoration_mode`).
    public func decorationMode() -> DecorationMode {
        envState.reads.windowManagerRead = true
        return envState.wmState.decorationMode
    }

    /// Which window edges are tiled by the window manager, if reported (`Cx::tiled_edges`).
    public func tiledEdges() -> TiledEdges? {
        envState.reads.windowManagerRead = true
        return envState.wmState.tiledEdges
    }

    /// Advertised window manager capabilities (`Cx::window_actions`).
    public func windowActions() -> WindowActions {
        envState.reads.windowManagerRead = true
        return envState.wmState.actions
    }

    /// Whether the window is currently maximized (`Cx::is_maximized`).
    public func isMaximized() -> Bool {
        envState.isMaximized
    }

    /// Whether the window is currently fullscreen (`Cx::is_full_screen`).
    public func isFullScreen() -> Bool {
        envState.isFullScreen
    }

    /// Current behind-window backdrop material (`Cx::window_backdrop`).
    public func windowBackdrop() -> WindowBackdrop {
        envState.windowBackdrop
    }

    /// Whether the active platform/window supports `backdrop` (`Cx::window_backdrop_supported`).
    public func windowBackdropSupported(_ backdrop: WindowBackdrop) -> Bool {
        envState.supportedBackdrops.contains(backdrop)
    }

    /// Active renderer backend (`.gpu` or `.cpu`, `Cx::renderer_kind`).
    public func rendererKind() -> RendererKind {
        envState.rendererKind
    }

    /// Default cursor shown over pressable elements that do not set `.cursor(...)` (`Cx::press_cursor`).
    public mutating func pressCursor(_ cursor: Cursor) {
        envState.defaults.pressCursor = cursor
    }

    /// The cursor over disabled controls. Disabled containers leave the
    /// visible gaps between controls to the surface underneath.
    public mutating func disabledCursor(_ cursor: Cursor) {
        envState.defaults.disabledCursor = cursor
    }

    /// Soft keyboard inset from the bottom of the window in points (`Cx::keyboard_inset`).
    public func keyboardInset() -> Float {
        envState.keyboardRead?.record()
        return envState.keyboardInset
    }

    /// System "Reduce transparency" accessibility preference (`Cx::system_reduced_transparency`).
    public func systemReducedTransparency() -> Bool {
        envState.systemReducedTransparency
    }

    /// System preferred font scale multiplier (`Cx::system_text_scale`, `1.0` default).
    public func systemTextScale() -> Float {
        envState.systemTextScale
    }

    /// Whether pointer lock is currently active (`Cx::pointer_locked`).
    public func pointerLocked() -> Bool {
        envState.pointerLocked
    }

    /// Platform-applied programmatic pointer mode (`Cx::pointer_mode`, `#2924`).
    public var pointerMode: PointerMode {
        envState.pointerMode
    }

    /// Ordered BCP-47 system preferred languages (`Cx::system_languages`).
    public func systemLanguages() -> [String] {
        envState.systemLanguages ?? PlatformLanguages.cached()
    }

    /// Active primary BCP-47 locale tag, if known (`Cx::locale`).
    public func locale() -> String? {
        envState.locale ?? systemLanguages().first
    }

    /// Selection highlight rects for the text input `key` in window points (`Cx::field_selection_rects`).
    public func fieldSelectionRects(_ key: String) -> [[Float]] {
        let local = envState.fieldSelectionRects[key] ?? []
        let boxes = MemoScope.readFieldSelectionRects(key, fallback: local)
        envState.reads.layoutReads.append(.fieldSelectionRects(key: key, boxes: boxes))
        return boxes
    }
}

/// Checks whether `key` matches any segment of the focused field's `keyPath` (`cx::caret_of`).
func caretRectForKey(_ caret: (keyPath: String, rect: [Float])?, key: String) -> [Float]? {
    guard let caret else { return nil }
    return FieldSelectionGeometry.matches(caret.keyPath, key: key) ? caret.rect : nil
}

// MARK: - Runtime System Settings & Zoom API (`system_settings.rs`, `zoom.rs`, `titlebar.rs`)

extension Runtime {
    /// Snapshot of the environment in view points, including the current zoom.
    public func env() -> Env { Env(systemDark: systemDark, scale: pixelScale) }

    /// Leading inset of the macOS traffic lights (`Runtime::set_titlebar_inset`).
    public func setTitlebarInset(_ points: Float) {
        if points != cxSettings.titlebarInset {
            cxSettings.titlebarInset = points
            markNeedsCommit()
        }
    }

    public var titlebarInset: Float { cxSettings.titlebarInset }

    /// Base custom titlebar configured by the app (`App::titlebar`).
    public func setBaseTitlebar(_ titlebar: Titlebar?) {
        if titlebar != cxSettings.baseTitlebar {
            cxSettings.baseTitlebar = titlebar
            markNeedsCommit()
        }
    }

    /// Effective titlebar combining app base titlebar and per-commit `Cx::set_titlebar` / `Cx::titlebar_height`.
    public func effectiveTitlebar() -> Titlebar? {
        let ov = cxSettings.titlebarOverride
        if cxSettings.baseTitlebar == nil && ov.titlebar == nil && ov.height == nil {
            return nil
        }
        return ov.over(cxSettings.baseTitlebar ?? Titlebar())
    }

    /// Chrome insets in current zoomed view points, as the view reads them (`Cx::chrome_insets`):
    /// `windowChromeInsets()` over the zoom (`Measurement::chrome`, `insets.zoomed(zoom)`).
    public func chromeInsets() -> ChromeInsets {
        windowChromeInsets().zoomed(cxSettings.zoomState.k)
    }

    /// Sets the system accent palette (`Runtime::set_system_accent`).
    public func setSystemAccent(_ accent: SystemAccent) {
        if accent != cxSettings.systemAccent {
            cxSettings.systemAccent = accent
            markNeedsCommit()
        }
    }

    public func systemAccent() -> SystemAccent { cxSettings.systemAccent }

    /// Sets the system contrast theme (`Runtime::set_system_contrast`).
    public func setSystemContrast(_ contrast: SystemContrast?) {
        if contrast != cxSettings.systemContrast {
            cxSettings.systemContrast = contrast
            cxSettings.languagesGen &+= 1
            markNeedsCommit()
        }
    }

    public func systemContrast() -> SystemContrast? { cxSettings.systemContrast }

    /// What `Cx.systemIncreasedContrast()` reports (`Runtime::set_system_increased_contrast`).
    /// Native windows set it from the system as they open, gain focus, and when its display
    /// options change; headless runs keep false unless `RUNE_INCREASE_CONTRAST=1` (#980/#981).
    public func setSystemIncreasedContrast(_ on: Bool) {
        if on != cxSettings.systemIncreasedContrast {
            cxSettings.systemIncreasedContrast = on
            markNeedsCommit()
        }
    }

    public func systemIncreasedContrast() -> Bool { cxSettings.systemIncreasedContrast }

    /// Sets the host OS reduced-motion preference (`Runtime::set_system_reduced_motion`).
    public func setSystemReducedMotion(_ reduced: Bool) {
        if cxSettings.hostReducedMotion != reduced {
            // The view may override the host preference on the next commit.
            // Keep the effective value and the animation stores in lockstep until then.
            cxSettings.hostReducedMotion = reduced
            markNeedsCommit()
        }
    }

    /// Host accessibility reduced-motion preference (`Runtime::system_reduced_motion`).
    public func systemReducedMotion() -> Bool {
        cxSettings.hostReducedMotion
    }

    /// Updates the unobscured area of this window in logical host points.
    @discardableResult
    public func setSafeAreaInsets(_ insets: SIMD4<Float>) -> Bool {
        var next = insets
        for i in 0..<4 where !next[i].isFinite || next[i] < 0 { next[i] = 0 }
        guard next != cxSettings.safeAreaInsets else { return false }
        cxSettings.safeAreaInsets = next
        cxSettings.languagesGen &+= 1
        markNeedsCommit()
        return true
    }

    /// Updates the host's primary pointer capability (re-runs the view when changed).
    @discardableResult
    public func setPrimaryPointer(_ pointer: PrimaryPointer) -> Bool {
        guard cxSettings.primaryPointer != pointer else { return false }
        cxSettings.primaryPointer = pointer
        markNeedsCommit()
        return true
    }

    /// Pointer capability supplied by a native settings notification. An idle
    /// window that never asked for this capability needs no new frame.
    @discardableResult
    func syncPrimaryPointer(_ pointer: PrimaryPointer) -> Bool {
        guard cxSettings.primaryPointer != pointer else { return false }
        cxSettings.primaryPointer = pointer
        guard cxSettings.primaryPointerReadByView else { return false }
        markNeedsCommit()
        return true
    }

    /// Explicit application overrides request a commit even before a first read.
    @discardableResult
    public func setTouchControls(_ touch: Bool) -> Bool {
        setPrimaryPointer(touch ? .touch : .hover)
    }

    /// Applies browser `(hover, coarse)` pointer capability flags and invalidates on change.
    @discardableResult
    public func setWebPointerCapability(hover: Bool, coarse: Bool) -> Bool {
        setPrimaryPointer(.from(hover: hover, coarse: coarse))
    }

    /// Primary pointer cannot hover (`Cx::hover_none` runtime value, `false` natively).
    public func hoverNone() -> Bool {
        cxSettings.primaryPointer.hoverNone
    }

    /// Primary pointer is coarse and cannot hover (`Cx::touch_controls` runtime value, `false` natively).
    public func touchControls() -> Bool {
        cxSettings.primaryPointer.touchControls
    }

    /// Tab visits every control when on (`Runtime::set_full_keyboard_access`).
    public func setFullKeyboardAccess(_ on: Bool) {
        cxSettings.fullKeyboardAccess = on
    }

    public func fullKeyboardAccess() -> Bool { cxSettings.fullKeyboardAccess }

    /// App override allowing Tab to visit every control (`Runtime::set_tab_visits_controls`).
    public func setTabVisitsControls(_ on: Bool) {
        tabVisitsControls = on
    }

    /// Sets the user's "Show scroll bars" preference (`Runtime::set_system_scroll_bars`).
    public func setSystemScrollBars(_ bars: ScrollBars) {
        let next = SystemScrollBars(
            bars: bars,
            scrollerOverlay: cxSettings.scrollBarsState.scrollerOverlay,
            jumpToClick: cxSettings.scrollBarsState.jumpToClick
        )
        if next != cxSettings.scrollBarsState {
            cxSettings.scrollBarsState = next
            memo.invalidateAll()
            markNeedsCommit()
        }
    }

    public func systemScrollBars() -> ScrollBars { cxSettings.scrollBarsState.bars }

    /// Sets whether the pointing device prefers overlay scroll bars (`Runtime::set_system_scroller_overlay`).
    public func setSystemScrollerOverlay(_ overlay: Bool) {
        let next = SystemScrollBars(
            bars: cxSettings.scrollBarsState.bars,
            scrollerOverlay: overlay,
            jumpToClick: cxSettings.scrollBarsState.jumpToClick
        )
        if next != cxSettings.scrollBarsState {
            cxSettings.scrollBarsState = next
            memo.invalidateAll()
            markNeedsCommit()
        }
    }

    public func systemScrollerOverlay() -> Bool { cxSettings.scrollBarsState.scrollerOverlay }

    /// Sets track-click scroll jump behavior (`Runtime::set_system_scroller_jumps`).
    public func setSystemScrollerJumps(_ jumps: Bool) {
        let next = SystemScrollBars(
            bars: cxSettings.scrollBarsState.bars,
            scrollerOverlay: cxSettings.scrollBarsState.scrollerOverlay,
            jumpToClick: jumps
        )
        if next != cxSettings.scrollBarsState {
            cxSettings.scrollBarsState = next
            memo.invalidateAll()
            markNeedsCommit()
        }
    }

    public func systemScrollerJumps() -> Bool { cxSettings.scrollBarsState.jumpToClick }

    /// Whether scroll bars currently overlay and fade out at rest (`Runtime::overlay_scroll_bars`).
    public func overlayScrollBars() -> Bool { cxSettings.scrollBarsState.isOverlay }

    /// Active view UI zoom (`Runtime::zoom`).
    public func zoom() -> Float { cxSettings.zoomState.k }

    /// Window viewport in unzoomed window points (`Runtime::window_viewport`).
    public func windowViewport() -> Vec2 { cxSettings.zoomState.window }

    /// Window scale in device pixels per window point (`Runtime::window_scale`).
    public func windowScale() -> Float { cxSettings.zoomState.windowScale }

    /// Device pixels per view point (`Runtime::input_scale`, `windowScale * zoom`).
    public func inputScale() -> Float { pixelScale }

    /// Converts a native window point to coordinates for hit testing and input callbacks.
    internal func inputPoint(fromWindow point: Vec2) -> Vec2 {
        let scale = zoom()
        return Vec2(point.x / scale, point.y / scale)
    }

    /// Converts a rect from zoomed view points into window points (`Runtime::to_window`).
    public func toWindow(_ rect: [Float]) -> [Float] {
        rect.map { $0 * cxSettings.zoomState.k }
    }

    /// Updates window-point viewport and scale while preserving the view's current `Cx::zoom` (`Runtime::set_viewport`).
    public func setWindowViewport(_ size: Vec2, pixelScale: Float) {
        cxSettings.zoomState.window = size
        noteInputWindowScale(pixelScale)
        cxSettings.zoomState.windowScale = pixelScale.isFinite ? max(0.5, pixelScale) : 1
        let (vp, sc) = cxSettings.zoomState.view()
        cxSettings.isApplyingZoom = true
        self.viewport = vp
        self.pixelScale = sc
        cxSettings.isApplyingZoom = false
    }

    /// Last committed `ViewDefaults` (`foreground`, `focusRing`, `help`, `webFocus`, `forceFocusRings`).
    public var viewDefaults: ViewDefaults { cxSettings.viewDefaults }

    /// Last committed `Cx::caption_color`.
    public var viewCaptionColor: Color? { cxSettings.captionColor }

    /// Last committed `Cx::time_scale`.
    public var viewTimeScale: Float { cxSettings.viewTimeScale }

    /// Last committed `Cx::set_titlebar` / `Cx::titlebar_height`.
    public var viewTitlebarOverride: TitlebarSet { cxSettings.titlebarOverride }

    /// Pins this runtime's language list independently of future OS updates.
    @discardableResult
    public func setLanguages(_ languages: [String]) -> Bool {
        cxSettings.systemLanguagesOverride = true
        let normalized = PlatformLanguages.normalize(languages)
        guard cxSettings.systemLanguages != normalized else { return false }
        cxSettings.systemLanguages = normalized
        cxSettings.languagesGen &+= 1
        markNeedsCommit()
        return true
    }

    public func setSystemLanguages(_ languages: [String]) {
        _ = setLanguages(languages)
    }

    public func systemLanguages() -> [String] { cxSettings.systemLanguages ?? PlatformLanguages.cached() }

    /// Update only when the effective OS list changed. An override prevents
    /// reading the OS altogether, including expensive registry and JNI calls.
    @discardableResult
    func syncOSLanguages(_ read: () -> [String]) -> Bool {
        guard !cxSettings.systemLanguagesOverride else { return false }
        let normalized = PlatformLanguages.normalize(read())
        guard normalized != systemLanguages() else { return false }
        cxSettings.systemLanguages = normalized
        cxSettings.languagesGen &+= 1
        markNeedsCommit()
        return true
    }

    @discardableResult
    func receivePlatformLanguages(_ languages: [String]) -> Bool {
        // Compare before publishing to the process-wide provider so that a
        // first, as-yet-uncached packet can invalidate a stale window.
        let changed = syncOSLanguages { languages }
        PlatformLanguages.publish(languages)
        return changed
    }

    @discardableResult
    func syncWindowsLanguagesIfChanged() -> Bool {
        let generation = PlatformLanguages.settingGeneration
        guard cxSettings.languagesSettingGeneration != generation else { return false }
        cxSettings.languagesSettingGeneration = generation
        guard cxSettings.systemLanguages != nil || PlatformLanguages.isCached else { return false }
        return syncOSLanguages(Rune.systemLanguages)
    }

    /// Updates the system preferred text scale multiplier (`Runtime::set_system_text_scale`).
    public func setSystemTextScale(_ scale: Float) {
        let clamped = SystemTextScale.sanitize(scale) ?? SystemTextScale.defaultScale
        if clamped != cxSettings.systemTextScale {
            cxSettings.systemTextScale = clamped
            // Upstream system_settings.rs bumps `languages_gen` so memos keyed on the
            // environment rebuild on a text-scale change.
            cxSettings.languagesGen &+= 1
            markNeedsCommit()
        }
    }

    public func systemTextScale() -> Float { cxSettings.systemTextScale }

    /// Updates the system "Reduce transparency" preference (`Runtime::set_system_reduced_transparency`).
    public func setSystemReducedTransparency(_ reduced: Bool) {
        if reduced != cxSettings.systemReducedTransparency {
            cxSettings.systemReducedTransparency = reduced
            markNeedsCommit()
        }
    }

    public func systemReducedTransparency() -> Bool { cxSettings.systemReducedTransparency }

    /// Updates reported fullscreen state (`Runtime::set_full_screen`).
    public func setFullScreenState(_ fullScreen: Bool) {
        if fullScreen != cxSettings.isFullScreen {
            cxSettings.isFullScreen = fullScreen
            markNeedsCommit()
        }
    }

    public func setFullScreen(_ fullScreen: Bool) { setFullScreenState(fullScreen) }

    public func isFullScreen() -> Bool { cxSettings.isFullScreen }

    /// Updates reported maximized state (`Runtime::set_maximized`).
    public func setMaximizedState(_ maximized: Bool) {
        if maximized != cxSettings.isMaximized {
            cxSettings.isMaximized = maximized
            markNeedsCommit()
        }
    }

    public func setMaximized(_ maximized: Bool) { setMaximizedState(maximized) }

    public func isMaximized() -> Bool { cxSettings.isMaximized }

    /// Updates macOS fullscreen top menu bar/notch inset (`Runtime::set_full_screen_top_inset`).
    public func setFullScreenTopInset(_ points: Float) {
        let next = windowChromeInsets().withTop(points)
        guard next.top != fullScreenTopInset() else { return }
        if cxSettings.hostChromeInsets != nil {
            setChromeInsets(next)
        } else {
            // A standalone runtime still derives the other insets from its
            // current view. Changing only the top must not pin that geometry.
            cxSettings.fullScreenTopInset = next.top
            markNeedsCommit()
        }
    }

    public func fullScreenTopInset() -> Float { windowChromeInsets().top }

    /// Updates negotiated window manager decoration/tiling/action state (`Runtime::set_wm_state`).
    public func setWindowManagerState(_ state: WindowManagerState) {
        syncWindowManagerState(state)
    }

    @discardableResult
    func syncWindowManagerState(_ state: WindowManagerState) -> Bool {
        guard state != cxSettings.wmState else { return false }
        cxSettings.wmState = state
        guard cxSettings.windowManagerReadByView else { return false }
        markNeedsCommit()
        return true
    }

    public func windowManagerState() -> WindowManagerState { cxSettings.wmState }

    /// Updates active window backdrop material (`Runtime::set_window_backdrop`).
    public func setWindowBackdrop(_ backdrop: WindowBackdrop) {
        if backdrop != cxSettings.windowBackdrop {
            cxSettings.windowBackdrop = backdrop
            markNeedsCommit()
        }
    }

    public func windowBackdrop() -> WindowBackdrop { cxSettings.windowBackdrop }

    /// Updates supported window backdrop set advertised by the host.
    public func setSupportedWindowBackdrops(_ backdrops: Set<WindowBackdrop>) {
        applyBackdropSupport(WindowBackdropSupport(backdrops))
    }

    public func setWindowBackdropSupported(_ backdrop: WindowBackdrop, _ supported: Bool) {
        var next = cxSettings.supportedBackdrops
        next.set(backdrop, supported: supported)
        applyBackdropSupport(next)
    }

    private func applyBackdropSupport(_ next: WindowBackdropSupport) {
        guard next != cxSettings.supportedBackdrops else { return }
        cxSettings.supportedBackdrops = next
        markNeedsCommit()
    }

    public func windowBackdropSupported(_ backdrop: WindowBackdrop) -> Bool {
        cxSettings.supportedBackdrops.contains(backdrop)
    }

    /// Updates active renderer backend kind (`.gpu` or `.cpu`, `Runtime::set_renderer_kind`).
    public func setRendererKind(_ kind: RendererKind) {
        if kind != cxSettings.rendererKind {
            if kind == .cpu { cpuTakesAtlasesBack() }
            imagePacker.setBacking(kind == .cpu ? .cpu : .gpu)
            cxSettings.rendererKind = kind
            markNeedsCommit()
        }
    }

    public func rendererKind() -> RendererKind { cxSettings.rendererKind }

    /// Updates soft keyboard bottom inset in points (`Runtime::set_keyboard_inset`).
    public func setKeyboardInset(_ points: Float) {
        if cxSettings.keyboard.setImmediate(points) {
            if keyboardInset() > 0 { selectionState.pendingFollowCaret = true }
            keyboardMetricsChanged()
        }
    }

    public func keyboardInset() -> Float { cxSettings.keyboardInset }

    /// Updates pointer-lock state (`Runtime::set_pointer_locked`).
    public func setPointerLocked(_ locked: Bool) {
        if locked != cxSettings.pointerLocked {
            cxSettings.pointerLocked = locked
            markNeedsCommit()
        }
    }

    public func pointerLocked() -> Bool { cxSettings.pointerLocked }

    /// Reads all host OS accessibility & locale preferences (`readSystemAccessibilitySettings`
    /// plus `#2053` `systemLanguages`, `#2575` `systemTextScale`, `#2576` `systemReducedTransparency`).
    @discardableResult
    public func syncHostSystemPreferences(forceReducedMotion: Bool = false) -> Bool {
        let a11yChanged = readSystemAccessibilitySettings(forceReducedMotion: forceReducedMotion)
        #if os(macOS)
        let paletteChanged = syncDesktopPalette(SystemAccent.systemAccent(), bars: SystemScrollBars.current())
        #else
        let paletteChanged = false
        #endif
        let prevRT = cxSettings.systemReducedTransparency
        let prevScale = cxSettings.systemTextScale
        setSystemReducedTransparency(Rune.systemReducedTransparency())
        let languagesChanged = syncOSLanguages(Rune.systemLanguages)
        let hourCycleChanged = syncOSHourCycle()
        setSystemTextScale(Rune.systemTextScale())
        let blinkChanged = refreshSystemCaretBlink()
        return a11yChanged
            || paletteChanged
            || blinkChanged
            || prevRT != cxSettings.systemReducedTransparency
            || languagesChanged
            || hourCycleChanged
            || prevScale != cxSettings.systemTextScale
    }
}
