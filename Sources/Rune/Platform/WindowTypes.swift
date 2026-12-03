import Foundation
import RuneMotion
import RuneRef
#if os(macOS)
import AppKit
import QuartzCore
#endif

// MARK: - Display & Run Options (window/spec.rs)

/// Native display identifier (`rune::NativeDisplayId`).
public enum NativeDisplayId: Hashable, Sendable, Codable {
    case macOS(UInt32)
    case wayland(String)
    case other(UInt64)
}

/// Platform display identifier (`rune::DisplayId`).
public struct RuneDisplayId: Hashable, Sendable, Codable {
    public var native: NativeDisplayId?

    public init(native: NativeDisplayId? = nil) {
        self.native = native
    }
}

/// A display in desktop physical-pixel coordinates (`rune::Display`).
public struct DisplayInfo: Equatable, Sendable {
    public var id: RuneDisplayId?
    public var name: String?
    public var position: (Int32, Int32)
    public var size: (UInt32, UInt32)
    public var scale: Double
    public var primary: Bool

    public init(
        id: RuneDisplayId? = nil,
        name: String? = nil,
        position: (Int32, Int32) = (0, 0),
        size: (UInt32, UInt32) = (1440, 900),
        scale: Double = 2.0,
        primary: Bool = true
    ) {
        self.id = id
        self.name = name
        self.position = position
        self.size = size
        self.scale = scale
        self.primary = primary
    }

    public var nativeId: NativeDisplayId? {
        id?.native
    }

    /// `(x, y, width, height)` in the native global top-left coordinate space.
    public var nativeBounds: [Double] {
        #if os(macOS)
        if case .macOS(let displayId) = nativeId {
            let bounds = DesktopDisplays.bounds(for: displayId)
            if bounds[2] > 0 && bounds[3] > 0 {
                return bounds
            }
        }
        #endif
        let divisor: Double
        if case .wayland = nativeId {
            divisor = max(scale, 0.001)
        } else {
            divisor = 1.0
        }
        return [
            Double(position.0),
            Double(position.1),
            Double(size.0) / divisor,
            Double(size.1) / divisor,
        ]
    }

    /// Usable work area as `(origin, size)` in physical desktop pixels (`Display::work_area`, `#2714`).
    public func workArea() -> ((Int32, Int32), (UInt32, UInt32)) {
        #if os(macOS)
        if case .macOS(let displayId) = nativeId, Thread.isMainThread {
            if let work = MainActor.assumeIsolated({ DesktopDisplays.workArea(for: displayId) }) {
                return work
            }
        }
        #endif
        return (position, size)
    }

    /// Whether this display can represent wide-gamut colors (Display P3) (`Display::wide_color`, `#2087`).
    public func wideColor() -> Bool {
        #if os(macOS)
        if case .macOS(let displayId) = nativeId, Thread.isMainThread {
            return MainActor.assumeIsolated { DesktopDisplays.wideColor(for: displayId) }
        }
        #endif
        return false
    }

    /// Converts an AppKit bottom-up `NSScreen.visibleFrame` rectangle `[x, y, w, h]` into top-down
    /// physical desktop pixels matching `DisplayInfo.position` / `DisplayInfo.size`.
    public static func macOSVisibleFrameToWorkArea(
        primaryHeight: Double,
        visibleFrame: [Double],
        scale: Double
    ) -> ((Int32, Int32), (UInt32, UInt32)) {
        guard visibleFrame.count >= 4 else { return ((0, 0), (0, 0)) }
        let s = (scale > 0 && scale.isFinite) ? scale : 1.0
        let vx = visibleFrame[0]
        let vy = visibleFrame[1]
        let vw = max(0.0, visibleFrame[2])
        let vh = max(0.0, visibleFrame[3])
        let topY = primaryHeight - vy - vh
        let x = Int32((vx * s).rounded())
        let y = Int32((topY * s).rounded())
        let w = UInt32(max(0.0, (vw * s).rounded()))
        let h = UInt32(max(0.0, (vh * s).rounded()))
        return ((x, y), (w, h))
    }

    public static func == (lhs: DisplayInfo, rhs: DisplayInfo) -> Bool {
        lhs.id == rhs.id &&
            lhs.name == rhs.name &&
            lhs.position == rhs.position &&
            lhs.size == rhs.size &&
            lhs.scale == rhs.scale &&
            lhs.primary == rhs.primary
    }
}

// MARK: - Window Attributes Snapshot (window/spec.rs)

/// Snapshot of computed native window creation attributes (mirrors `winit::window::WindowAttributes`).
public struct WindowAttributesSnapshot: Equatable, Sendable {
    public var title: String
    public var innerSize: (Float, Float)
    public var minInnerSize: (Float, Float)
    public var maxInnerSize: (Float, Float)?
    public var position: (Int32, Int32)?
    public var physicalSize: (UInt32, UInt32)?
    public var resizable: Bool
    public var maximizeButtonEnabled: Bool
    public var transparent: Bool
    public var decorations: Bool
    public var visible: Bool
    public var alwaysOnTop: Bool

    public static func == (lhs: WindowAttributesSnapshot, rhs: WindowAttributesSnapshot) -> Bool {
        lhs.title == rhs.title &&
            lhs.innerSize == rhs.innerSize &&
            lhs.minInnerSize == rhs.minInnerSize &&
            lhs.maxInnerSize?.0 == rhs.maxInnerSize?.0 &&
            lhs.maxInnerSize?.1 == rhs.maxInnerSize?.1 &&
            lhs.position?.0 == rhs.position?.0 &&
            lhs.position?.1 == rhs.position?.1 &&
            lhs.physicalSize?.0 == rhs.physicalSize?.0 &&
            lhs.physicalSize?.1 == rhs.physicalSize?.1 &&
            lhs.resizable == rhs.resizable &&
            lhs.maximizeButtonEnabled == rhs.maximizeButtonEnabled &&
            lhs.transparent == rhs.transparent &&
            lhs.decorations == rhs.decorations &&
            lhs.visible == rhs.visible &&
            lhs.alwaysOnTop == rhs.alwaysOnTop
    }
}

// MARK: - WindowPlacement & TitlebarSet (window/spec.rs, window/titlebar.rs)

/// A window's place on the desktop in physical pixels (`rune::WindowPlacement`).
public struct WindowPlacement: Equatable, Sendable {
    public var position: (Int32, Int32)
    public var contentPosition: (Int32, Int32)
    public var contentSize: (UInt32, UInt32)
    public var scale: Double
    public var maximized: Bool
    public var minimized: Bool
    public var fullScreen: Bool
    public var restore: ((Int32, Int32), (UInt32, UInt32))?
    public var display: ((Int32, Int32), (UInt32, UInt32))?
    /// Usable work area of the window's display in physical desktop pixels (`#2714`).
    public var workArea: ((Int32, Int32), (UInt32, UInt32))?

    public init(
        position: (Int32, Int32) = (0, 0),
        contentPosition: (Int32, Int32) = (0, 0),
        contentSize: (UInt32, UInt32) = (0, 0),
        scale: Double = 1.0,
        maximized: Bool = false,
        minimized: Bool = false,
        fullScreen: Bool = false,
        restore: ((Int32, Int32), (UInt32, UInt32))? = nil,
        display: ((Int32, Int32), (UInt32, UInt32))? = nil,
        workArea: ((Int32, Int32), (UInt32, UInt32))? = nil
    ) {
        self.position = position
        self.contentPosition = contentPosition
        self.contentSize = contentSize
        self.scale = scale
        self.maximized = maximized
        self.minimized = minimized
        self.fullScreen = fullScreen
        self.restore = restore
        self.display = display
        self.workArea = workArea
    }

    /// Frame top-left in logical desktop points (`position / scale`) (`WindowPlacement::logical_position`).
    public func logicalPosition() -> (Double, Double) {
        let s = (scale > 0 && scale.isFinite) ? scale : 1.0
        return (Double(position.0) / s, Double(position.1) / s)
    }

    /// Content size in logical points (`contentSize / scale`) (`WindowPlacement::logical_content_size`).
    public func logicalContentSize() -> (Float, Float) {
        let s = (scale > 0 && scale.isFinite) ? scale : 1.0
        return (Float(Double(contentSize.0) / s), Float(Double(contentSize.1) / s))
    }

    /// Usable work area in logical desktop points (`workArea / scale`) (`WindowPlacement::logical_work_area`).
    public func logicalWorkArea() -> ((Double, Double), (Float, Float))? {
        guard let wa = workArea else { return nil }
        let s = (scale > 0 && scale.isFinite) ? scale : 1.0
        return (
            (Double(wa.0.0) / s, Double(wa.0.1) / s),
            (Float(Double(wa.1.0) / s), Float(Double(wa.1.1) / s))
        )
    }

    /// Computes a centered frame rect `[x, y, width, height]` inside `workArea` (falling back to
    /// `display`) using Rune's shared `WindowFrame.target` centering rule (`#3055`).
    public func centeredFrame(
        outerSize: (Float, Float),
        anchor: ResizeAnchor = .topLeft
    ) -> [Float]? {
        guard let area = workArea ?? display, area.1.0 > 0, area.1.1 > 0 else { return nil }
        let visible: [Float] = [Float(area.0.0), Float(area.0.1), Float(area.1.0), Float(area.1.1)]
        let current: [Float] = [visible[0], visible[1], outerSize.0, outerSize.1]
        return WindowFrame.target(current: current, outer: nil, center: true, visible: visible, anchor: anchor)
    }

    public static func == (lhs: WindowPlacement, rhs: WindowPlacement) -> Bool {
        lhs.position == rhs.position &&
            lhs.contentPosition == rhs.contentPosition &&
            lhs.contentSize == rhs.contentSize &&
            lhs.scale == rhs.scale &&
            lhs.maximized == rhs.maximized &&
            lhs.minimized == rhs.minimized &&
            lhs.fullScreen == rhs.fullScreen &&
            lhs.restore?.0.0 == rhs.restore?.0.0 &&
            lhs.restore?.0.1 == rhs.restore?.0.1 &&
            lhs.restore?.1.0 == rhs.restore?.1.0 &&
            lhs.restore?.1.1 == rhs.restore?.1.1 &&
            lhs.display?.0.0 == rhs.display?.0.0 &&
            lhs.display?.0.1 == rhs.display?.0.1 &&
            lhs.display?.1.0 == rhs.display?.1.0 &&
            lhs.display?.1.1 == rhs.display?.1.1 &&
            lhs.workArea?.0.0 == rhs.workArea?.0.0 &&
            lhs.workArea?.0.1 == rhs.workArea?.0.1 &&
            lhs.workArea?.1.0 == rhs.workArea?.1.0 &&
            lhs.workArea?.1.1 == rhs.workArea?.1.1
    }
}

/// Dirty-flagged coalescing watcher for `App.onPlacement` (`window/placement.rs::PlacementWatch`).
public struct PlacementWatch: Sendable {
    public private(set) var isDirty: Bool = false
    public private(set) var last: WindowPlacement? = nil

    public init() {}

    public mutating func markDirty() {
        isDirty = true
    }

    /// Samples only when opted in (`watches`) and marked dirty (or `forceDirty`).
    /// Returns `nil` when unchanged from `last`.
    public mutating func pollIfWatched(
        watches: Bool,
        forceDirty: Bool = false,
        sample: () -> WindowPlacement?
    ) -> WindowPlacement? {
        guard watches else {
            isDirty = false
            return nil
        }
        guard isDirty || forceDirty else { return nil }
        isDirty = false
        guard let current = sample() else { return nil }
        if last == current { return nil }
        last = current
        return current
    }
}

/// Deduplicating geometry watcher for `App.onWindowGeometry` (`window/geometry.rs::GeometryWatch`).
public struct GeometryWatch: Sendable {
    public private(set) var last: WindowGeometry? = nil

    public init() {}

    /// Always reports on `initial`, otherwise only when different from `last`.
    public mutating func observe(_ sample: WindowGeometry, initial: Bool) -> WindowGeometry? {
        if !initial, last == sample { return nil }
        last = sample
        return sample
    }

    public mutating func sampleIfWatched(
        watches: Bool,
        initial: Bool,
        sample: () -> WindowGeometry
    ) -> WindowGeometry? {
        guard watches else { return nil }
        return observe(sample(), initial: initial)
    }
}

// MARK: - Runtime Window Size Limits, Aspect Ratio, Document State, & Collection Behavior

/// Normalized runtime content size limits (`window/spec/limits.rs::WindowSizeLimits`, `#2876`).
public struct WindowSizeLimits: Equatable, Sendable {
    public var min: (Float, Float)
    public var max: (Float, Float)?

    public init(min: (Float, Float)?, max: (Float, Float)?) {
        func cleanMin(_ v: Float) -> Float {
            (v.isFinite && v > 0) ? v : 0
        }
        var m = min.map { (cleanMin($0.0), cleanMin($0.1)) } ?? (0, 0)
        let cleanedMax: (Float, Float)? = max.flatMap { w, h in
            (w.isFinite && h.isFinite && w > 0 && h > 0) ? (w, h) : nil
        }
        if let cm = cleanedMax {
            m = (Swift.min(m.0, cm.0), Swift.min(m.1, cm.1))
        }
        self.min = m
        self.max = cleanedMax
    }

    public var asTuple: ((Float, Float), (Float, Float)?) {
        (min, max)
    }

    public func apply(to options: inout WindowOptions) {
        options.minSize = Vec2(min.0, min.1)
        options.maxSize = max.map { Vec2($0.0, $0.1) }
    }

    public static func == (lhs: WindowSizeLimits, rhs: WindowSizeLimits) -> Bool {
        lhs.min == rhs.min && lhs.max?.0 == rhs.max?.0 && lhs.max?.1 == rhs.max?.1
    }
}

/// Ordered OS window size-limit update step (`window/spec/limits.rs::SizeLimitOp`).
public enum SizeLimitOp: Equatable, Sendable {
    case min(Float, Float)
    case max((Float, Float)?)

    public static func == (lhs: SizeLimitOp, rhs: SizeLimitOp) -> Bool {
        switch (lhs, rhs) {
        case (.min(let a, let b), .min(let c, let d)):
            return a == c && b == d
        case (.max(let a), .max(let b)):
            return a?.0 == b?.0 && a?.1 == b?.1
        default:
            return false
        }
    }
}

/// Plans the minimal ordered sequence of min/max updates without ever leaving `min > max` in between
/// (`window/spec/limits.rs::plan_size_limit_ops`, `#2876`).
public func planSizeLimitOps(
    prev: ((Float, Float), (Float, Float)?),
    next: ((Float, Float), (Float, Float)?)
) -> [SizeLimitOp] {
    let (oldMin, oldMax) = prev
    let (newMin, newMax) = next
    let sameMin = oldMin == newMin
    let sameMax = oldMax?.0 == newMax?.0 && oldMax?.1 == newMax?.1
    if sameMin && sameMax { return [] }
    if sameMax { return [.min(newMin.0, newMin.1)] }
    if sameMin { return [.max(newMax)] }
    let newMinExceedsOldMax = oldMax.map { newMin.0 > $0.0 || newMin.1 > $0.1 } ?? false
    let newMaxBelowOldMin = newMax.map { $0.0 < oldMin.0 || $0.1 < oldMin.1 } ?? false
    if newMinExceedsOldMax && newMaxBelowOldMin {
        return [.max(nil), .min(newMin.0, newMin.1), .max(newMax)]
    } else if newMinExceedsOldMax {
        return [.max(newMax), .min(newMin.0, newMin.1)]
    } else {
        return [.min(newMin.0, newMin.1), .max(newMax)]
    }
}

/// Normalizes a requested window content aspect ratio (`window/spec/options.rs::sanitize_aspect_ratio`, `#2878`).
public func sanitizeAspectRatio(_ ratio: (Float, Float)?) -> (Float, Float)? {
    guard let (w, h) = ratio else { return nil }
    guard w.isFinite, h.isFinite, w > 0, h > 0, (Double(w) / Double(h)).isFinite else { return nil }
    return (w, h)
}

/// Normalizes a represented-file path so empty paths clear it (`normalize_represented_file`, `#2007`).
public func normalizeRepresentedFile(_ path: String?) -> String? {
    guard let path, !path.isEmpty else { return nil }
    return path
}

/// Derives a window title from a represented file path without touching the filesystem (`represented_file_title`).
public func representedFileTitle(_ path: String?) -> String? {
    guard let path, !path.isEmpty else { return nil }
    let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    let last = (trimmed as NSString).lastPathComponent
    return last.isEmpty ? path : last
}

/// Whether `path` explicitly indicates a directory via a trailing slash (`represented_path_is_dir`).
public func representedPathIsDir(_ path: String) -> Bool {
    path.hasSuffix("/")
}

/// Normalizes a per-window desktop application id (`normalize_app_id`).
public func normalizeAppId(_ id: String?) -> String? {
    guard let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

/// Resolves effective desktop application id: per-window override wins over process id (`effective_app_id`).
public func effectiveAppId(window: String?, process: String?) -> String? {
    normalizeAppId(window) ?? normalizeAppId(process)
}

/// AppKit `NSWindow.CollectionBehavior` constants & sanitizer (`window/spec/options.rs`, `#2827`).
public enum MacCollectionBehavior {
    public static let canJoinAllSpaces: UInt = 1 << 0
    public static let moveToActiveSpace: UInt = 1 << 1
    public static let stationary: UInt = 1 << 4
    public static let ignoresCycle: UInt = 1 << 6
    public static let fullScreenAuxiliary: UInt = 1 << 8
    public static let canJoinAllApplications: UInt = 1 << 18

    /// Default behavior for non-launcher overlays: visible across all Spaces.
    public static let overlayPanel: UInt =
        canJoinAllSpaces | stationary | ignoresCycle | fullScreenAuxiliary | canJoinAllApplications

    /// Default behavior for launcher panels: `moveToActiveSpace` without `canJoinAllSpaces` (`#2827`).
    public static let launcherPanel: UInt =
        moveToActiveSpace | stationary | ignoresCycle | fullScreenAuxiliary | canJoinAllApplications

    /// Clears `canJoinAllSpaces` if combined with `moveToActiveSpace` so AppKit never raises `NSInvalidArgumentException`.
    public static func sanitize(_ bits: UInt) -> UInt {
        if (bits & canJoinAllSpaces) != 0 && (bits & moveToActiveSpace) != 0 {
            return bits & ~canJoinAllSpaces
        }
        return bits
    }

    public enum RejoinAction: Equatable, Sendable {
        case none
        case orderOut
        case resetAllSpaces(orderOut: Bool)
    }

    /// Decides what Space-rejoin action to run before `OrderIn` (`rejoin_spaces_action`).
    public static func rejoinSpacesAction(
        behavior: UInt,
        visible: Bool,
        onActiveSpace: Bool
    ) -> RejoinAction {
        let clean = sanitize(behavior)
        if (clean & canJoinAllSpaces) != 0 {
            if visible && onActiveSpace {
                return .none
            }
            return .resetAllSpaces(orderOut: visible)
        } else if (clean & moveToActiveSpace) != 0 && visible && !onActiveSpace {
            return .orderOut
        }
        return .none
    }
}

extension MacWindowOptions {
    /// Effective AppKit `CollectionBehavior` bit mask for a non-activating panel.
    public var panelCollectionBehavior: UInt {
        if let explicit = collectionBehavior {
            return MacCollectionBehavior.sanitize(explicit)
        }
        return launcher ? MacCollectionBehavior.launcherPanel : MacCollectionBehavior.overlayPanel
    }

    /// Sanitized explicit AppKit `CollectionBehavior` override for an ordinary window, if set.
    public var windowCollectionBehavior: UInt? {
        collectionBehavior.map { MacCollectionBehavior.sanitize($0) }
    }

    public func withPortableExclude(_ portable: Bool?) -> MacWindowOptions {
        guard let portable else { return self }
        var copy = self
        copy.excludeFromCapture = portable
        return copy
    }

    public func withRuntimeDocument(
        representedFile runtimeFile: String??,
        documentEdited runtimeEdited: Bool?
    ) -> MacWindowOptions {
        var copy = self
        if let runtimeFile {
            copy.representedFile = normalizeRepresentedFile(runtimeFile)
        }
        if let runtimeEdited {
            copy.documentEdited = runtimeEdited
        }
        return copy
    }
}

extension ResizeAnchor {
    public var pinsRight: Bool {
        self == .topRight || self == .right || self == .bottomRight
    }

    public var centersX: Bool {
        self == .top || self == .center || self == .bottom
    }

    public var pinsBottom: Bool {
        self == .bottomLeft || self == .bottom || self == .bottomRight
    }

    public var centersY: Bool {
        self == .left || self == .center || self == .right
    }

    public var verticalFraction: Float {
        if pinsBottom { return 1.0 }
        if centersY { return 0.5 }
        return 0.0
    }
}

extension ResizeEdge {
    public var cursor: Cursor {
        switch self {
        case .north, .south: return .resizeNs
        case .east, .west: return .resizeEw
        case .northWest, .southEast: return .resizeNwse
        case .northEast, .southWest: return .resizeNesw
        }
    }
}

/// View-level overrides over base titlebar (`TitlebarSet`).
public struct TitlebarSet: Equatable, Sendable {
    public var titlebar: Titlebar?
    public var height: Float?

    public init(titlebar: Titlebar? = nil, height: Float? = nil) {
        self.titlebar = titlebar
        self.height = height
    }

    public func over(_ base: Titlebar) -> Titlebar {
        var resolved = titlebar ?? base
        if let height {
            resolved.height = height
        }
        return resolved
    }
}

extension El {
    /// Marks this element as a titlebar drag region (`El::window_drag`).
    public func windowDrag(_ enabled: Bool = true) -> Self {
        var copy = self
        if enabled {
            copy.runtimeExtras["windowDrag"] = true
        } else {
            copy.runtimeExtras.removeValue(forKey: "windowDrag")
        }
        return copy
    }

    public var isWindowDrag: Bool {
        (runtimeExtras["windowDrag"] as? Bool) == true
    }
}

// MARK: - Window Memory Rest State Machine (#819 window/rest.rs)

/// Pure state machine managing idle GPU resource trimming (`crates/rune/src/window/rest.rs`).
public struct WindowRestMachine: Equatable, Sendable {
    public static let restAfter: TimeInterval = 10.0
    public static let pressedAfter: TimeInterval = 1.0

    public enum State: Equatable, Sendable {
        case rested
        case drawing(due: TimeInterval)
        case idle
    }

    public enum Event: Equatable, Sendable {
        case drew(now: TimeInterval, lowMemory: Bool)
        case unseen
        case woke(now: TimeInterval)
    }

    public enum Effect: Equatable, Sendable {
        case giveBackUnused
        case giveBackAll
    }

    public private(set) var state: State

    public init(state: State = .rested) {
        self.state = state
    }

    public var deadline: TimeInterval? {
        switch state {
        case .drawing(let due):
            return due
        case .rested, .idle:
            return nil
        }
    }

    @discardableResult
    public mutating func step(_ event: Event) -> [Effect] {
        switch (state, event) {
        case (_, .drew(let now, let lowMemory)):
            let delay = lowMemory ? Self.pressedAfter : Self.restAfter
            state = .drawing(due: now + delay)
            return []
        case (.drawing(let due), .woke(let now)) where now >= due:
            state = .idle
            return [.giveBackUnused]
        case (.drawing, .unseen), (.idle, .unseen):
            state = .rested
            return [.giveBackAll]
        case (.drawing, .woke), (.idle, .woke), (.rested, .woke), (.rested, .unseen):
            return []
        }
    }
}

// MARK: - WindowHandle & Request Queue (window/handle.rs)

/// Live frame statistics shared by the runtime and its native window handle.
public typealias WindowSurfaceStats = SurfaceStats

public extension SurfaceStats {
    // Preserve the original WindowSurfaceStats counter accessors.
    var redraws: UInt64 {
        get { totals.redraws }
        set { totals.redraws = newValue }
    }

    var presents: UInt64 {
        get { totals.presents }
        set { totals.presents = newValue }
    }

    var failedDrawables: UInt64 {
        get { totals.failedCount }
        set {
            guard newValue != totals.failedCount else { return }
            totals.occluded = 0
            totals.timeouts = 0
            totals.outdated = newValue
        }
    }

    var loopTurns: UInt64 {
        get { totals.turns }
        set { totals.turns = newValue }
    }

    init(redraws: UInt64 = 0, presents: UInt64 = 0, failedDrawables: UInt64 = 0, loopTurns: UInt64 = 0) {
        self.init(totals: SurfaceCounts(redraws: redraws, presents: presents, outdated: failedDrawables, turns: loopTurns))
    }
}

/// Extended Wave 1B requests delivered via `WindowHandle` without altering the frozen
/// `WindowHandleRequest` enum switched on by Linux/Win32 hosts (`window/handle.rs`).
public enum WindowHandleExtendedRequest: Equatable, Sendable {
    case activate(token: String?)
    case setLogicalPosition(x: Double, y: Double)
    case setExcludeFromCapture(Bool)
    case setColorScheme(ColorScheme)
    case setWindowBackdrop(WindowBackdrop)
    case setResizeAnchor(ResizeAnchor)
    case setSizeLimits(WindowSizeLimits)
    case setAspectRatio(width: Float, height: Float)
    case clearAspectRatio
    case setFullScreen(Bool)
    case placeDisplay(DisplayTarget, OverlayPlacement)
}

/// Thread-safe side-table backing Wave 1B `WindowHandle` extensions without editing frozen `FrameStatsAndEncoded.swift`.
internal final class WindowHandleExtensionStore: @unchecked Sendable {
    static let shared = WindowHandleExtensionStore()

    private final class Entry {
        weak var handle: WindowHandle?
        var displayProvider: (@Sendable () -> DisplayInfo?)?
        var scaleProvider: (@Sendable () -> Double?)?
        var hideNowHandler: (@Sendable () -> Void)?
        var extendedDispatch: (@Sendable (WindowHandleExtendedRequest) -> Void)?
        var queuedExtended: [WindowHandleExtendedRequest] = []
        var startupActivationToken: String?
        /// `TransientOutcome::to_raw` for the current native lifetime (upstream 5c98fb07e).
        var transientOutcomeRaw: UInt8 = 0
        /// Whether a native window currently backs the handle (`transient_outcome` reads `nil` otherwise).
        var transientNativeLive = false

        init(handle: WindowHandle) {
            self.handle = handle
        }
    }

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]

    private func pruneLocked() {
        entries = entries.filter { $0.value.handle != nil }
    }

    private func entryLocked(for handle: WindowHandle) -> Entry {
        let key = ObjectIdentifier(handle)
        if let existing = entries[key], existing.handle === handle {
            return existing
        }
        if entries.count > 64 { pruneLocked() }
        let entry = Entry(handle: handle)
        entries[key] = entry
        return entry
    }

    func send(_ request: WindowHandleExtendedRequest, for handle: WindowHandle) {
        let dispatch: (@Sendable (WindowHandleExtendedRequest) -> Void)? = lock.withLock {
            let entry = entryLocked(for: handle)
            if let d = entry.extendedDispatch {
                return d
            }
            entry.queuedExtended.append(request)
            return nil
        }
        dispatch?(request)
    }

    func bind(
        handle: WindowHandle,
        displayProvider: (@Sendable () -> DisplayInfo?)? = nil,
        scaleProvider: (@Sendable () -> Double?)? = nil,
        hideNowHandler: (@Sendable () -> Void)? = nil,
        extractStartupToken: Bool = false,
        dispatch: @escaping @Sendable (WindowHandleExtendedRequest) -> Void
    ) {
        let remaining: [WindowHandleExtendedRequest] = lock.withLock {
            let entry = entryLocked(for: handle)
            entry.displayProvider = displayProvider
            entry.scaleProvider = scaleProvider
            entry.hideNowHandler = hideNowHandler
            entry.extendedDispatch = dispatch
            let queued = entry.queuedExtended
            entry.queuedExtended.removeAll()
            if extractStartupToken {
                var token: String? = nil
                var out: [WindowHandleExtendedRequest] = []
                for req in queued {
                    if case .activate(let t?) = req, !t.isEmpty {
                        token = t
                        continue
                    }
                    out.append(req)
                }
                entry.startupActivationToken = token
                return out
            }
            return queued
        }
        for req in remaining {
            dispatch(req)
        }
    }

    func unbind(handle: WindowHandle) {
        let dropped: (
            (@Sendable () -> DisplayInfo?)?,
            (@Sendable () -> Double?)?,
            (@Sendable () -> Void)?,
            (@Sendable (WindowHandleExtendedRequest) -> Void)?,
            [WindowHandleExtendedRequest]
        )? = lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            let old = (
                entry.displayProvider,
                entry.scaleProvider,
                entry.hideNowHandler,
                entry.extendedDispatch,
                entry.queuedExtended
            )
            entry.displayProvider = nil
            entry.scaleProvider = nil
            entry.hideNowHandler = nil
            entry.extendedDispatch = nil
            entry.startupActivationToken = nil
            entry.queuedExtended.removeAll()
            return old
        }
        // Drop callbacks/requests strictly outside the lock (`window/handle.rs`, `#c341bcab6`).
        _ = dropped
    }

    func takeStartupToken(for handle: WindowHandle) -> String? {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            let token = entry.startupActivationToken
            entry.startupActivationToken = nil
            return token
        }
    }

    func setTransientOutcomeRaw(_ raw: UInt8, for handle: WindowHandle) {
        lock.withLock { entryLocked(for: handle).transientOutcomeRaw = raw }
    }

    func setTransientNativeLive(_ live: Bool, for handle: WindowHandle) {
        lock.withLock { entryLocked(for: handle).transientNativeLive = live }
    }

    func transientState(for handle: WindowHandle) -> (raw: UInt8, live: Bool) {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return (0, false) }
            return (entry.transientOutcomeRaw, entry.transientNativeLive)
        }
    }

    func takeHeadless(for handle: WindowHandle) -> [WindowHandleExtendedRequest] {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle,
                  entry.extendedDispatch == nil else { return [] }
            let out = entry.queuedExtended
            entry.queuedExtended.removeAll()
            return out
        }
    }

    func display(for handle: WindowHandle) -> DisplayInfo? {
        let provider = lock.withLock { () -> (@Sendable () -> DisplayInfo?)? in
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            return entry.displayProvider
        }
        return provider?()
    }

    func scale(for handle: WindowHandle) -> Double? {
        let provider = lock.withLock { () -> (@Sendable () -> Double?)? in
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            return entry.scaleProvider
        }
        if let s = provider?(), s.isFinite, s > 0 {
            return s
        }
        return handle.placement().map(\.scale).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    func hideNow(for handle: WindowHandle) {
        let handler = lock.withLock { () -> (@Sendable () -> Void)? in
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            return entry.hideNowHandler
        }
        handler?()
        handle.hide()
    }
}

/// Shared parser for `RUNE_KEYBOARD_DISPATCH` and `RUNE_POINTER_DISPATCH` environment overrides
/// (`window/keyboard_dispatch.rs::parse_immediate_or_batched`, `#c341bcab6`).
public enum DispatchPolicyParser {
    /// Returns `true` for immediate overrides (`immediate`/`1`/`true`/`yes`/`on`),
    /// `false` for batched overrides (`batched`/`0`/`false`/`no`/`off`), or `nil` if unrecognized.
    public static func parseImmediateOrBatched(_ raw: String) -> Bool? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "immediate", "1", "true", "yes", "on":
            return true
        case "batched", "0", "false", "no", "off":
            return false
        default:
            return nil
        }
    }
}

extension KeyboardDispatch {
    public static func parseEnv(_ raw: String) -> KeyboardDispatch? {
        DispatchPolicyParser.parseImmediateOrBatched(raw).map { $0 ? .immediate : .batched }
    }
}

extension PointerDispatch {
    public static func parseEnv(_ raw: String) -> PointerDispatch? {
        DispatchPolicyParser.parseImmediateOrBatched(raw).map { $0 ? .immediate : .batched }
    }
}

/// Generic overlay request queue deduplicating `UpdateQueue`, `AfterHiddenQueue`, and `TokenQueue`
/// (`overlay/requests.rs::Queue<F>`, `#c341bcab6`).
///
/// Once `.closed`, `push(_:)` returns the rejected item to the caller so closures are dropped or
/// answered strictly outside the mutex.
public enum OverlayRequestQueue<Element> {
    case open([Element])
    case closed

    public init() {
        self = .open([])
    }

    /// Queues `item` while open, or returns it back when closed so the caller drops it outside the lock.
    @discardableResult
    public mutating func push(_ item: Element) -> Element? {
        switch self {
        case .open(var pending):
            pending.append(item)
            self = .open(pending)
            return nil
        case .closed:
            return item
        }
    }

    /// Takes every queued item while keeping the queue open (or empty when closed).
    public mutating func take() -> [Element] {
        switch self {
        case .open(let pending):
            self = .open([])
            return pending
        case .closed:
            return []
        }
    }

    /// Transitions to `.closed` and returns every previously queued item to drop outside the lock.
    public mutating func close() -> [Element] {
        let old = self
        self = .closed
        switch old {
        case .open(let pending): return pending
        case .closed: return []
        }
    }

    public var isEmpty: Bool {
        switch self {
        case .open(let pending): return pending.isEmpty
        case .closed: return true
        }
    }

    public var isClosed: Bool {
        if case .closed = self { return true }
        return false
    }

    public var count: Int {
        switch self {
        case .open(let pending): return pending.count
        case .closed: return 0
        }
    }
}

extension WindowHandle {
    /// The display this window currently occupies (`WindowHandle::display`, `#2906`).
    public func display() -> DisplayInfo? {
        WindowHandleExtensionStore.shared.display(for: self)
    }

    /// The window's display scale factor without querying full desktop placement (`WindowHandle::scale`, `#1681`).
    public func scale() -> Double? {
        WindowHandleExtensionStore.shared.scale(for: self)
    }

    /// Shows, restores, and focuses the window with an activation token (`WindowHandle::activate`, `#2502`).
    public func activate(_ token: String = "") {
        let cleaned = token.isEmpty ? nil : token
        WindowHandleExtensionStore.shared.send(.activate(token: cleaned), for: self)
        open()
    }

    /// Hides the window synchronously where supported before returning (`WindowHandle::hide_now`, `#2208`).
    public func hideNow() {
        WindowHandleExtensionStore.shared.hideNow(for: self)
    }

    /// Sets the outer position in logical desktop points (`WindowHandle::set_logical_position`).
    public func setLogicalPosition(_ position: (Double, Double)) {
        WindowHandleExtensionStore.shared.send(.setLogicalPosition(x: position.0, y: position.1), for: self)
    }

    /// Sets whether this window is excluded from screen captures (`WindowHandle::set_exclude_from_capture`).
    public func setExcludeFromCapture(_ exclude: Bool) {
        WindowHandleExtensionStore.shared.send(.setExcludeFromCapture(exclude), for: self)
    }

    /// Overrides this window's native light/dark appearance at runtime (`WindowHandle::set_color_scheme`).
    public func setColorScheme(_ scheme: ColorScheme) {
        WindowHandleExtensionStore.shared.send(.setColorScheme(scheme), for: self)
    }

    /// Requests a whole-window system backdrop material at runtime (`WindowHandle::set_window_backdrop`).
    public func setWindowBackdrop(_ backdrop: WindowBackdrop) {
        WindowHandleExtensionStore.shared.send(.setWindowBackdrop(backdrop), for: self)
    }

    /// Sets which edge or corner stays fixed on programmatic resizes (`WindowHandle::set_resize_anchor`).
    public func setResizeAnchor(_ anchor: ResizeAnchor) {
        WindowHandleExtensionStore.shared.send(.setResizeAnchor(anchor), for: self)
    }

    /// Updates this window's min/max content sizes in logical points (`WindowHandle::set_size_limits`, `#2876`).
    public func setSizeLimits(min: (Float, Float)?, max: (Float, Float)?) {
        let limits = WindowSizeLimits(min: min, max: max)
        WindowHandleExtensionStore.shared.send(.setSizeLimits(limits), for: self)
    }

    /// Constrains this window's content aspect ratio during user resizes (`WindowHandle::set_aspect_ratio`, `#2878`).
    public func setAspectRatio(_ ratio: (Float, Float)?) {
        if let clean = sanitizeAspectRatio(ratio) {
            WindowHandleExtensionStore.shared.send(.setAspectRatio(width: clean.0, height: clean.1), for: self)
        } else {
            WindowHandleExtensionStore.shared.send(.clearAspectRatio, for: self)
        }
    }

    /// Enters or leaves full screen (`WindowHandle::set_full_screen`).
    public func setFullScreen(_ enabled: Bool) {
        WindowHandleExtensionStore.shared.send(.setFullScreen(enabled), for: self)
    }

    /// Places the window on `display` according to `placement` (`WindowHandle::place`).
    public func place(_ display: DisplayTarget, placement: OverlayPlacement) {
        WindowHandleExtensionStore.shared.send(.placeDisplay(display, placement), for: self)
        place(PlaceRequest(display: display, placement: placement))
    }

    /// Drains queued Wave 1B extended requests when unbound/headless.
    public func takeExtendedHeadless() -> [WindowHandleExtendedRequest] {
        WindowHandleExtensionStore.shared.takeHeadless(for: self)
    }

    /// Attaches native Wave 1B query providers & extended request dispatch for this handle.
    public func bindExtended(
        displayProvider: (@Sendable () -> DisplayInfo?)? = nil,
        scaleProvider: (@Sendable () -> Double?)? = nil,
        hideNowHandler: (@Sendable () -> Void)? = nil,
        extractStartupToken: Bool = false,
        dispatch: @escaping @Sendable (WindowHandleExtendedRequest) -> Void
    ) {
        WindowHandleExtensionStore.shared.bind(
            handle: self,
            displayProvider: displayProvider,
            scaleProvider: scaleProvider,
            hideNowHandler: hideNowHandler,
            extractStartupToken: extractStartupToken,
            dispatch: dispatch
        )
    }

    public func takeStartupActivationToken() -> String? {
        WindowHandleExtensionStore.shared.takeStartupToken(for: self)
    }

    public func unbindExtended() {
        MacOSRestorableStateRegistry.shared.unregister(self)
        WindowHandleExtensionStore.shared.unbind(handle: self)
    }
}

/// Request sent through a `WindowHandle`, either queued before binding or dispatched live.
public enum WindowHandleRequest: Equatable, Sendable {
    case focus
    case minimize
    case open
    case close
    case show
    case hide
    case setPosition(x: Int32, y: Int32)
    case setAlwaysOnTop(Bool)
    case resize(width: Float, height: Float, animate: Bool)
    case center
    case setTitle(String)
    case setTaskbar(TaskbarState)
    case flash(Bool)
    case setClickThrough(Bool)
}

// MARK: - Multi-Window Host Registry (window/spec.rs)

/// Platform-erased host session protocol created by `AnyWindowSpec`.
public protocol HostedWindowEntry: AnyObject {
    var key: String { get }
    var title: String { get }
    var size: Vec2 { get }
    var minSize: Vec2? { get }
    var fitsContentHeight: Bool { get }
    var darkOverride: Bool? { get }
    var options: WindowOptions { get }
    var macosWindow: MacWindowOptions { get }
    var chrome: Chrome { get }
    var titlebar: Titlebar? { get }
    var openAs: OpenAs { get }
    var inactive: Bool { get }
    var keepRunning: Bool { get }
    var secondary: Bool { get }
    var handle: WindowHandle { get }

    func createRuntime(pixelScale: Float, systemDark: Bool, reducedMotion: Bool, waker: Waker) -> AnyObject
    func frame(runtimeObj: AnyObject, at time: Double) -> RefScene
    /// The runtime as its host's `CoveredWindowDriver` drives it (`covered_step`, #995).
    func coveredRuntime(runtimeObj: AnyObject) -> any CoveredWindowRuntime
    func applyViewport(runtimeObj: AnyObject, viewport: Vec2, pixelScale: Float)
    func stepViewport(runtimeObj: AnyObject, viewport: Vec2, pixelScale: Float)
    func takeWindowFrameRequest(runtimeObj: AnyObject) -> WindowFrameRequest?
    func runtimeViewport(runtimeObj: AnyObject) -> Vec2
    func setWindowResting(runtimeObj: AnyObject, resting: Bool)
    func applyAppStateUpdates(runtimeObj: AnyObject, at now: Double)
    func applyAppStateUpdates(runtimeObj: AnyObject, at now: Double, shortcutGuard: ShortcutGuard?)
    func markMenusRunning(_ running: Bool)
    @MainActor func syncNativeMenus(
        runtimeObj: AnyObject,
        appliedRevision: inout UInt64,
        nowProvider: @escaping () -> Double,
        onDispatched: @escaping () -> Void
    )
    func helpRegionsList(runtimeObj: AnyObject) -> [(MotionRect, String)]
    func setFocused(runtimeObj: AnyObject, focused: Bool)
    /// The system's accessibility display options changed: re-read reduced motion, contrast and Increase Contrast.
    func readSystemAccessibilitySettings(runtimeObj: AnyObject, forceReducedMotion: Bool)
    func setSystemDark(runtimeObj: AnyObject, dark: Bool)
    func windowTitle(runtimeObj: AnyObject) -> String?
    func quitRequested(runtimeObj: AnyObject) -> Bool
    func relaunchRequested(runtimeObj: AnyObject) -> Bool
    func isAnimating(runtimeObj: AnyObject) -> Bool
    func pointerMove(runtimeObj: AnyObject, to: Vec2, mods: Mods, at: Double)
    /// Dispatches platform input `body` in the scope holding when it arrived (`Runtime.hostInput`).
    func hostInput(runtimeObj: AnyObject, kind: HostInputKind, eventTimestamp: Double?, _ body: () -> Void)
    func pointerExit(runtimeObj: AnyObject, at: Double)
    func pointerDown(runtimeObj: AnyObject, at: Vec2, button: PointerButton, mods: Mods, at: Double)
    func pointerUp(runtimeObj: AnyObject, at: Vec2, button: PointerButton, mods: Mods, at: Double)
    func wheel(runtimeObj: AnyObject, event: WheelEvent, at: Vec2, now: Double)
    func keyDown(runtimeObj: AnyObject, event: KeyEvent, at: Double) -> Bool
    @MainActor func keyDownWithClipboardSync(runtimeObj: AnyObject, event: KeyEvent, isRepeat: Bool, at: Double) -> Bool
    func fileDrop(runtimeObj: AnyObject, event: FileDropPhase, at: Double)
    func acceptsDrop(runtimeObj: AnyObject, urls: [URL], at: Vec2) -> Bool
    func takePopup(runtimeObj: AnyObject) -> Result<PopupShow, PopupMenuError>?
    func resolvePopup(runtimeObj: AnyObject, picked: String?)
    func cancelPopups(runtimeObj: AnyObject)
    func takeFileDialog(runtimeObj: AnyObject) -> FileDialogPending?
    func answerFileDialog(runtimeObj: AnyObject, id: UInt64, result: FileDialogResult)
    func cancelFileDialogs(runtimeObj: AnyObject, at: Double)
    func takeDragOutStart(runtimeObj: AnyObject) -> DragOutStart?
    @MainActor func syncWindowChrome(runtimeObj: AnyObject, window: AnyObject)
    func takeTitlebarChanged(runtimeObj: AnyObject) -> Bool
    func finishDragOut(runtimeObj: AnyObject, outcome: DragOutcome, at: Double)
    func copyTitlebarDragHits(runtimeObj: AnyObject, point: Vec2) -> Bool
    func runQuitHook(runtimeObj: AnyObject)
    func runReopenHook(runtimeObj: AnyObject, hasVisibleWindows: Bool) -> Bool
    func runOpenUrlHook(runtimeObj: AnyObject, url: String)
    func fireOnCreated()
    func fireOnReady()
    func trimIdleCaches(runtimeObj: AnyObject, at now: Double)
    func viewCommitCount(runtimeObj: AnyObject) -> Int
    func dispatchModifiers(runtimeObj: AnyObject, mods: Mods, at: Double)
    func hasFocusedTextInput(runtimeObj: AnyObject) -> Bool
    func hasImeTarget(runtimeObj: AnyObject) -> Bool
    func imeOptionAsAlt(runtimeObj: AnyObject) -> Bool
    func hasSecureFocus(runtimeObj: AnyObject) -> Bool
    func consumeImeReset(runtimeObj: AnyObject) -> Bool
    func focusedImeSnapshot(runtimeObj: AnyObject) -> ImeText?
    func focusedCaretRect(runtimeObj: AnyObject) -> MotionRect?
    @discardableResult func dispatchImeEvent(runtimeObj: AnyObject, event: ImeEvent, at: Double) -> Bool
    func currentCursor(runtimeObj: AnyObject) -> Cursor
    func accessibilitySnapshot(runtimeObj: AnyObject) -> AccessibilityNode
    /// `Tx::announce`'s window live region (`Runtime.a11yAnnouncement`).
    func accessibilityAnnouncement(runtimeObj: AnyObject) -> AccessibilityAnnouncement
    /// Keeps the runtime dirty while the accessibility adapter holds words back (#980).
    func markAccessibilityDirty(runtimeObj: AnyObject)
    @discardableResult func performAccessibilityAction(runtimeObj: AnyObject, id: String, action: AccessibilityAction, at: Double) -> Bool
    @discardableResult func selectAccessibilityText(runtimeObj: AnyObject, id: String, range: Range<Int>, at: Double) -> Bool
    @discardableResult func performAccessibilitySetValue(runtimeObj: AnyObject, id: String, value: AccessibilityActionValue, at: Double) -> Bool
    func shortcutRegistry(runtimeObj: AnyObject) -> ShortcutRegistry?
    var hasAppGlobalShortcuts: Bool { get }
    func attachShortcuts(wake: Waker, headless: Bool) -> ShortcutGuard?
    func runHeadless(args: ToolingArgs) throws -> HeadlessRunner.Output
    func makeDesktopMember(scale: Float, dark: Bool, isMain: Bool) -> any DesktopMember
}

extension HostedWindowEntry {
    public var fitsContentHeight: Bool { false }

    internal var hostMinSize: (Float, Float)? {
        let appMin = minSize.map { ($0.x, $0.y) }
        return fitsContentHeight ? options.fitMinSize(appMin: appMin) : appMin
    }
}

/// Production frames and timed wakes for a native window opened from an `AppWindowSpec`.
internal protocol NativeHostedWindowEntry: HostedWindowEntry {
    func wakeDeadline(runtimeObj: AnyObject, covered: Bool) -> Double?
    func hidesCursor(runtimeObj: AnyObject) -> Bool
    func wantsRawPointerMotion(runtimeObj: AnyObject) -> Bool
    func pointerMotion(runtimeObj: AnyObject, dx: Float, dy: Float, at: Double)
    /// Host-reported lock / AltGr / Hyper / XKB Meta state (`Runtime::set_key_modifier_state`, `39ebfbf6f`).
    func setKeyModifierState(runtimeObj: AnyObject, state: KeyModifierState)
    /// Desktop pixels for `point` when this window owns an active in-app drag outside its bounds
    /// (`AnyHost::app_drag_outside_screen`, `08fd995bc`).
    func appDragOutsideScreenPoint(runtimeObj: AnyObject, point: Vec2) -> (Int32, Int32)?
    /// The last pointer position as desktop pixels while this window's in-app drag is outside it
    /// (`AnyHost::app_drag_last_outside_screen`).
    func appDragLastOutsideScreenPoint(runtimeObj: AnyObject) -> (Int32, Int32)?
    /// Delivers a cross-window in-app drag move / release (`AnyHost::deliver_cross_window_app_drag`).
    func deliverCrossWindowAppDrag(runtimeObj: AnyObject, screenX: Int32, screenY: Int32, release: Bool,
                                   at: Double) -> CrossWindowAppDragDelivery
    /// Whether an OS drag-out or in-app drag end awaits this window's next frame (`Runtime::drag_ends_pending`).
    func dragEndsPending(runtimeObj: AnyObject) -> Bool
    func currentImePurpose(runtimeObj: AnyObject) -> ImePurpose
    func fireOnWindowReleased()
    #if os(macOS)
    @MainActor func synchronizeAccessibility(runtimeObj: AnyObject, host: MacOSAccessibilityHost, view: NSView,
                                             force: Bool, callbacks: MacOSAccessibilityCallbacks) -> Bool
    func syncPointerGrab(runtimeObj: AnyObject, grab: inout WindowPointerGrab, focused: Bool)
    func resolvedWindowArgs(inheriting args: ToolingArgs) -> ToolingArgs
    @MainActor func applyMacAppUpdates(runtimeObj: AnyObject, at now: Double, shortcuts: ShortcutGuard?,
                                       dispatch: (WindowHandleRequest) -> Void)
    @MainActor func applyMacShellRequests(runtimeObj: AnyObject, window: NSWindow?) -> Bool
    /// Attaches the typed keep-awake host (`App.keepAwake` / `Tx.setKeepAwake`, `38695c064`).
    @MainActor func attachKeepAwake(runtimeObj: AnyObject, window: NSWindow)
    func setWindowTitle(_ title: String, runtimeObj: AnyObject)
    func updateWindowOrigin(runtimeObj: AnyObject, origin: MacOSWindowOrigin?)
    func inputPoint(runtimeObj: AnyObject, fromWindow: Vec2) -> Vec2
    func queueWindowHandleFrame(_ request: WindowFrameRequest, runtimeObj: AnyObject)
    var surfaceStatsReceiver: ((SurfaceStats) -> Void)? { get }
    func attachSurfaceMeter(_ meter: SurfaceMeter, runtimeObj: AnyObject)
    func createAttachedOverlays() -> [AnyObject]
    @MainActor func makeTextIdleObserver(runtimeObj: AnyObject) -> AppleTextIdleObserver
    var receivesOpenUrls: Bool { get }
    func cancelPreparedText(runtimeObj: AnyObject)
    func renderFrame(runtimeObj: AnyObject, renderer: MetalRenderer, at time: Double, nativeMaterials: Bool) -> RenderFrame
    var compositorAnimating: Bool { get }
    var compositorDrawsOwnContent: Bool { get }
    func windowHasFrameWork(runtimeObj: AnyObject) -> Bool
    func unchanged(presentsAt: Double?)
    func present(_ frame: RenderFrame, drawable: CAMetalDrawable, renderer: MetalRenderer, runtimeObj: AnyObject,
                 dt: Float, started: Double, updateMs: Double, synchronized: Bool, committed: Bool,
                 target: Double?, refreshHz: Double?) -> Double?
    /// The app-owned GPU this window renders on (`App.withGpu` / `AppWindowSpec.withGpu`, `e698c68d8`).
    var externalGpu: ExternalGpu? { get }
    /// Whether a `Tx.captureFrame*` waits for this window's next presented frame (`a06ef8f49`).
    func hasPendingFrameCaptures(runtimeObj: AnyObject) -> Bool
    /// Answers pending captures with `error` and releases the hosted queue (`frame_capture_cancel`).
    func cancelCaptures(runtimeObj: AnyObject, error: CaptureError)
    #endif
}

final class TypedHostedWindowEntry<State>: NativeHostedWindowEntry {
    let spec: AppWindowSpec<State>
    #if os(macOS)
    func resolvedWindowArgs(inheriting args: ToolingArgs) -> ToolingArgs { spec.resolveArgs { args } }
    @MainActor func applyMacAppUpdates(runtimeObj: AnyObject, at now: Double, shortcuts: ShortcutGuard?,
                                       dispatch: (WindowHandleRequest) -> Void) {
        guard let req = drainAppStateUpdates(runtimeObj: runtimeObj, at: now, shortcutGuard: shortcuts) else { return }
        if req.quit {
            _ = QuitLifecycle.send(.start(ending: false, after: req.relaunch ? .relaunch : .exit))
            NSApplication.shared.terminate(nil)
            return
        }
        // We are already on this window's UI turn. A show or hide takes effect
        // before the same update's Tx.minimize is taken by the shell below.
        switch req.window {
        case .open: dispatch(.open)
        case .show: dispatch(.show)
        case .hide: dispatch(.hide)
        case .close: dispatch(.close); return
        case .none: break
        }
        switch req.activation {
        case .activate, .focus: dispatch(.focus)
        case .minimize: _ = rt(runtimeObj).minimizeStep(.asked)
        case .none: break
        }
    }
    @MainActor func applyMacShellRequests(runtimeObj: AnyObject, window: NSWindow?) -> Bool {
        rt(runtimeObj).applyMacShellRequests(to: window, launcher: macosWindow.launcher)
    }
    @MainActor func attachKeepAwake(runtimeObj: AnyObject, window: NSWindow) {
        _ = MacKeepAwakeWindowHost.attach(
            window: window, handle: handle, runtime: rt(runtimeObj),
            requested: spec.keepAwakeValue, reason: title
        )
    }
    func setWindowTitle(_ title: String, runtimeObj: AnyObject) {
        rt(runtimeObj).windowTitle = title
    }
    func queueWindowHandleFrame(_ request: WindowFrameRequest, runtimeObj: AnyObject) {
        rt(runtimeObj).queueWindowHandleFrame(request)
    }
    private let reports: FrameReports<State>?
    var receivesOpenUrls: Bool { spec.onOpenUrl != nil }
    var compositorAnimating: Bool { spec.compositor?.isAnimating ?? false }
    func updateWindowOrigin(runtimeObj: AnyObject, origin: MacOSWindowOrigin?) {
        let runtime = rt(runtimeObj)
        if runtime.updateMacOSOrigin(origin) { runtime.waker.wake() }
    }
    func inputPoint(runtimeObj: AnyObject, fromWindow point: Vec2) -> Vec2 {
        rt(runtimeObj).inputPoint(fromWindow: point)
    }
    var compositorDrawsOwnContent: Bool { spec.compositor?.drawsOwnContent ?? false }
    func windowHasFrameWork(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).windowHasFrameWork
    }
    func unchanged(presentsAt: Double?) { reports?.unchanged(presentsAt: presentsAt) }
    #endif
    let secondary: Bool
    let handle: WindowHandle
    private var didFireCreated = false

    init(spec: AppWindowSpec<State>, handle: WindowHandle, secondary: Bool) {
        self.spec = spec
        #if os(macOS)
        reports = spec.onFrameEncoded != nil || spec.onFrameDrawn != nil || spec.frameDrawnUpdate != nil
            ? FrameReports(onFrameEncoded: spec.onFrameEncoded, onFrameDrawn: spec.frameDrawnUpdate,
                           onInspectDrawn: spec.onFrameDrawn, windowKey: spec.key)
            : nil
        #endif
        self.handle = handle
        self.secondary = secondary
    }

    var key: String { spec.key }
    var title: String { spec.appSpec.title }
    var size: Vec2 { spec.appSpec.size }
    var minSize: Vec2? { spec.appSpec.minSize }
    var fitsContentHeight: Bool { spec.fitContentHeight }
    var darkOverride: Bool? { spec.appSpec.dark }
    var options: WindowOptions { spec.options }
    var macosWindow: MacWindowOptions { spec.macosWindow }
    var chrome: Chrome { spec.chrome }
    var titlebar: Titlebar? { spec.titlebar }
    var openAs: OpenAs { spec.openAs }
    var inactive: Bool { spec.inactive }
    var keepRunning: Bool { spec.keepRunning }

    func createRuntime(pixelScale: Float, systemDark: Bool, reducedMotion: Bool, waker: Waker) -> AnyObject {
        let initialState = spec.appSpec.makeState()
        let rt = Runtime<State>(
            state: initialState,
            viewport: spec.appSpec.size,
            pixelScale: pixelScale,
            systemDark: spec.appSpec.dark ?? systemDark,
            reducedMotion: reducedMotion,
            waker: waker,
            onKey: spec.appSpec.onKey,
            view: spec.appSpec.view
        )
        rt.windowTitle = spec.appSpec.title
        rt.recordEvents = false
        rt.urlOpener.headless = false
        rt.srgbBlend = spec.appSpec.srgbBlend
        rt.poll = spec.appSpec.poll
        rt.onAppFileDrop = spec.appSpec.onFileDrop
        rt.onFileDrop = spec.appSpec.onFileDropPhase
        rt.nativeHelp = true
        rt.fitHeight = spec.fitContentHeight
        rt.readSystemContrastSettings()
        spec.configureRuntime?(rt)
        // `b7c08e2ae`: a primary app with `App.sharedWindow` windows shares its state with them.
        rt.linkPrimarySharedState(owner: spec.appShared, waker: waker)
        rt.textDisplayPolicy = spec.textDisplayPolicy
        spec.appShared?.setWaker(waker)
        if rt.fitHeight {
            let limits = options.sizeLimits(appMin: hostMinSize)
            let clamped = WindowFrame.clampSize(
                (rt.viewport.x, rt.contentHeight()),
                min: limits.0,
                max: limits.1
            )
            rt.setViewport(Vec2(clamped.0, clamped.1), pixelScale: pixelScale)
        }
        if let onQuit = spec.onQuit {
            nonisolated(unsafe) weak let weakRt = rt
            nonisolated(unsafe) let quitFn = onQuit
            QuitLifecycle.registerQuitHook(key: rt) {
                guard let r = weakRt else { return }
                var tx = Tx()
                quitFn(&r.state, &tx)
                r.markNeedsCommit()
            }
        }
        return rt
    }

    private func rt(_ obj: AnyObject) -> Runtime<State> {
        // Guaranteed by TypedHostedWindowEntry lifecycle.
        obj as! Runtime<State>
    }

    func frame(runtimeObj: AnyObject, at time: Double) -> RefScene {
        rt(runtimeObj).frame(at: time)
    }

    func wakeDeadline(runtimeObj: AnyObject, covered: Bool) -> Double? {
        rt(runtimeObj).windowWakeDeadline(covered: covered)
    }

    #if os(macOS)
    var surfaceStatsReceiver: ((SurfaceStats) -> Void)? { spec.desktopBuilder?.devStatsReceiver }

    func attachSurfaceMeter(_ meter: SurfaceMeter, runtimeObj: AnyObject) {
        rt(runtimeObj).surfaceMeter = meter
    }

    func createAttachedOverlays() -> [AnyObject] { spec.desktopBuilder?.createAttachedOverlays() ?? [] }

    @MainActor func makeTextIdleObserver(runtimeObj: AnyObject) -> AppleTextIdleObserver {
        AppleTextIdleObserver(runtime: rt(runtimeObj))
    }

    func cancelPreparedText(runtimeObj: AnyObject) {
        rt(runtimeObj).cancelPreparedText()
    }

    func renderFrame(runtimeObj: AnyObject, renderer: MetalRenderer, at time: Double, nativeMaterials: Bool) -> RenderFrame {
        let runtime = rt(runtimeObj)
        runtime.nativeMaterials = nativeMaterials
        return renderer.frame(runtime, at: time)
    }

    func present(_ frame: RenderFrame, drawable: CAMetalDrawable, renderer: MetalRenderer, runtimeObj: AnyObject,
                 dt: Float, started: Double, updateMs: Double, synchronized: Bool, committed: Bool,
                 target: Double?, refreshHz: Double?) -> Double? {
        let runtime = rt(runtimeObj)
        guard let count = renderer.present(frame: frame, drawable: drawable, compositor: spec.compositor, runtime: runtime,
                                           dt: dt, updateMilliseconds: updateMs, synchronized: synchronized,
                                           hostsCaptures: true) else {
            reports?.skipped()
            return nil
        }
        let submitted = CACurrentMediaTime()
        runtime.interactionSubmitted(at: submitted, target: target)
        reports?.presented(frame, at: runtime.currentTime, started: started, updateMs: updateMs, drawCount: count,
                           committed: committed, runtime: runtime, compositor: spec.compositor, target: target,
                           refreshHz: refreshHz, submitted: submitted)
        return submitted
    }

    var externalGpu: ExternalGpu? { spec.externalGpu }

    func hasPendingFrameCaptures(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).hasPendingFrameCaptures
    }

    func cancelCaptures(runtimeObj: AnyObject, error: CaptureError) {
        FrameCaptureHosting.cancel(rt(runtimeObj), error)
    }
    #endif

    func coveredRuntime(runtimeObj: AnyObject) -> any CoveredWindowRuntime {
        rt(runtimeObj)
    }

    func applyViewport(runtimeObj: AnyObject, viewport: Vec2, pixelScale: Float) {
        rt(runtimeObj).setViewport(viewport, pixelScale: pixelScale)
    }

    func stepViewport(runtimeObj: AnyObject, viewport: Vec2, pixelScale: Float) {
        rt(runtimeObj).stepViewport(viewport, pixelScale: pixelScale)
    }

    func takeWindowFrameRequest(runtimeObj: AnyObject) -> WindowFrameRequest? {
        rt(runtimeObj).takeWindowFrameRequest()
    }

    func runtimeViewport(runtimeObj: AnyObject) -> Vec2 {
        rt(runtimeObj).viewport
    }

    func setWindowResting(runtimeObj: AnyObject, resting: Bool) {
        rt(runtimeObj).windowResting = resting
    }

    func applyAppStateUpdates(runtimeObj: AnyObject, at now: Double) {
        applyAppStateUpdates(runtimeObj: runtimeObj, at: now, shortcutGuard: nil)
    }

    func applyAppStateUpdates(runtimeObj: AnyObject, at now: Double, shortcutGuard: ShortcutGuard?) {
        guard let req = drainAppStateUpdates(runtimeObj: runtimeObj, at: now, shortcutGuard: shortcutGuard) else { return }
        switch req.window {
        case .open: handle.open()
        case .show: handle.show()
        case .hide: handle.hide()
        case .close: handle.close()
        case .none: break
        }
        switch req.activation {
        case .activate, .focus: handle.focus()
        case .minimize: handle.minimize()
        case .none: break
        }
    }

    private func drainAppStateUpdates(runtimeObj: AnyObject, at now: Double, shortcutGuard: ShortcutGuard?) -> AppDrainedRequests<State>? {
        guard let appShared = spec.appShared else { return nil }
        shortcutGuard?.drain()
        let req = if let shortcutGuard {
            shortcutGuard.withReceiving {
                appShared.applyStateUpdates(to: rt(runtimeObj), at: now)
            }
        } else {
            appShared.applyStateUpdates(to: rt(runtimeObj), at: now)
        }
        if let pos = req.position {
            handle.setPosition((Int32(pos.x.rounded()), Int32(pos.y.rounded())))
        }
        if let place = req.place, let pos = place.position {
            handle.setPosition((Int32(pos.x.rounded()), Int32(pos.y.rounded())))
        }
        return req
    }

    func markMenusRunning(_ running: Bool) {
        guard let appShared = spec.appShared else { return }
        if running {
            AppMenuBridge.attach(spec.menuItems, to: appShared)
        } else {
            AppMenuBridge.markRunning(appShared, running: false)
        }
    }

    @MainActor func syncNativeMenus(
        runtimeObj: AnyObject,
        appliedRevision: inout UInt64,
        nowProvider: @escaping () -> Double,
        onDispatched: @escaping () -> Void
    ) {
        #if os(macOS)
        guard let appShared = spec.appShared else { return }
        let snap = AppMenuBridge.snapshot(for: appShared)
        guard snap.revision != appliedRevision else { return }
        appliedRevision = snap.revision
        if snap.items.isEmpty {
            RuneNativeMenuHost.shared.clear()
            return
        }
        let revision = snap.revision
        do {
            try RuneNativeMenuHost.shared.apply(items: snap.items) { [weak appShared] itemId in
                guard let appShared,
                      AppMenuBridge.fireIfCurrent(id: itemId, revision: revision, for: appShared) else { return }
                onDispatched()
            }
        } catch let err as MenuError {
            AppMenuBridge.recordError(err, for: appShared)
        } catch {
            AppMenuBridge.recordError(.unsupported, for: appShared)
        }
        #else
        let _ = (runtimeObj, appliedRevision, nowProvider, onDispatched)
        #endif
    }

    func helpRegionsList(runtimeObj: AnyObject) -> [(MotionRect, String)] {
        rt(runtimeObj).helpRegionsList()
    }

    func setFocused(runtimeObj: AnyObject, focused: Bool) {
        let r = rt(runtimeObj)
        r.dispatchFocus(focused)
    }

    func readSystemAccessibilitySettings(runtimeObj: AnyObject, forceReducedMotion: Bool) {
        rt(runtimeObj).readSystemAccessibilitySettings(forceReducedMotion: forceReducedMotion)
    }

    func setSystemDark(runtimeObj: AnyObject, dark: Bool) {
        rt(runtimeObj).systemDark = dark
    }

    func windowTitle(runtimeObj: AnyObject) -> String? {
        rt(runtimeObj).windowTitle
    }

    func quitRequested(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).quitRequested
    }

    func relaunchRequested(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).relaunchRequested
    }

    func isAnimating(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).isAnimating
    }

    func pointerMove(runtimeObj: AnyObject, to: Vec2, mods: Mods, at: Double) {
        rt(runtimeObj).pointerMove(to: to, mods: mods, at: at)
    }

    func hostInput(runtimeObj: AnyObject, kind: HostInputKind, eventTimestamp: Double?, _ body: () -> Void) {
        rt(runtimeObj).hostInput(kind, eventTimestamp: eventTimestamp, body)
    }

    func pointerExit(runtimeObj: AnyObject, at: Double) {
        rt(runtimeObj).pointerExit(at: at)
    }

    func pointerDown(runtimeObj: AnyObject, at: Vec2, button: PointerButton, mods: Mods, at time: Double) {
        rt(runtimeObj).pointerDown(at: at, button: button, mods: mods, at: time)
    }

    func pointerUp(runtimeObj: AnyObject, at: Vec2, button: PointerButton, mods: Mods, at time: Double) {
        rt(runtimeObj).pointerUp(at: at, button: button, mods: mods, at: time)
    }

    func wheel(runtimeObj: AnyObject, event: WheelEvent, at: Vec2, now: Double) {
        rt(runtimeObj).wheelFromWindow(event, at: at, now: now)
    }

    func keyDown(runtimeObj: AnyObject, event: KeyEvent, at: Double) -> Bool {
        rt(runtimeObj).keyDown(event, at: at)
    }

    @MainActor
    func keyDownWithClipboardSync(runtimeObj: AnyObject, event: KeyEvent, isRepeat: Bool, at: Double) -> Bool {
        #if os(macOS)
        return MacOSClipboardSync.dispatchKeyWithSync(event, runtime: rt(runtimeObj), isRepeat: isRepeat, at: at)
        #else
        return rt(runtimeObj).keyDown(event, isRepeat: isRepeat, at: at)
        #endif
    }

    func fileDrop(runtimeObj: AnyObject, event: FileDropPhase, at: Double) {
        rt(runtimeObj).fileDrop(event, at: at)
    }

    func acceptsDrop(runtimeObj: AnyObject, urls: [URL], at: Vec2) -> Bool {
        rt(runtimeObj).acceptsDrop(urls, at: at)
    }

    func takePopup(runtimeObj: AnyObject) -> Result<PopupShow, PopupMenuError>? {
        rt(runtimeObj).takePopup()
    }

    func resolvePopup(runtimeObj: AnyObject, picked: String?) {
        try? rt(runtimeObj).resolvePopup(picked)
    }

    func cancelPopups(runtimeObj: AnyObject) {
        rt(runtimeObj).cancelPopups()
    }

    func takeFileDialog(runtimeObj: AnyObject) -> FileDialogPending? {
        rt(runtimeObj).takeFileDialog()
    }

    func answerFileDialog(runtimeObj: AnyObject, id: UInt64, result: FileDialogResult) {
        rt(runtimeObj).answerFileDialog(id, result)
    }

    func viewCommitCount(runtimeObj: AnyObject) -> Int {
        rt(runtimeObj).viewCommitCount
    }

    func dispatchModifiers(runtimeObj: AnyObject, mods: Mods, at time: Double) {
        rt(runtimeObj).dispatchModifiers(mods, at: time)
    }

    func hasFocusedTextInput(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).hasFocusedTextInput
    }

    func hasImeTarget(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).hasImeTarget
    }

    func imeOptionAsAlt(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).effectiveImeOptionAsAlt
    }

    func hasSecureFocus(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).hasSecureFocus
    }

    func consumeImeReset(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).consumeImeReset()
    }

    func focusedImeSnapshot(runtimeObj: AnyObject) -> ImeText? {
        rt(runtimeObj).focusedImeSnapshot()
    }

    func focusedCaretRect(runtimeObj: AnyObject) -> MotionRect? {
        rt(runtimeObj).focusedCaretRect()
    }

    @discardableResult
    func dispatchImeEvent(runtimeObj: AnyObject, event: ImeEvent, at time: Double) -> Bool {
        rt(runtimeObj).dispatchImeEvent(event, at: time)
    }

    func currentCursor(runtimeObj: AnyObject) -> Cursor {
        rt(runtimeObj).currentCursor()
    }

    func hidesCursor(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).hidesCursor
    }

    func wantsRawPointerMotion(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).wantsRawPointerMotion
    }

    func pointerMotion(runtimeObj: AnyObject, dx: Float, dy: Float, at time: Double) {
        rt(runtimeObj).pointerMotion(dx: dx, dy: dy, at: time)
    }

    func setKeyModifierState(runtimeObj: AnyObject, state: KeyModifierState) {
        rt(runtimeObj).setKeyModifierState(state)
    }

    func appDragOutsideScreenPoint(runtimeObj: AnyObject, point: Vec2) -> (Int32, Int32)? {
        rt(runtimeObj).appDragOutsideScreenPoint(point)
    }

    func appDragLastOutsideScreenPoint(runtimeObj: AnyObject) -> (Int32, Int32)? {
        rt(runtimeObj).appDragLastOutsideScreenPoint()
    }

    func deliverCrossWindowAppDrag(runtimeObj: AnyObject, screenX: Int32, screenY: Int32, release: Bool,
                                   at time: Double) -> CrossWindowAppDragDelivery {
        CrossWindowAppDragDelivery.deliver(to: rt(runtimeObj), screenX: screenX, screenY: screenY, release: release, at: time)
    }

    func dragEndsPending(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).dragEndsPending
    }

    func currentImePurpose(runtimeObj: AnyObject) -> ImePurpose {
        rt(runtimeObj).imePurpose
    }

    #if os(macOS)
    @MainActor func synchronizeAccessibility(runtimeObj: AnyObject, host: MacOSAccessibilityHost, view: NSView,
                                             force: Bool, callbacks: MacOSAccessibilityCallbacks) -> Bool {
        host.synchronize(rt(runtimeObj), in: view, force: force, callbacks: callbacks)
    }

    func syncPointerGrab(runtimeObj: AnyObject, grab: inout WindowPointerGrab, focused: Bool) {
        _ = grab.sync(runtime: rt(runtimeObj), focused: focused, setGrab: MacOSPointerGrab.apply)
    }
    #endif

    func accessibilitySnapshot(runtimeObj: AnyObject) -> AccessibilityNode {
        rt(runtimeObj).nativeAccessibilitySnapshot()
    }

    func accessibilityAnnouncement(runtimeObj: AnyObject) -> AccessibilityAnnouncement {
        rt(runtimeObj).a11yAnnouncement
    }

    func markAccessibilityDirty(runtimeObj: AnyObject) {
        rt(runtimeObj).markNeedsCommit()
    }

    @discardableResult
    func performAccessibilityAction(runtimeObj: AnyObject, id: String, action: AccessibilityAction, at time: Double) -> Bool {
        rt(runtimeObj).performAccessibilityAction(id, action: action, at: time)
    }

    @discardableResult
    func selectAccessibilityText(runtimeObj: AnyObject, id: String, range: Range<Int>, at time: Double) -> Bool {
        rt(runtimeObj).accessibilitySelectText(id, range: range, at: time)
    }

    @discardableResult
    func performAccessibilitySetValue(runtimeObj: AnyObject, id: String, value: AccessibilityActionValue, at time: Double) -> Bool {
        rt(runtimeObj).accessibilityAction(id, .setValue, value: value, at: time)
    }

    func cancelFileDialogs(runtimeObj: AnyObject, at: Double) {
        rt(runtimeObj).cancelFileDialogs(at: at)
    }

    func takeDragOutStart(runtimeObj: AnyObject) -> DragOutStart? {
        rt(runtimeObj).takeDragOutStart()
    }

    /// `window/chrome.rs::sync_chrome` for this window's `chrome` and `titlebar` (an `NSWindow`
    /// on macOS; nothing elsewhere).
    @MainActor func syncWindowChrome(runtimeObj: AnyObject, window: AnyObject) {
        #if os(macOS)
        // A borderless window has no titlebar (`window.rs`: `app.titlebar.filter(|_| !borderless)`).
        let titlebar = spec.options.borderless ? nil : spec.titlebar
        rt(runtimeObj).syncWindowChrome(windowObject: window, chrome: spec.chrome, titlebar: titlebar)
        #else
        let _ = (runtimeObj, window)
        #endif
    }

    func takeTitlebarChanged(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).takeTitlebarChanged()
    }

    func finishDragOut(runtimeObj: AnyObject, outcome: DragOutcome, at: Double) {
        rt(runtimeObj).finishDragOut(outcome, at: at)
    }

    func copyTitlebarDragHits(runtimeObj: AnyObject, point: Vec2) -> Bool {
        guard spec.titlebar != nil || spec.chrome.dragRegions else {
            return false
        }
        return rt(runtimeObj).isBareTitlebarDragRegion(at: point)
    }

    func runQuitHook(runtimeObj: AnyObject) {
        guard let onQuit = spec.onQuit else { return }
        let r = rt(runtimeObj)
        var tx = Tx()
        onQuit(&r.state, &tx)
        r.markNeedsCommit()
    }

    func runReopenHook(runtimeObj: AnyObject, hasVisibleWindows: Bool) -> Bool {
        guard let onReopen = spec.onReopen else { return false }
        let r = rt(runtimeObj)
        var tx = Tx()
        let handled = onReopen(&r.state, hasVisibleWindows, &tx)
        if tx.quitRequested {
            _ = QuitLifecycle.send(.start(ending: false, after: .exit))
        }
        r.markNeedsCommit()
        return handled
    }

    func runOpenUrlHook(runtimeObj: AnyObject, url: String) {
        guard let onOpenUrl = spec.onOpenUrl else { return }
        rt(runtimeObj).update { state, tx in
            onOpenUrl(&state, url, &tx)
        }
    }

    func fireOnCreated() {
        guard !didFireCreated else { return }
        didFireCreated = true
        spec.onCreated?(handle)
        if let onWindow = spec.onWindow {
            onWindow(handle)
        } else {
            #if os(macOS) || os(Windows) || os(Linux)
            spec.desktopBuilder?.onWindowHook?(handle)
            #endif
        }
    }

    func fireOnWindowReleased() {
        guard didFireCreated else { return }
        didFireCreated = false
        if let onReleased = spec.onWindowReleased {
            onReleased(handle)
        } else {
            #if os(macOS) || os(Windows) || os(Linux)
            spec.desktopBuilder?.onWindowReleasedHook?(handle)
            #endif
        }
    }

    func fireOnReady() {
        spec.onReady?(handle)
    }

    func trimIdleCaches(runtimeObj: AnyObject, at now: Double) {
        rt(runtimeObj).rest(at: now)
    }

    func shortcutRegistry(runtimeObj: AnyObject) -> ShortcutRegistry? {
        rt(runtimeObj).shortcutRegistry
    }

    func makeDesktopMember(scale: Float, dark: Bool, isMain: Bool) -> any DesktopMember {
        DesktopWindow(
            key: spec.key,
            spec: spec,
            scale: scale,
            dark: spec.appSpec.dark ?? dark,
            isMain: isMain
        )
    }

    var hasAppGlobalShortcuts: Bool {
        spec.appShared?.shortcuts.hasAppShortcuts ?? false
    }

    func attachShortcuts(wake: Waker, headless: Bool) -> ShortcutGuard? {
        guard let appShared = spec.appShared else { return nil }
        return ShortcutGuard.attach(shared: appShared, wake: wake, headless: headless)
    }

    func runHeadless(args: ToolingArgs) throws -> HeadlessRunner.Output {
        let resolvedChrome = spec.titlebar?.macChrome(spec.chrome) ?? spec.chrome
        let configure = spec.configureRuntime
        return try HeadlessRunner.runHostedWindowSpec(
            spec.appSpec,
            args: args,
            chrome: resolvedChrome,
            windowKey: spec.key,
            availableWindows: [spec.key],
            onReady: spec.onReady,
            appShared: spec.appShared,
            windowOptions: spec.options,
            menuItems: spec.menuItems,
            fitContentHeight: spec.fitContentHeight,
            onQuit: spec.onQuit,
            onReopen: spec.onReopen,
            onOpenUrl: spec.onOpenUrl,
            extraConfigure: { rt, _ in
                configure?(rt)
            }
        )
    }
}

/// Errors from multi-window key validation or launch (`window::spec::validate`).
public enum MultiWindowError: Error, LocalizedError, Equatable {
    case emptyOrDuplicateKey(String)
    case unknownWindow(key: String, available: [String])

    public var errorDescription: String? {
        switch self {
        case .emptyOrDuplicateKey(let key):
            return "empty or duplicate window key: \(key)"
        case let .unknownWindow(key, available):
            return "no such window \"\(key)\"; available: \(available.joined(separator: ", "))"
        }
    }
}

/// Multi-window flattening, validation, dynamic opening, and native launch (`crates/rune/src/window/spec.rs`).
public enum RuneMultiWindow {
    private static let openedLock = NSLock()
    nonisolated(unsafe) private static var pendingOpened: [AnyWindowSpec] = []
    nonisolated(unsafe) private static var wakeHost: (@Sendable () -> Void)?
    nonisolated(unsafe) private static var desktopHandles: [String: WindowHandle] = [:]

    static func setOpenWake(_ wake: (@Sendable () -> Void)?) {
        openedLock.withLock {
            wakeHost = wake
            if wake == nil { desktopHandles.removeAll() }
        }
    }

    static func trackDesktopHandle(_ handle: WindowHandle) {
        openedLock.withLock { desktopHandles[handle.key] = handle }
    }

    static func releaseDesktopHandle(_ handle: WindowHandle) {
        openedLock.withLock {
            if desktopHandles[handle.key] === handle { desktopHandles[handle.key] = nil }
        }
    }

    /// Each window followed depth-first by any secondary windows attached via `window(_:)`.
    public static func flatten(_ windows: [AnyWindowSpec]) -> [AnyWindowSpec] {
        var out: [AnyWindowSpec] = []
        for var w in windows {
            let children = w.takeChildWindows()
            out.append(w)
            out.append(contentsOf: flatten(children))
        }
        return out
    }

    /// Ensures every window has a non-empty, unique key.
    public static func validate(_ windows: [AnyWindowSpec]) throws {
        var seen = Set<String>()
        for w in windows {
            guard !w.key.isEmpty, seen.insert(w.key).inserted else {
                throw MultiWindowError.emptyOrDuplicateKey(w.key)
            }
        }
    }

    /// Queues a new window to open in the running event loop at the end of the turn (`open_window`).
    @discardableResult
    public static func openWindow<State>(
        _ spec: AppWindowSpec<State>,
        headless: Bool = false
    ) -> WindowHandle {
        let anySpec = AnyWindowSpec(spec, handle: WindowHandle(key: spec.key), secondary: false)
        if !headless, let scope = openedScope {
            scope.append(anySpec)
            return anySpec.handle
        }
        if !headless {
            openedLock.lock()
            if let existing = desktopHandles[spec.key] {
                openedLock.unlock()
                existing.open()
                return existing
            }
            if wakeHost != nil { desktopHandles[spec.key] = anySpec.handle }
            pendingOpened.append(anySpec)
            let wake = wakeHost
            openedLock.unlock()
            wake?()
        }
        return anySpec.handle
    }

    /// Resolves CLI arguments for a secondary window (`tooling::window_args`):
    /// explicit per-window args (even empty) never read the host CLI.
    public static func windowArgs(explicit: [String]?, inherited: () -> ToolingArgs) -> ToolingArgs {
        if let explicit {
            return ToolingArgs.parse(explicit)
        }
        return inherited()
    }

    /// Drains windows queued via `openWindow`.
    public static func takeOpened() -> [AnyWindowSpec] {
        if let scope = openedScope { return scope.drain() }
        openedLock.lock()
        let out = pendingOpened
        pendingOpened.removeAll()
        openedLock.unlock()
        return out
    }

    /// Resolves `--list-windows` / `--window KEY` and executes a headless run on multi-window specs.
    @discardableResult
    public static func runHeadless(
        _ windows: [AnyWindowSpec],
        args: ToolingArgs,
        options: RunOptions = RunOptions()
    ) throws -> HeadlessRunner.Output {
        if openedScope == nil { return try withOpenedScope { try runHeadless(windows, args: args, options: options) } }
        try args.checkCaptureArguments()
        let flat = flatten(windows)
        try validate(flat)
        // `d4cf8549d`: `--window KEY` naming an `openWindow` window, window-switching scripts and
        // `--list-windows --scene` run the multi-window headless pool.
        if let routed = try HeadlessWindows.routeMultiWindow(flat, args: args) { return routed }
        let keys = flat.map(\.key)
        if args.listWindows {
            for key in keys {
                print(key)
            }
            return HeadlessRunner.Output(
                finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]),
                treeJSON: Data("{}".utf8),
                windowKeys: keys
            )
        }
        if let desktopPath = args.desktopPath {
            let loaded = try DesktopComposite.loadBackdrop(imagePath: desktopPath, scale: args.pixelScale)
            let dark = args.darkOverride ?? true
            let members: [any DesktopMember] = flat.enumerated().map { idx, spec in
                spec.makeHostEntry().makeDesktopMember(
                    scale: args.pixelScale,
                    dark: dark,
                    isMain: idx == 0
                )
            }
            return try VirtualDesk.runHeadlessDesktop(
                members: members,
                args: args,
                options: options,
                desktop: loaded.desktop,
                backdropRGBA: loaded.rgba,
                width: loaded.pixelWidth,
                height: loaded.pixelHeight
            )
        }
        let target: AnyWindowSpec
        if let requested = args.windowName {
            guard let found = flat.first(where: { $0.key == requested }) else {
                throw MultiWindowError.unknownWindow(key: requested, available: keys)
            }
            target = found
        } else if let first = flat.first {
            target = first
        } else {
            return HeadlessRunner.Output(
                finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]),
                treeJSON: Data("{}".utf8),
                windowKeys: []
            )
        }
        // Pass `windowName: nil` since window routing already selected `target`.
        var resolvedArgs = args
        resolvedArgs.windowName = nil
        return try target.makeHostEntry().runHeadless(args: resolvedArgs)
    }

    /// Runs a multi-window application (`run_windows`).
    @MainActor
    public static func runWindows(
        _ windows: [AnyWindowSpec],
        options: RunOptions = RunOptions(),
        arguments: [String]? = nil
    ) throws {
        let flat = flatten(windows)
        try validate(flat)
        let parsed = arguments.map { ToolingArgs.parse($0) } ?? ToolingArgs.parse()
        if parsed.isHeadlessRequested {
            _ = try runHeadless(flat, args: parsed, options: options)
            return
        }
        #if os(macOS)
        try RuneMultiWindowHost.run(flat, options: options, parsed: parsed)
        #elseif os(Windows) || os(Linux)
        try DesktopWindowGroup.run(flat, options: options, parsed: parsed)
        #else
        _ = try runHeadless(flat, args: parsed, options: options)
        #endif
    }

    /// Runs a multi-window application constructed with explicit `arguments` (`rune::run_windows_with_args`).
    @MainActor
    public static func runWindowsWithArgs(
        options: RunOptions = RunOptions(),
        arguments: [String],
        _ factory: (ToolingArgs) -> [AnyWindowSpec]
    ) throws {
        let parsed = ToolingArgs.parse(arguments)
        let windows = factory(parsed)
        try runWindows(windows, options: options, arguments: arguments)
    }

    /// Display-aware overload of `runWindowsWithArgs` mirroring `rune::run_windows_with_args(|displays| ...)`.
    @MainActor
    @_disfavoredOverload
    public static func runWindowsWithArgs(
        options: RunOptions = RunOptions(),
        arguments: [String],
        _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
    ) throws {
        let parsed = ToolingArgs.parse(arguments)
        let displays: [DisplayInfo]
        if let desktopPath = parsed.desktopPath,
           let loaded = try? DesktopComposite.loadBackdrop(imagePath: desktopPath, scale: parsed.pixelScale) {
            displays = loaded.desktop.displayInfos()
        } else {
            #if os(macOS) || os(Linux) || os(Windows)
            if parsed.isHeadlessRequested {
                displays = VirtualDesktop.single(scale: Double(max(0.5, parsed.pixelScale))).displayInfos()
            } else {
                displays = try DesktopDisplays.connected()
            }
            #else
            displays = VirtualDesktop.single(scale: Double(max(0.5, parsed.pixelScale))).displayInfos()
            #endif
        }
        let windows = factory(displays)
        try runWindows(windows, options: options, arguments: arguments)
    }
}

/// Top-level helper mirroring `rune::run_windows_with_args`.
@MainActor
public func runWindowsWithArgs(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: (ToolingArgs) -> [AnyWindowSpec]
) throws {
    try RuneMultiWindow.runWindowsWithArgs(options: options, arguments: arguments, factory)
}

/// Top-level display-aware helper mirroring `rune::run_windows_with_args(|displays| ...)`.
@MainActor
@_disfavoredOverload
public func runWindowsWithArgs(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
) throws {
    try RuneMultiWindow.runWindowsWithArgs(options: options, arguments: arguments, factory)
}

/// Top-level throwing alias mirroring `rune::try_run_windows_with_args`.
@MainActor
public func tryRunWindowsWithArgs(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: (ToolingArgs) -> [AnyWindowSpec]
) throws {
    try RuneMultiWindow.runWindowsWithArgs(options: options, arguments: arguments, factory)
}

/// Non-throwing multi-window helper printing startup errors to stderr and exiting `1` on native targets (`rune::run_windows_with_args`).
@MainActor
public func runWindowsWithArgsOrExit(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: (ToolingArgs) -> [AnyWindowSpec]
) {
    RuneStartup.started {
        try RuneMultiWindow.runWindowsWithArgs(options: options, arguments: arguments, factory)
    }
}
