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
    case windows(Int)
    case x11Crtc(UInt32)
    case x11Output(UInt32)
    case wayland(String)
    case other(UInt64)
}

/// Platform display identifier (`rune::DisplayId`).
public struct RuneDisplayId: Hashable, Sendable, Codable {
    public var native: NativeDisplayId? {
        didSet { if native != nil { syntheticId = nil } }
    }
    /// Synthetic and OS identifiers occupy distinct namespaces, even when
    /// their raw representations compare equal.
    public private(set) var syntheticId: UInt64?
    public var raw: UInt64? { native?.raw ?? syntheticId }

    public init(native: NativeDisplayId? = nil) {
        self.native = native
    }

    public static func fromRaw(_ value: UInt64) -> Self {
        var id = Self()
        id.syntheticId = value
        return id
    }

    private enum CodingKeys: String, CodingKey {
        case native
        case syntheticId = "raw"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        native = try values.decodeIfPresent(NativeDisplayId.self, forKey: .native)
        syntheticId = native == nil ? try values.decodeIfPresent(UInt64.self, forKey: .syntheticId) : nil
    }
}

/// A display in desktop physical-pixel coordinates (`rune::Display`).
public struct DisplayInfo: Equatable, Sendable {
    public var id: RuneDisplayId? {
        didSet { if id != oldValue { alternateNativeIds = [] } }
    }
    /// Other ways of addressing this monitor, including the legacy SDL
    /// ordinal and every connector currently driven by an XRandR CRTC.
    internal var alternateNativeIds: [NativeDisplayId] = []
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
            divisor = scale.isFinite && scale > 0 ? scale : 1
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
        #elseif os(Windows)
        if let area = windowsWorkArea() { return area }
        #elseif os(Linux)
        if let area = x11WorkArea() { return area }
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
    // Path::file_name skips trailing current-directory components. A
    // parent-directory component has no filename, so retain the full path.
    guard let last = path.split(separator: "/").last(where: { $0 != "." }), last != ".." else {
        return path
    }
    return String(last)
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
        var resolved = titlebar?.ownFrame(base.hasOwnFrame) ?? base
        if let height {
            resolved.height = height
        }
        return resolved
    }

    public func changes(_ before: TitlebarSet, base: Titlebar?) -> Bool {
        guard let base else { return false }
        return over(base) != before.over(base)
    }
}

extension El {
    /// Marks this element as a titlebar drag region (`El::window_drag`).
    public func windowDrag(_ enabled: Bool = true) -> Self {
        var copy = self
        if enabled {
            copy.noWindowDrag = false
            copy.ensureCold().windowResizeEdge = nil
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
    public static let sustainedTrimAfter: TimeInterval = 30.0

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
        case trimUnused
        case giveBackUnused
        case giveBackAll
    }

    public private(set) var state: State
    /// Checked only on an existing wake. The soft trim never wakes an idle window.
    public private(set) var softDeadline: TimeInterval?

    public init(state: State = .rested, softDeadline: TimeInterval? = nil) {
        self.state = state
        if case .drawing = state { self.softDeadline = softDeadline }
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
            if softDeadline == nil { softDeadline = now + Self.sustainedTrimAfter }
            state = .drawing(due: now + delay)
            return []
        case (.drawing(let due), .woke(let now)) where now >= due:
            state = .idle
            softDeadline = nil
            return [.giveBackUnused]
        case (.drawing, .woke(let now)) where softDeadline.map({ now >= $0 }) == true:
            softDeadline = now + Self.sustainedTrimAfter
            return [.trimUnused]
        case (.drawing, .unseen), (.idle, .unseen):
            state = .rested
            softDeadline = nil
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
    case setSystemChrome(SystemChrome)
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

    private struct Extended: Sendable {
        let request: WindowHandleExtendedRequest
        let place: PlaceRequest?
    }

    private final class Entry {
        weak var handle: WindowHandle?
        var displayProvider: (@Sendable () -> DisplayInfo?)?
        var scaleProvider: (@Sendable () -> Double?)?
        var surfaceScale: Double?
        var pointerPositioner: WindowHandle.PointerPositioner?
        var hideNowHandler: (@Sendable () -> Void)?
        var extendedDispatch: (@Sendable (Extended) -> Void)?
        var queuedExtended: [Extended] = []
        var startupActivationToken: String?
        /// `TransientOutcome::to_raw` for the current native lifetime (upstream 5c98fb07e).
        var transientOutcomeRaw: UInt8 = 0
        /// Whether a native window currently backs the handle (`transient_outcome` reads `nil` otherwise).
        var transientNativeLive = false
        #if os(macOS)
        weak var tabbingWindow: NSWindow?
        #endif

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

    func send(_ request: WindowHandleExtendedRequest, for handle: WindowHandle, place: PlaceRequest? = nil) {
        let event = Extended(request: request, place: place)
        let dispatch: (@Sendable (Extended) -> Void)? = lock.withLock {
            guard !handle.isClosed else { return nil }
            let entry = entryLocked(for: handle)
            if let d = entry.extendedDispatch {
                return d
            }
            entry.queuedExtended.append(event)
            return nil
        }
        dispatch?(event)
    }

    func bind(
        handle: WindowHandle,
        displayProvider: (@Sendable () -> DisplayInfo?)? = nil,
        scaleProvider: (@Sendable () -> Double?)? = nil,
        hideNowHandler: (@Sendable () -> Void)? = nil,
        extractStartupToken: Bool = false,
        place: (@Sendable (PlaceRequest) -> Void)? = nil,
        dispatch: @escaping @Sendable (WindowHandleExtendedRequest) -> Void
    ) {
        let route: @Sendable (Extended) -> Void = { event in
            if let place, let placement = event.place { place(placement) }
            else { dispatch(event.request) }
        }
        let remaining: [Extended] = lock.withLock {
            guard !handle.isClosed else { return [] }
            let entry = entryLocked(for: handle)
            entry.displayProvider = displayProvider
            entry.scaleProvider = scaleProvider
            entry.hideNowHandler = hideNowHandler
            entry.extendedDispatch = route
            let queued = entry.queuedExtended
            entry.queuedExtended.removeAll()
            if extractStartupToken {
                var token: String? = nil
                var out: [Extended] = []
                for req in queued {
                    if case .activate(let t?) = req.request, !t.isEmpty {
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
            route(req)
        }
    }

    func unbind(handle: WindowHandle) {
        let dropped: (
            (@Sendable () -> DisplayInfo?)?,
            (@Sendable () -> Double?)?,
            (@Sendable () -> Void)?,
            (@Sendable (Extended) -> Void)?,
            WindowHandle.PointerPositioner?,
            [Extended]
        )? = lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            let old = (
                entry.displayProvider,
                entry.scaleProvider,
                entry.hideNowHandler,
                entry.extendedDispatch,
                entry.pointerPositioner,
                entry.queuedExtended
            )
            entry.displayProvider = nil
            entry.scaleProvider = nil
            entry.surfaceScale = nil
            entry.pointerPositioner = nil
            entry.hideNowHandler = nil
            entry.extendedDispatch = nil
            entry.startupActivationToken = nil
            #if os(macOS)
            entry.tabbingWindow = nil
            #endif
            entry.queuedExtended.removeAll()
            return old
        }
        // Drop callbacks/requests strictly outside the lock (`window/handle.rs`, `#c341bcab6`).
        _ = dropped
    }

    func setPointerPositioner(_ move: @escaping WindowHandle.PointerPositioner, for handle: WindowHandle) {
        let previous: WindowHandle.PointerPositioner? = lock.withLock {
            guard !handle.isClosed else { return nil }
            let entry = entryLocked(for: handle)
            defer { entry.pointerPositioner = move }
            return entry.pointerPositioner
        }
        withExtendedLifetime(previous) {}
    }

    func pointerPositioner(for handle: WindowHandle) -> WindowHandle.PointerPositioner? {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            return entry.pointerPositioner
        }
    }

    func takeStartupToken(for handle: WindowHandle) -> String? {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            let token = entry.startupActivationToken
            entry.startupActivationToken = nil
            return token
        }
    }

    #if os(macOS)
    @MainActor
    func setTabbingWindow(_ window: NSWindow, for handle: WindowHandle) {
        lock.withLock { entryLocked(for: handle).tabbingWindow = window }
    }

    @MainActor
    func tabbingWindow(for handle: WindowHandle) -> NSWindow? {
        guard !handle.isClosed else { return nil }
        return lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            return entry.tabbingWindow
        }
    }
    #endif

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

    func hasPendingHeadless(for handle: WindowHandle) -> Bool {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle,
                  entry.extendedDispatch == nil else { return false }
            return !entry.queuedExtended.isEmpty
        }
    }

    func takeHeadless(for handle: WindowHandle) -> [WindowHandleExtendedRequest] {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle,
                  entry.extendedDispatch == nil else { return [] }
            let out = entry.queuedExtended.map(\.request)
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

    func setSurfaceScale(_ scale: Double?, for handle: WindowHandle) {
        lock.withLock {
            guard !handle.isClosed else { return }
            entryLocked(for: handle).surfaceScale = scale.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
    }

    func scale(for handle: WindowHandle) -> Double? {
        let (provider, surfaceScale) = lock.withLock { () -> ((@Sendable () -> Double?)?, Double?) in
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return (nil, nil) }
            return (entry.scaleProvider, entry.surfaceScale)
        }
        if let s = provider?(), s.isFinite, s > 0 {
            return s
        }
        if let surfaceScale { return surfaceScale }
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

    /// Mobile hosts publish the attached surface's scale even when there is no desktop display.
    internal func setSurfaceScale(_ scale: Double?) {
        WindowHandleExtensionStore.shared.setSurfaceScale(scale, for: self)
    }

    /// Shows, restores, and focuses the window with an activation token (`WindowHandle::activate`, `#2502`).
    public func activate(_ token: String = "") {
        let cleaned = token.isEmpty ? nil : token
        WindowHandleExtensionStore.shared.send(.activate(token: cleaned), for: self)
        open(activationToken: cleaned)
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
    case setFrame(WindowFrameRequest)
    case setOuterFrame(x: Double, y: Double, width: Float, height: Float)
    case zoom
    case center
    case setTitle(String)
    case setTaskbar(TaskbarState)
    case flash(Bool)
    case requestAttention(Attention?)
    case setClickThrough(Bool)
    case opacity(WindowOpacityRequest)
    case bindOpacity(Binding<Float>)
    case setTransparent(Bool)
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
    var releasesGpuWhenClosed: Bool { get }
    var secondary: Bool { get }
    var handle: WindowHandle { get }

    func createRuntime(pixelScale: Float, systemDark: Bool, reducedMotion: Bool, waker: Waker) -> AnyObject
    func applyWindowTooling(runtimeObj: AnyObject, args: ToolingArgs) throws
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
    func detachNativeMenu(_ runtimeObj: AnyObject)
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
    func keyUp(runtimeObj: AnyObject, event: KeyEvent, at: Double) -> Bool
    func mediaKeysEnabled(runtimeObj: AnyObject) -> Bool
    func dispatchMediaKey(runtimeObj: AnyObject, key: DecodedMediaKey, mods: Mods, at: Double) -> Bool
    @MainActor func keyDownWithClipboardSync(runtimeObj: AnyObject, event: KeyEvent, editingCommands: [KeyEvent], isRepeat: Bool, at: Double) -> Bool
    @MainActor func keyDownWithClipboardSync(runtimeObj: AnyObject, event: KeyEvent, raw: RawKeyEvent?, editingCommands: KeyCommands, isRepeat: Bool, at: Double) -> Bool
    func fileDrop(runtimeObj: AnyObject, event: FileDropPhase, at: Double)
    func acceptsDrop(runtimeObj: AnyObject, urls: [URL], at: Vec2) -> Bool
    func takePopup(runtimeObj: AnyObject) -> Result<PopupShow, PopupMenuError>?
    func resolvePopup(runtimeObj: AnyObject, picked: String?)
    func cancelPopups(runtimeObj: AnyObject)
    func takeFileDialog(runtimeObj: AnyObject) -> FileDialogPending?
    func answerFileDialog(runtimeObj: AnyObject, id: UInt64, result: FileDialogResult)
    func cancelFileDialogs(runtimeObj: AnyObject, at: Double)
    /// Swift hosts can deliver the start and completion synchronously.
    func takeDragOutStart(runtimeObj: AnyObject) -> DragOutStart?
    func finishDragOut(runtimeObj: AnyObject, outcome: DragOutcome, at: Double)
    /// Native hosts drain requests after presentation and queue named completions.
    func takeDragOut(runtimeObj: AnyObject) -> DragOutStart?
    @MainActor func syncWindowChrome(runtimeObj: AnyObject, window: AnyObject)
    func takeTitlebarChanged(runtimeObj: AnyObject) -> Bool
    func queueDragEnd(runtimeObj: AnyObject, path: String, outcome: DragOutcome)
    func copyTitlebarDragHits(runtimeObj: AnyObject, point: Vec2) -> Bool
    func runQuitHook(runtimeObj: AnyObject)
    func runReopenHook(runtimeObj: AnyObject, hasVisibleWindows: Bool) -> Bool
    func runOpenUrlHook(runtimeObj: AnyObject, url: String)
    func fireOnCreated()
    func fireOnReady()
    func trimIdleCaches(runtimeObj: AnyObject, at now: Double)
    func trimActiveCaches(runtimeObj: AnyObject, at now: Double)
    func viewCommitCount(runtimeObj: AnyObject) -> Int
    func dispatchModifiers(runtimeObj: AnyObject, mods: Mods, at: Double)
    func hasFocusedTextInput(runtimeObj: AnyObject) -> Bool
    func hasImeTarget(runtimeObj: AnyObject) -> Bool
    func imeOptionAsAlt(runtimeObj: AnyObject) -> Bool
    func imeOptionAsAltMode(runtimeObj: AnyObject) -> OptionAsAlt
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
    // Hosts built against the original Swift window protocol can opt into
    // tooling, active trimming, release events and media keys independently.
    public func applyWindowTooling(runtimeObj: AnyObject, args: ToolingArgs) throws {
        if let scene = args.sceneName { throw ToolingError.invalidArgument("no scene \(scene.debugDescription)") }
    }

    public func detachNativeMenu(_ runtimeObj: AnyObject) { markMenusRunning(false) }
    public func trimActiveCaches(runtimeObj: AnyObject, at now: Double) {}
    public func keyUp(runtimeObj: AnyObject, event: KeyEvent, at: Double) -> Bool { false }
    public func mediaKeysEnabled(runtimeObj: AnyObject) -> Bool { false }
    public func dispatchMediaKey(runtimeObj: AnyObject, key: DecodedMediaKey, mods: Mods, at: Double) -> Bool { false }

    @MainActor public func keyDownWithClipboardSync(
        runtimeObj: AnyObject, event: KeyEvent, raw: RawKeyEvent?, editingCommands: KeyCommands,
        isRepeat: Bool, at: Double
    ) -> Bool {
        keyDownWithClipboardSync(runtimeObj: runtimeObj, event: event,
                                 editingCommands: editingCommands.cmds.compactMap(MacOSKeyBindings.legacyKey),
                                 isRepeat: isRepeat, at: at)
    }

    public func takeDragOut(runtimeObj: AnyObject) -> DragOutStart? {
        takeDragOutStart(runtimeObj: runtimeObj)
    }

    public func queueDragEnd(runtimeObj: AnyObject, path: String, outcome: DragOutcome) {
        let now = (runtimeObj as? any WindowEffectSource)?.currentTime ?? 0
        finishDragOut(runtimeObj: runtimeObj, outcome: outcome, at: now)
    }

    public func imeOptionAsAltMode(runtimeObj: AnyObject) -> OptionAsAlt {
        imeOptionAsAlt(runtimeObj: runtimeObj) ? .both : .none
    }

    public var fitsContentHeight: Bool { false }
    public var releasesGpuWhenClosed: Bool { false }

    internal var hostMinSize: (Float, Float)? {
        let appMin = minSize.map { ($0.x, $0.y) }
        return fitsContentHeight ? options.fitMinSize(appMin: appMin) : appMin
    }
}

/// Production frames and timed wakes for a native window opened from an `AppWindowSpec`.
internal protocol NativeHostedWindowEntry: HostedWindowEntry {
    func setNetworkWatch(_ watching: Bool, runtimeObj: AnyObject)
    func memoryWarning(all: Bool, runtimeObj: AnyObject, at now: Double) -> WindowRestDelivery
    func trimForWindowRest(_ effect: WindowRestMachine.Effect, runtimeObj: AnyObject, at now: Double) -> WindowRestDelivery
    var hasDevState: Bool { get }
    var initialDevSnapshot: [UInt8]? { get set }
    func saveDevState(runtimeObj: AnyObject) -> [UInt8]?
    var cpuFirstMode: CpuFirst { get }
    func closeAppQueue(reason: String?)
    @discardableResult func finishCreation(error: String?, dynamic: Bool, runtimeObj: AnyObject?, gpuLossFailed: Bool) -> Bool
    #if os(macOS)
    func takeStartupColorScheme() -> ColorScheme?
    var initialPlacementConfig: AppWindowPlacementConfig { get }
    var allowsAsyncSystemFallbacks: Bool { get set }
    @MainActor func replayWindowScript(_ script: WindowScriptPlayback, runtimeObj: AnyObject) -> Bool
    var displayFrameRates: (ambient: Float?, unfocused: Float?) { get }
    @MainActor func attachInspection(_ host: MacOSInspectionHost, runtimeObj: AnyObject, window: NSWindow,
                                     redraw: @escaping @MainActor () -> Void) -> InspectionWindow?
    @MainActor func listenForServices(runtimeObj: AnyObject)
    @MainActor func reportWindowPlacement(runtimeObj: AnyObject, window: NSWindow, delivery: WindowPlacementDelivery)
    #endif
    func takeHostedFileDialog(runtimeObj: AnyObject) -> FileDialogPending?
    func answerHostedFileDialog(runtimeObj: AnyObject, pending: FileDialogPending, result: RuntimeFileDialogResult)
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
                                             force: Bool, callbacks: MacOSAccessibilityCallbacks,
                                             outcome: FrameOutcome?, windowMoving: Bool, owed: Bool) -> Bool
    func syncPointerGrab(runtimeObj: AnyObject, grab: inout WindowPointerGrab, focused: Bool)
    func resolvedWindowArgs(inheriting args: ToolingArgs) -> ToolingArgs
    @discardableResult @MainActor func applyMacAppUpdates(
        runtimeObj: AnyObject, window: NSWindow?, at now: Double, shortcuts: ShortcutGuard?,
        dispatch: (WindowHandleRequest) -> Void
    ) -> (pollOnly: Bool, quiet: Bool, changed: Bool)
    @MainActor func applyMacShellRequests(runtimeObj: AnyObject, window: NSWindow?) -> Bool
    @MainActor func registerLifecycle(
        _ lifecycle: MacOSWindowLifecycle, displayRun: DesktopDisplayRun, runtimeObj: AnyObject, window: NSWindow, accessory: Bool,
        hide: @escaping () -> Void, cancel: @escaping () -> Void,
        activate: @escaping () -> Void, redraw: @escaping () -> Void, now: @escaping () -> Double
    )
    /// Attaches the typed keep-awake host (`App.keepAwake` / `Tx.setKeepAwake`, `38695c064`).
    @MainActor func attachKeepAwake(runtimeObj: AnyObject, window: NSWindow)
    func setWindowTitle(_ title: String, runtimeObj: AnyObject)
    func updateWindowOrigin(runtimeObj: AnyObject, origin: MacOSWindowOrigin?)
    func inputPoint(runtimeObj: AnyObject, fromWindow: Vec2) -> Vec2
    func queueWindowHandleFrame(_ request: WindowFrameRequest, runtimeObj: AnyObject)
    var surfaceStatsReceiver: ((SurfaceStats) -> Void)? { get }
    func attachSurfaceMeter(_ meter: SurfaceMeter, runtimeObj: AnyObject)
    var cpuLossPolicy: GpuLossPolicy { get }
    @MainActor func prepareCPU(_ cpu: MacCPUWindow, runtimeObj: AnyObject)
    @MainActor func drawCPU(_ cpu: MacCPUWindow, runtimeObj: AnyObject, in view: NSView, nativeViews: MacNativeViews,
                            materialHost: (Bool) -> RuneMaterialHost?, at time: Double, started: Double, force: Bool, timing: (any WindowFrameTiming)?,
                            applyWindowRequests: () -> Bool) -> MacCPUWindow.Submission
    func publishGpuSnapshots(_ renderer: MetalRenderer, runtimeObj: AnyObject)
    func makeGpuLossHost(_ renderer: MetalRenderer?, runtimeObj: AnyObject) -> WindowGpuLoss
    func clearLostGpu(_ renderer: MetalRenderer, runtimeObj: AnyObject)
    func stopTerminalInput(runtimeObj: AnyObject, reason: String)
    func releaseHiddenGpu(_ renderer: MetalRenderer?, runtimeObj: AnyObject)
    func dropImages(runtimeObj: AnyObject)
    func restoreRecoveredGpu(runtimeObj: AnyObject)
    @discardableResult func noteGpuFailure(_ message: String, initial: Bool) -> Bool
    func createAttachedOverlays() -> [AnyObject]
    @MainActor func makeTextIdleObserver(runtimeObj: AnyObject) -> AppleTextIdleObserver
    var receivesOpenUrls: Bool { get }
    func cancelPreparedText(runtimeObj: AnyObject)
    func collectPendingInteractions(runtimeObj: AnyObject)
    func renderFrame(runtimeObj: AnyObject, renderer: MetalRenderer, at time: Double, nativeMaterials: Bool,
                     gate: LoopGate, refreshHz: Double, hasAlpha: Bool) -> RenderFrame
    func abortRetainedHostDraw(runtimeObj: AnyObject)
    func hasRetainedHostDraw(runtimeObj: AnyObject) -> Bool
    func drawableReadDemand(runtimeObj: AnyObject) -> DrawableReadDemand
    var hasCompositor: Bool { get }
    func prepareOffscreenInput(runtimeObj: AnyObject, at time: Double)
    func offscreenWake(runtimeObj: AnyObject, renderer: MetalRenderer,
                       invalidate: () -> Void, shell: () -> Void) -> OffscreenUpdate?
    var compositorAnimating: Bool { get }
    var wideColorSurface: Bool { get }
    var surfacePresentMode: (vsync: Bool, frameLatency: UInt8) { get }
    func surfaceSrgbBlend(runtimeObj: AnyObject) -> Bool
    func surfaceWideColorDepth(runtimeObj: AnyObject) -> WideColorDepth
    var compositorDrawsOwnContent: Bool { get }
    func windowHasFrameWork(runtimeObj: AnyObject) -> Bool
    func flushWindowHaptics(runtimeObj: AnyObject, play: Bool)
    func beginRedraw(runtimeObj: AnyObject) -> (any WindowFrameTiming)?
    var observesFrameGPU: Bool { get }
    func wheelGestureActive(runtimeObj: AnyObject) -> Bool
    func observeInput(runtimeObj: AnyObject, kind: HostInputKind, timestamp: Double?, repeated: Bool)
    func present(_ frame: RenderFrame, drawable: CAMetalDrawable, renderer: MetalRenderer, runtimeObj: AnyObject,
                 dt: Float, started: Double, updateMs: Double, synchronized: Bool, committed: Bool,
                 target: Double?, refreshHz: Double?, timing: (any WindowFrameTiming)?,
                 presentationLog: DrawablePresentLog?, waitForGPU: Bool) -> Double?
    func reportLauncherFailure(_ message: String?)
    func publishWindowVisibility(_ visible: Bool, minimized: Bool)
    /// The app-owned GPU this window renders on (`App.withGpu` / `AppWindowSpec.withGpu`, `e698c68d8`).
    var externalGpu: ExternalGpu? { get }
    /// Whether a `Tx.captureFrame*` waits for this window's next presented frame (`a06ef8f49`).
    func hasPendingFrameCaptures(runtimeObj: AnyObject) -> Bool
    /// Answers pending captures with `error` and releases the hosted queue (`frame_capture_cancel`).
    func cancelCaptures(runtimeObj: AnyObject, error: CaptureError)
    #endif
    var opensAtLaunch: Bool { get }
}

#if os(macOS)
extension NativeHostedWindowEntry {
    func publishWindowVisibility(_ visible: Bool) {
        publishWindowVisibility(visible, minimized: false)
    }

    /// Directly hosted views without a display-link driver keep the
    /// original entry points and use an unpaced frame.
    func renderFrame(runtimeObj: AnyObject, renderer: MetalRenderer,
                     at time: Double, nativeMaterials: Bool) -> RenderFrame {
        renderFrame(runtimeObj: runtimeObj, renderer: renderer, at: time, nativeMaterials: nativeMaterials,
                    gate: LoopGate(compositorAnimating: compositorAnimating), refreshHz: 60, hasAlpha: false)
    }

    func present(_ frame: RenderFrame, drawable: CAMetalDrawable, renderer: MetalRenderer, runtimeObj: AnyObject,
                 dt: Float, started: Double, updateMs: Double, synchronized: Bool, committed: Bool,
                 target: Double?, refreshHz: Double?) -> Double? {
        present(frame, drawable: drawable, renderer: renderer, runtimeObj: runtimeObj,
                dt: dt, started: started, updateMs: updateMs, synchronized: synchronized, committed: committed,
                target: target, refreshHz: refreshHz, timing: nil, presentationLog: nil, waitForGPU: false)
    }
}
#endif

final class TypedHostedWindowEntry<State>: NativeHostedWindowEntry {
    var opensAtLaunch: Bool {
        spec.options.visible || spec.desktopBuilder?.prewarmsAttachedOverlay == true
    }
    var hasDevState: Bool { spec.devStateHooks != nil }
    var initialDevSnapshot: [UInt8]?
    func saveDevState(runtimeObj: AnyObject) -> [UInt8]? {
        spec.devStateHooks?.save(rt(runtimeObj).state)
    }
    var cpuFirstMode: CpuFirst { spec.cpuFirst }
    func applySharedDefaults(_ body: (inout AppWindowSpec<State>) -> Void) {
        body(&spec)
    }

    private(set) var spec: AppWindowSpec<State>
    #if os(macOS)
    func takeStartupColorScheme() -> ColorScheme? { spec.appShared?.takeColorScheme() }
    var initialPlacementConfig: AppWindowPlacementConfig { spec.placementConfig }
    var allowsAsyncSystemFallbacks = true
    @MainActor func replayWindowScript(_ script: WindowScriptPlayback, runtimeObj: AnyObject) -> Bool {
        script.pump(in: rt(runtimeObj), reports: reports)
    }
    var displayFrameRates: (ambient: Float?, unfocused: Float?) { (spec.ambientFpsValue, spec.unfocusedFpsValue) }
    @MainActor func reportWindowPlacement(runtimeObj: AnyObject, window: NSWindow, delivery: WindowPlacementDelivery) {
        delivery.report(runtime: rt(runtimeObj), onPlacement: spec.onPlacement, onGeometry: spec.onWindowGeometry,
                        onGeometryUpdate: spec.onWindowGeometryUpdate, observeNativeEvents: true) { RuneMacWindowConfig.placement(of: window) }
    }

    @MainActor func attachInspection(_ host: MacOSInspectionHost, runtimeObj: AnyObject, window: NSWindow,
                                     redraw: @escaping @MainActor () -> Void) -> InspectionWindow? {
        host.attach(key: key, runtime: rt(runtimeObj), shared: spec.appShared,
                    options: options, window: window, compositor: spec.compositor,
                    externalGpu: spec.externalGpu, redraw: redraw)
    }

    func resolvedWindowArgs(inheriting args: ToolingArgs) -> ToolingArgs { spec.resolveArgs { args } }
    @discardableResult @MainActor func applyMacAppUpdates(
        runtimeObj: AnyObject, window: NSWindow?, at now: Double, shortcuts: ShortcutGuard?,
        dispatch: (WindowHandleRequest) -> Void
    ) -> (pollOnly: Bool, quiet: Bool, changed: Bool) {
        let runtime = rt(runtimeObj)
        _ = runtime.takeHoldFrame()
        guard let req = drainAppStateUpdates(runtimeObj: runtimeObj, at: now, shortcutGuard: shortcuts) else { return (true, false, false) }
        if !req.orderedUpdates.isEmpty {
            runtime.armInputHold(canHold: req.pollOnly && runtime.windowResting && !runtime.isAnimating && !compositorAnimating)
        } else if !req.isEmpty {
            runtime.releaseInputHold()
        }
        req.applyAppKitRequests(to: window)
        if req.quit || req.relaunch {
            MacOSWindowLifecycle.requestQuit(req.relaunch ? .relaunch : .exit)
            return (false, false, false)
        }
        // We are already on this window's UI turn. A show or hide takes effect
        // before the same update's Tx.minimize is taken by the shell below.
        if req.showsWindow, window?.isVisible == false {
            guard runtime.pollHiddenBeforeShow(at: now, applyShell: {
                !runtime.applyMacShellRequests(to: window, launcher: macosWindow.launcher)
            }) else { return (false, false, false) }
        }
        switch req.window {
        case .open: dispatch(.open)
        case .show: dispatch(.show)
        case .hide: dispatch(.hide)
        case .close: dispatch(.close); return (false, false, false)
        case .none: break
        }
        switch req.activation {
        case .activate, .focus: dispatch(.focus)
        case .minimize: _ = rt(runtimeObj).minimizeStep(.asked)
        case .none: break
        }
        return (req.pollOnly, runtime.keepResting(after: req, at: now, compositorAnimating: compositorAnimating),
                req.changedByUpdates || req.hotDidDrain)
    }
    @MainActor func applyMacShellRequests(runtimeObj: AnyObject, window: NSWindow?) -> Bool {
        rt(runtimeObj).applyMacShellRequests(to: window, launcher: macosWindow.launcher)
    }
    @MainActor func registerLifecycle(
        _ lifecycle: MacOSWindowLifecycle, displayRun: DesktopDisplayRun, runtimeObj: AnyObject, window: NSWindow, accessory: Bool,
        hide: @escaping () -> Void, cancel: @escaping () -> Void,
        activate: @escaping () -> Void, redraw: @escaping () -> Void, now: @escaping () -> Double
    ) {
        rt(runtimeObj).attachDocument(macosWindow, title: title, to: window)
        if let app = spec.desktopBuilder {
            displayRun.attach(app: app, runtime: rt(runtimeObj), now: { [weak handle] in
                guard let handle, !handle.isClosed else { return nil }
                return now()
            }, redraw: { redraw() })
        }
        let power: ((PowerEvent) -> Void)? = spec.onPower.map { hook in
            { [runtime = rt(runtimeObj)] event in
                runtime.update(at: now()) { state, tx in hook(&state, event, &tx) }
                redraw()
            }
        }
        lifecycle.add(
            window, runtime: rt(runtimeObj), main: !secondary,
            keepRunning: spec.keepRunning || accessory || spec.windowless,
            onPower: power,
            onCloseRequest: spec.onCloseRequest, onQuitRequest: spec.effectiveOnQuitRequest,
            cleanup: spec.onQuitCleanupHook, keepVisible: spec.keepVisibleDuringQuitCleanupEnabled,
            hide: hide, cancel: cancel, activate: activate, redraw: redraw, now: now
        )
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
    var hasCompositor: Bool { spec.compositor != nil }

    func prepareOffscreenInput(runtimeObj: AnyObject, at time: Double) {
        rt(runtimeObj).prepareOffscreenInput(spec.compositor, at: time)
    }

    func offscreenWake(runtimeObj: AnyObject, renderer: MetalRenderer,
                       invalidate: () -> Void, shell: () -> Void) -> OffscreenUpdate? {
        rt(runtimeObj).runOffscreenTurn(
            spec.compositor, gpu: OffscreenGPU(renderer), invalidate: invalidate, applyShell: shell
        )
    }

    var compositorAnimating: Bool { spec.compositor?.isAnimating ?? false }
    var wideColorSurface: Bool { spec.wideColor }
    var surfacePresentMode: (vsync: Bool, frameLatency: UInt8) {
        (spec.vsync, UInt8(clamping: spec.frameLatency ?? 2))
    }
    func surfaceSrgbBlend(runtimeObj: AnyObject) -> Bool { rt(runtimeObj).srgbBlend }
    func surfaceWideColorDepth(runtimeObj: AnyObject) -> WideColorDepth { rt(runtimeObj).wideColorDepth() }
    func drawableReadDemand(runtimeObj: AnyObject) -> DrawableReadDemand {
        DrawableReadDemand(rt(runtimeObj), compositor: spec.compositor)
    }
    func updateWindowOrigin(runtimeObj: AnyObject, origin: MacOSWindowOrigin?) {
        let runtime = rt(runtimeObj)
        if runtime.updateMacOSOrigin(origin) { runtime.waker.wake() }
    }
    func inputPoint(runtimeObj: AnyObject, fromWindow point: Vec2) -> Vec2 {
        rt(runtimeObj).inputPoint(fromWindow: point)
    }
    var compositorDrawsOwnContent: Bool { spec.compositor?.drawsOwnContent ?? false }
    func flushWindowHaptics(runtimeObj: AnyObject, play: Bool) {
        rt(runtimeObj).flushWindowHaptics(play: play)
    }

    func windowHasFrameWork(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).windowHasFrameWork
    }
    var observesFrameGPU: Bool { reports?.obsFastPathTarget != nil }
    func wheelGestureActive(runtimeObj: AnyObject) -> Bool { rt(runtimeObj).wheelGestureActive() }

    func beginRedraw(runtimeObj: AnyObject) -> (any WindowFrameTiming)? {
        FrameRedraw(reports, runtime: rt(runtimeObj), liveWindow: true)
    }

    func observeInput(runtimeObj: AnyObject, kind: HostInputKind, timestamp: Double?, repeated: Bool) {
        reports?.noteInputNow()
        if kind == .keyPress || kind == .keyRelease {
            reports?.host?.reportKey(pressed: kind == .keyPress, isRepeat: repeated,
                                     hasFocus: rt(runtimeObj).windowFocused, inputTime: timestamp)
        }
    }
    #endif
    let secondary: Bool
    let handle: WindowHandle
    private var didFireCreated = false
    private var announcedWindow = false

    init(spec: AppWindowSpec<State>, handle: WindowHandle, secondary: Bool) {
        self.spec = spec
        #if os(macOS)
        reports = FrameReports.forSpec(spec)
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
    var macosWindow: MacWindowOptions { spec.macosWindow.withPortableExclude(spec.excludeFromCaptureValue) }
    var chrome: Chrome { spec.chrome }
    var titlebar: Titlebar? { spec.titlebar }
    var openAs: OpenAs { spec.openAs }
    var inactive: Bool { spec.inactive }
    var keepRunning: Bool { spec.keepRunning }
    var releasesGpuWhenClosed: Bool { spec.releasesGpuWhenClosed }

    func applyWindowTooling(runtimeObj: AnyObject, args: ToolingArgs) throws {
        try rt(runtimeObj).startToolingWindow(spec, args: args, windowed: true)
    }

    func createRuntime(pixelScale: Float, systemDark: Bool, reducedMotion: Bool, waker: Waker) -> AnyObject {
        createRuntime(pixelScale: pixelScale, systemDark: systemDark, reducedMotion: reducedMotion,
                      waker: waker, browserSetup: nil)
    }

    func createRuntime(pixelScale: Float, systemDark: Bool, reducedMotion: Bool, waker: Waker,
                       browserSetup: ((Waker) -> Void)?,
                       browserStateSetup: ((inout State, Waker) -> Void)? = nil) -> Runtime<State> {
        let (initial, sceneSetup, sceneWindows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0, dt: 0)) { PerfLaunch.initialize(spec.appSpec.makeState) }
        }
        var initialState = initial
        #if DEBUG
        if let bytes = initialDevSnapshot {
            initialDevSnapshot = nil
            if let hooks = spec.devStateHooks {
                WindowTurnHooks.restore(&initialState, hooks: spec.appSpec.turnHooks) {
                    hooks.restore(&$0, bytes)
                }
            }
        }
        #endif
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
        #if os(macOS)
        if allowsAsyncSystemFallbacks { rt.enableAsyncSystemFallbacks() }
        #else
        rt.enableAsyncSystemFallbacks()
        #endif
        rt.setMediaKeys(spec.mediaKeys)
        rt.setInputDispatch(keyboard: spec.keyboardDispatch, pointer: spec.pointerDispatch)
        if let strictKeys = spec.appSpec.strictKeys { rt.setStrictKeys(strictKeys) }
        rt.seedWindowAppearance(spec.colorScheme)
        let backdrop = spec.windowBackdrop.resolvingFallback(spec.options.windowBackdrop)
        if backdrop.isActive { rt.sync2921.pendingWindowBackdrop = backdrop }
        #if os(macOS)
        rt.takesDragOutAfterFrame = true
        rt.configureDesktopWindow(spec.desktopBuilder, key: spec.key, resizeEdges: spec.resizeEdgesValue,
                                  borderless: spec.options.borderless || spec.chrome.borderless)
        #else
        rt.setWindowKey(spec.key)
        #endif
        rt.windowTitle = spec.appSpec.title
        rt.recordEvents = false
        rt.urlOpener.headless = false
        rt.srgbBlend = spec.appSpec.srgbBlend
        rt.configureFamilyFeatures(spec.appSpec.familyFeatureDefaults)
        rt.setMaxNativeMaterials(spec.maxNativeMaterials)
        rt.gpuLossPolicy = spec.gpuLossPolicy
        rt.poll = spec.appSpec.poll
        rt.setOnClockChange(spec.appSpec.onClockChange)
        rt.motionNeedsCause = true
        rt.turnHooks = spec.appSpec.turnHooks
        rt.onAppFileDrop = spec.appSpec.onFileDrop
        rt.onFileDrop = spec.appSpec.onFileDropPhase
        rt.nativeHelp = true
        rt.fitHeight = spec.fitContentHeight
        rt.fitWindowState.anchor = spec.options.resizeAnchor
        rt.fitWindowState.centering.setCenterOnFirstFit(spec.creationPlacement == .centered)
        rt.readSystemContrastSettings()
        spec.configureRuntime?(rt)
        rt.sharedWindowSettings = SharedWindowSettings(spec)
        rt.seedSystemChrome(spec.systemChrome)
        #if os(macOS)
        rt.srgbBlend = WindowSurfaceFormat.metal(wideColor: spec.wideColor, blend: spec.wideColorBlend,
            srgbBlend: rt.srgbBlend).effectiveSrgbBlend(rt.srgbBlend)
        #endif
        if let close = spec.onClose { rt.onClose = close }
        rt.onWindowEvent = spec.onWindowEvent
        rt.installPointerMap(spec.pointerMap)
        rt.installPopupMenus(from: spec)
        if let keymap = spec.initialKeymap { rt.setKeymap(keymap) }
        rt.onEdrHeadroom = spec.onEdrHeadroom
        rt.edrHasCompositor = spec.compositor != nil
        rt.edrWideColor = spec.wideColor
        // A window spec may override or clear hooks inherited from the app.
        rt.onQuit = spec.onQuit
        rt.onClipboardChange = spec.onClipboardChange
        rt.onFrameLanded = spec.onFrameLanded
        rt.serviceHandlers = spec.serviceHandlers
        #if os(macOS)
        rt.setHasNativeMenubar(AppMenuBridge.hasApplicationMenubar(spec.appShared))
        #endif
        rt.watchClipboardChanges(shared: spec.appShared)
        rt.onActiveTrim = spec.onActiveTrim
        rt.onRest = spec.onRest
        rt.onMemoryWarning = spec.onMemoryWarning
        rt.trimHeapAtRest = spec.trimHeapAtRest
        rt.trimCHeapAtRest = spec.trimCHeapAtRest
        // `b7c08e2ae`: a primary app with `App.sharedWindow` windows shares its state with them.
        rt.linkPrimarySharedState(owner: spec.appShared, waker: waker)
        rt.mergeSceneSetup(sceneSetup)
        rt.mergeSceneWindows(sceneWindows)
        rt.textDisplayPolicy = spec.textDisplayPolicy
        spec.appShared?.bindMinimizedWindow(handle)
        spec.appShared?.setWaker(waker)
        if browserStateSetup != nil || browserSetup != nil {
            rt.runInitialSetup(browserStateSetup, then: browserSetup, waker: waker)
        }
        if rt.fitHeight { _ = rt.initialContentSize(limits: options.sizeLimits(appMin: hostMinSize)) }
        return rt
    }

    #if os(macOS)
    @MainActor func listenForServices(runtimeObj: AnyObject) {
        rt(runtimeObj).listenForServices(shared: spec.appShared, glue: MacOSServices.shared)
    }
    #endif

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
        rt(runtimeObj).attachGpuWindowHandle(handle)
        rt(runtimeObj).setGpuResourcesHosted(true)
    }

    var cpuLossPolicy: GpuLossPolicy { spec.gpuLossPolicy }

    @MainActor func prepareCPU(_ cpu: MacCPUWindow, runtimeObj: AnyObject) {
        let runtime = rt(runtimeObj)
        runtime.setGpuResourcesHosted(false)
        cpu.prepareFrame(runtime)
    }

    @MainActor func drawCPU(_ cpu: MacCPUWindow, runtimeObj: AnyObject, in view: NSView, nativeViews: MacNativeViews,
                            materialHost: (Bool) -> RuneMaterialHost?, at time: Double, started: Double, force: Bool, timing: (any WindowFrameTiming)?,
                            applyWindowRequests: () -> Bool) -> MacCPUWindow.Submission {
        cpu.draw(rt(runtimeObj), in: view, nativeViews: nativeViews, materialHost: materialHost, at: time, started: started, force: force,
                 reports: reports, compositor: spec.compositor, timing: timing, applyWindowRequests: applyWindowRequests)
    }

    func publishGpuSnapshots(_ renderer: MetalRenderer, runtimeObj: AnyObject) {
        let runtime = rt(runtimeObj)
        runtime.publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtime.runtimeId))
    }

    func makeGpuLossHost(_ renderer: MetalRenderer?, runtimeObj: AnyObject) -> WindowGpuLoss {
        if let renderer {
            rt(runtimeObj).installGpuTier(DisplayGpuAdapter(backend: .metal, device: renderer.device.name))
        }
        let host = WindowGpuLoss(policy: spec.gpuLossPolicy)
        host.attach(to: renderer?.gpuTracker, shared: spec.appShared, handle: handle, waker: rt(runtimeObj).waker)
        return host
    }

    func clearLostGpu(_ renderer: MetalRenderer, runtimeObj: AnyObject) {
        FrameCaptureHosting.cancel(rt(runtimeObj), .deviceLost)
        rt(runtimeObj).clearGpuLoss(renderer, handle: handle,
                                    lostEpoch: renderer.gpuTracker.isLost ? renderer.deviceKey.rawValue : nil)
        renderer.releaseDamageRetained()
        spec.compositor?.releaseGpu()
        renderer.detachGpu()
    }

    func stopTerminalInput(runtimeObj: AnyObject, reason: String) {
        reports?.clearInput()
        rt(runtimeObj).windDownTerminalGpu(reason)
    }

    func dropImages(runtimeObj: AnyObject) { rt(runtimeObj).dropImages() }

    func releaseHiddenGpu(_ renderer: MetalRenderer?, runtimeObj: AnyObject) {
        let runtime = rt(runtimeObj)
        FrameCaptureHosting.cancel(runtime, .windowClosed)
        runtime.clearGpuLoss(renderer, handle: handle, lostEpoch: nil)
        runtime.setGpuResourcesHosted(false)
        renderer?.releaseDamageRetained()
        spec.compositor?.releaseGpu()
        renderer?.detachGpu()
        runtime.releaseHidden()
    }

    func restoreRecoveredGpu(runtimeObj: AnyObject) {
        handle.setFailure(nil)
        spec.appShared?.setWindowError(nil)
        let runtime = rt(runtimeObj)
        runtime.setGpuResourcesHosted(true)
        FrameCaptureHosting.host(runtime)
        runtime.markNeedsCommit(settle: true)
    }

    @discardableResult
    func noteGpuFailure(_ message: String, initial: Bool) -> Bool {
        handle.setFailure(message)
        handle.updateVisibility(false)
        spec.appShared?.setVisible(false)
        spec.appShared?.setWindowError(message)
        if initial, spec.gpuLossPolicy == .terminal {
            spec.appShared?.gpuLossLatch?.recordFailure(kind: .initFailed, message: message)
            return true
        }
        return false
    }

    func createAttachedOverlays() -> [AnyObject] { spec.desktopBuilder?.createAttachedOverlays() ?? [] }

    @MainActor func makeTextIdleObserver(runtimeObj: AnyObject) -> AppleTextIdleObserver {
        AppleTextIdleObserver(runtime: rt(runtimeObj))
    }

    func cancelPreparedText(runtimeObj: AnyObject) {
        rt(runtimeObj).cancelPreparedText()
    }

    func collectPendingInteractions(runtimeObj: AnyObject) {
        rt(runtimeObj).interactionFlush(wait: false)
    }

    func renderFrame(runtimeObj: AnyObject, renderer: MetalRenderer, at time: Double, nativeMaterials: Bool,
                     gate: LoopGate, refreshHz: Double, hasAlpha: Bool) -> RenderFrame {
        let runtime = rt(runtimeObj)
        runtime.nativeMaterials = nativeMaterials
        return runtime.retainedHostFrame(renderer, at: time, refreshHz: refreshHz, gate: gate,
                                         compositorDrawsOwn: compositorDrawsOwnContent,
                                         hasAlpha: hasAlpha) { renderer.frame(runtime, at: time, asynchronousSubtrees: true) }
    }

    func abortRetainedHostDraw(runtimeObj: AnyObject) { rt(runtimeObj).abortRetainedHostDraw() }
    func hasRetainedHostDraw(runtimeObj: AnyObject) -> Bool { rt(runtimeObj).retainedHostSubmission != nil }

    func reportLauncherFailure(_ message: String?) {
        handle.setFailure(message)
        spec.appShared?.setWindowError(message)
    }

    func publishWindowVisibility(_ visible: Bool, minimized: Bool) {
        handle.updateVisibility(visible, minimized: minimized)
        spec.appShared?.setVisible(visible)
    }

    func present(_ frame: RenderFrame, drawable: CAMetalDrawable, renderer: MetalRenderer, runtimeObj: AnyObject,
                 dt: Float, started: Double, updateMs: Double, synchronized: Bool, committed: Bool,
                 target: Double?, refreshHz: Double?, timing: (any WindowFrameTiming)?,
                 presentationLog: DrawablePresentLog?, waitForGPU: Bool) -> Double? {
        let runtime = rt(runtimeObj)
        let token = runtime.watchPresentation(drawable, reports: reports, log: presentationLog)
        let activity = frame.compositorActivity(spec.compositor)
        renderer.beginFrameTelemetry(timing, width: frame.width, height: frame.height,
                                     forcedWhole: activity.wholeReason,
                                     meta: renderer.gpuFrameMeta(layer: drawable.layer))
        let encoding = FrameStageEmitter.enter(.encode)
        guard let count = renderer.present(frame: frame, drawable: drawable, compositor: spec.compositor, runtime: runtime,
                                           dt: dt, updateMilliseconds: updateMs, synchronized: synchronized,
                                           hostsCaptures: true, waitForGPU: waitForGPU,
                                           firstFrame: !handle.isReady, activity: activity) else {
            encoding.end()
            timing?.skipped(.surface)
            return nil
        }
        encoding.end()
        let submitted = CACurrentMediaTime()
        runtime.submittedDrawable(token, frameSeq: reports?.nextSeq, presentsAt: target)
        if runtime.serviceGpuResources(renderer, at: runtime.currentTime) { runtime.waker.wake() }
        (timing as? FrameRedraw<State>)?.finish(runtime, renderer: renderer)
        runtime.interactionSubmitted(at: submitted, target: target)
        reports?.presented(frame, at: runtime.currentTime, started: started, updateMs: updateMs, drawCount: count,
                           committed: committed, runtime: runtime, compositor: spec.compositor, target: target,
                           refreshHz: refreshHz, submitted: submitted)
        return submitted
    }

    var externalGpu: ExternalGpu? { spec.externalGpu }

    func hasPendingFrameCaptures(runtimeObj: AnyObject) -> Bool {
        rt(runtimeObj).hasPendingFrameCaptures || rt(runtimeObj).hasPendingAfterPresented || rt(runtimeObj).hasPendingGpuResourceReads
    }

    func cancelCaptures(runtimeObj: AnyObject, error: CaptureError) {
        FrameCaptureHosting.cancel(rt(runtimeObj), error)
        rt(runtimeObj).setGpuResourcesHosted(false)
        rt(runtimeObj).discardPresentations()
        rt(runtimeObj).presentShutdown()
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
        req.applyPlacement(to: handle)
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
        return req
    }

    func detachNativeMenu(_ runtimeObj: AnyObject) {
        rt(runtimeObj).setHasNativeMenubar(false)
        markMenusRunning(false)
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
        guard let appShared = spec.appShared, !RuneDefaultMacMenus.isWaitingForBar else { return }
        let snap = AppMenuBridge.snapshot(for: appShared)
        guard snap.revision != appliedRevision else { return }
        appliedRevision = snap.revision
        if snap.items.isEmpty {
            RuneNativeMenuHost.shared.clear(ifOwnedBy: runtimeObj)
            return
        }
        let revision = snap.revision
        do {
            try RuneNativeMenuHost.shared.apply(items: snap.items, owner: runtimeObj) { [weak appShared] itemId in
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
        #if os(macOS)
        reports?.host?.reportFocus(focused)
        if !focused { reports?.clearInput() }
        #endif
        r.dispatchFocus(focused)
    }

    func readSystemAccessibilitySettings(runtimeObj: AnyObject, forceReducedMotion: Bool) {
        #if os(macOS)
        rt(runtimeObj).syncHostSystemPreferences(forceReducedMotion: forceReducedMotion)
        #else
        rt(runtimeObj).readSystemAccessibilitySettings(forceReducedMotion: forceReducedMotion)
        #endif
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
        #if os(macOS)
        rt(runtimeObj).hostPointerDown(at: at, button: button, mods: mods, controlClickIsSecondary: true, at: time)
        #else
        rt(runtimeObj).pointerDown(at: at, button: button, mods: mods, at: time)
        #endif
    }

    func pointerUp(runtimeObj: AnyObject, at: Vec2, button: PointerButton, mods: Mods, at time: Double) {
        #if os(macOS)
        rt(runtimeObj).hostPointerUp(at: at, button: button, mods: mods, at: time)
        #else
        rt(runtimeObj).pointerUp(at: at, button: button, mods: mods, at: time)
        #endif
    }

    func wheel(runtimeObj: AnyObject, event: WheelEvent, at: Vec2, now: Double) {
        rt(runtimeObj).appKitWheel(event, at: at, now: now)
    }

    func keyUp(runtimeObj: AnyObject, event: KeyEvent, at: Double) -> Bool {
        rt(runtimeObj).keyUp(event, at: at)
    }

    func mediaKeysEnabled(runtimeObj: AnyObject) -> Bool { rt(runtimeObj).mediaKeysEnabled }

    func dispatchMediaKey(runtimeObj: AnyObject, key: DecodedMediaKey, mods: Mods, at: Double) -> Bool {
        rt(runtimeObj).dispatchMediaKey(key, mods: mods, at: at)
    }

    func keyDown(runtimeObj: AnyObject, event: KeyEvent, at: Double) -> Bool {
        rt(runtimeObj).keyDown(event, at: at)
    }

    @MainActor
    func keyDownWithClipboardSync(runtimeObj: AnyObject, event: KeyEvent, editingCommands: [KeyEvent], isRepeat: Bool, at: Double) -> Bool {
        #if os(macOS)
        return MacOSClipboardSync.dispatchKeyWithSync(event, runtime: rt(runtimeObj), editingCommands: editingCommands, isRepeat: isRepeat, at: at)
        #else
        return rt(runtimeObj).keyDown(event, isRepeat: isRepeat, at: at)
        #endif
    }

    @MainActor
    func keyDownWithClipboardSync(runtimeObj: AnyObject, event: KeyEvent, raw: RawKeyEvent?, editingCommands: KeyCommands, isRepeat: Bool, at: Double) -> Bool {
        #if os(macOS)
        return MacOSClipboardSync.dispatchKeyWithSync(event, runtime: rt(runtimeObj), raw: raw, editingCommands: editingCommands, isRepeat: isRepeat, at: at)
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

    func takeHostedFileDialog(runtimeObj: AnyObject) -> FileDialogPending? {
        rt(runtimeObj).refuseUserPresence()
        return rt(runtimeObj).takeHostedFileDialog()
    }

    func answerHostedFileDialog(runtimeObj: AnyObject, pending: FileDialogPending, result: RuntimeFileDialogResult) {
        rt(runtimeObj).answerHostedFileDialog(pending, result)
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

    func imeOptionAsAltMode(runtimeObj: AnyObject) -> OptionAsAlt {
        rt(runtimeObj).effectiveImeOptionAsAltMode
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
                                             force: Bool, callbacks: MacOSAccessibilityCallbacks,
                                             outcome: FrameOutcome?, windowMoving: Bool, owed: Bool) -> Bool {
        let runtime = rt(runtimeObj)
        return runtime.desktopAccessibilityTurn(outcome, reports: reports, windowMoving: windowMoving, owed: owed) {
            host.synchronize(runtime, in: view, force: force, callbacks: callbacks)
        }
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
        rt(runtimeObj).cancelShares(at: at)
        rt(runtimeObj).cancelUserPresence()
    }

    func takeDragOutStart(runtimeObj: AnyObject) -> DragOutStart? {
        rt(runtimeObj).takeDragOutStart()
    }

    func finishDragOut(runtimeObj: AnyObject, outcome: DragOutcome, at: Double) {
        rt(runtimeObj).finishDragOut(outcome, at: at)
    }

    func takeDragOut(runtimeObj: AnyObject) -> DragOutStart? {
        rt(runtimeObj).takeDragOut()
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

    func queueDragEnd(runtimeObj: AnyObject, path: String, outcome: DragOutcome) {
        rt(runtimeObj).queueDragEnd(path: path, outcome)
    }

    func copyTitlebarDragHits(runtimeObj: AnyObject, point: Vec2) -> Bool {
        guard spec.titlebar != nil || spec.chrome.dragRegions else {
            return false
        }
        return rt(runtimeObj).isBareTitlebarDragRegion(at: point)
    }

    func runQuitHook(runtimeObj: AnyObject) {
        rt(runtimeObj).dispatchQuit()
    }

    func runReopenHook(runtimeObj: AnyObject, hasVisibleWindows: Bool) -> Bool {
        guard let onReopen = spec.onReopen else { return false }
        let r = rt(runtimeObj)
        var handled = false
        r.updateIf(at: r.currentTime) { state, tx in
            handled = onReopen(&state, hasVisibleWindows, &tx)
            return handled
        }
        return handled
    }

    func runOpenUrlHook(runtimeObj: AnyObject, url: String) {
        guard let onOpenUrl = spec.onOpenUrl else { return }
        rt(runtimeObj).update { state, tx in
            onOpenUrl(&state, url, &tx)
        }
    }

    func fireOnCreated() {
        guard !announcedWindow else { return }
        announcedWindow = true
        if !didFireCreated {
            didFireCreated = true
            spec.onCreated?(handle)
        }
        if let onWindow = spec.onWindow {
            onWindow(handle)
        } else {
            #if os(macOS) || os(Windows) || os(Linux)
            spec.desktopBuilder?.onWindowHook?(handle)
            #endif
        }
    }

    func fireOnWindowReleased() {
        guard announcedWindow else { return }
        announcedWindow = false
        if let onReleased = spec.onWindowReleased {
            onReleased(handle)
        } else {
            #if os(macOS) || os(Windows) || os(Linux)
            spec.desktopBuilder?.onWindowReleasedHook?(handle)
            #endif
        }
    }

    func fireOnReady() {
        if !handle.isClosed { spec.onReady?(handle) }
    }

    func trimIdleCaches(runtimeObj: AnyObject, at now: Double) {
        rt(runtimeObj).rest(at: now)
    }

    func trimActiveCaches(runtimeObj: AnyObject, at now: Double) {
        rt(runtimeObj).trimWhileDrawing(at: now)
    }

    func trimForWindowRest(_ effect: WindowRestMachine.Effect, runtimeObj: AnyObject, at now: Double) -> WindowRestDelivery {
        rt(runtimeObj).trimForWindowRest(effect, at: now, launcher: macosWindow.launcher)
    }

    func setNetworkWatch(_ watching: Bool, runtimeObj: AnyObject) {
        let runtime = rt(runtimeObj)
        if watching { runtime.attachNetworkWatch() }
        else { runtime.detachNetworkWatch() }
    }

    func memoryWarning(all: Bool, runtimeObj: AnyObject, at now: Double) -> WindowRestDelivery {
        rt(runtimeObj).memoryWarning(all: all, launcher: macosWindow.launcher, at: now)
    }

    func shortcutRegistry(runtimeObj: AnyObject) -> ShortcutRegistry? {
        rt(runtimeObj).shortcutRegistry
    }

    func makeDesktopMember(scale: Float, dark: Bool, isMain: Bool) -> any DesktopMember {
        let member = DesktopWindow(
            key: spec.key,
            spec: spec,
            scale: scale,
            dark: spec.appSpec.dark ?? dark,
            isMain: isMain
        )
        member.hostHandle = handle
        member.runtime.attachSystemChromeHandle(handle)
        return member
    }

    var hasAppGlobalShortcuts: Bool {
        spec.appShared?.shortcuts.hasAppShortcuts ?? false
    }

    func attachShortcuts(wake: Waker, headless: Bool) -> ShortcutGuard? {
        guard let appShared = spec.appShared else { return nil }
        #if os(Linux)
        let wayland = !headless && DesktopShortcutDriver.usesWayland
        #else
        let wayland = false
        #endif
        return ShortcutGuard.attach(shared: appShared, wake: wake, headless: headless, wayland: wayland)
    }

    func runHeadless(args: ToolingArgs) throws -> HeadlessRunner.Output {
        #if canImport(Metal)
        if let gpu = spec.externalGpu, HeadlessExternalGpu.current !== gpu {
            return try HeadlessExternalGpu.$current.withValue(gpu) { try runHeadless(args: args) }
        }
        #endif
        let configure = spec.configureRuntime
        // A selected static window has the same argument precedence as a
        // newly opened one, even when its own arguments are explicitly empty.
        var own = try spec.tryResolveArgs { args }
        own.windowName = nil
        return try HeadlessRunner.runHostedWindowSpec(
            spec.appSpec,
            args: own,
            chrome: spec.chrome,
            customTitlebar: spec.titlebar,
            windowKey: spec.key,
            availableWindows: [spec.key],
            onReady: spec.onReady,
            playgroundHost: spec.desktopBuilder?.playgroundHost,
            compositor: spec.compositor,
            appShared: spec.appShared,
            windowOptions: spec.options,
            menuItems: spec.menuItems,
            fitContentHeight: spec.fitContentHeight,
            onPower: spec.onPower,
            onCloseRequest: spec.onCloseRequest,
            onQuitRequestWithReason: spec.effectiveOnQuitRequest,
            onQuitCleanup: spec.onQuitCleanupHook,
            keepVisibleDuringQuitCleanup: spec.keepVisibleDuringQuitCleanupEnabled,
            onOpenFiles: spec.onOpenFiles,
            onQuit: spec.onQuit,
            onReopen: spec.onReopen,
            onOpenUrl: spec.onOpenUrl,
            onClipboardChange: spec.onClipboardChange,
            onFrameLanded: spec.onFrameLanded,
            serviceHandlers: spec.serviceHandlers,
            extraConfigure: { [spec] rt, _ in
                configure?(rt)
                rt.onClose = spec.onClose
                rt.installPopupMenus(from: spec)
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

final class PendingWindowIdentity: Sendable {}

/// Multi-window flattening, validation, dynamic opening, and native launch (`crates/rune/src/window/spec.rs`).
public enum RuneMultiWindow {
    private static let openedLock = NSLock()
    nonisolated(unsafe) private static var pendingOpened: [AnyWindowSpec] = []
    nonisolated(unsafe) private static var wakeHost: (@Sendable () -> Void)?

    static func setOpenWake(_ wake: (@Sendable () -> Void)?) {
        openedLock.withLock { wakeHost = wake }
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
        var seen = Set<TextUTF8Key>()
        for w in windows {
            guard !w.key.isEmpty, seen.insert(TextUTF8Key(w.key)).inserted else {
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
            // Swift callers may request the *same* spec twice during one UI
            // turn. Preserve its pending handle, but never coalesce unrelated
            // specs by key. Once drained, live-key checks belong to the host.
            if wakeHost != nil, !spec.key.isEmpty, let prior = pendingOpened.first(where: {
                TextUTF8Key.equalBytes($0.key, spec.key) &&
                    ($0.nativeHostEntry as? TypedHostedWindowEntry<State>)?.spec.pendingOpenIdentity === spec.pendingOpenIdentity
            })?.handle {
                openedLock.unlock()
                prior.open()
                return prior
            }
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
        let fromFactory = takeOpened()
        let flat = flattenWithOverlays(windows + fromFactory)
        try validate(flat)
        if flat.isEmpty && !args.listWindows {
            throw ToolingError.invalidArgument("the app created no windows")
        }
        guard try RuneStartup.validateWindows(flat, args: args) else {
            return HeadlessRunner.Output(finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]),
                                         treeJSON: Data("{}".utf8), windowKeys: flat.map(\.key))
        }
        if let name = args.windowName, flat.contains(where: { TextUTF8Key.equalBytes($0.key, name) && $0.isHeadlessOverlay }) {
            if args.htmlPath != nil { throw ToolingError.invalidArgument("--html export is not supported for overlays") }
            if args.planPath != nil { throw ToolingError.invalidArgument("--plan is not supported for overlays") }
        }
        // `d4cf8549d`: `--window KEY` naming an `openWindow` window, window-switching scripts and
        // `--list-windows --scene` run the multi-window headless pool.
        if !flat.isEmpty, let routed = try HeadlessWindows.routeMultiWindow(
            flat, args: args, hasFactoryWindows: !fromFactory.isEmpty
        ) { return routed }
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
            if let unsupported = flat.first(where: { $0.nativeHostEntry == nil }) {
                throw ToolingError.invalidArgument("window \"\(unsupported.key)\" requires an AppWindowSpec to render headless")
            }
            let loaded = try DesktopComposite.loadBackdrop(imagePath: desktopPath, args: args)
            let dark = args.darkOverride ?? true
            return try VirtualDesk.runHeadlessDesktop(
                args: args,
                options: options,
                desktop: loaded.desktop,
                backdropRGBA: loaded.rgba,
                width: loaded.pixelWidth,
                height: loaded.pixelHeight
            ) {
                flat.enumerated().map { idx, spec in
                    spec.makeHostEntry().makeDesktopMember(
                        scale: args.pixelScale, dark: dark, isMain: idx == 0
                    )
                }
            }
        }
        let target: AnyWindowSpec
        if let requested = args.windowName {
            guard let found = flat.first(where: { TextUTF8Key.equalBytes($0.key, requested) }) else {
                throw MultiWindowError.unknownWindow(key: requested, available: keys)
            }
            target = found
        } else {
            // The empty list was handled above, including --list-windows.
            target = flat[0]
        }
        // Pass `windowName: nil` since window routing already selected `target`.
        guard let entry = target.nativeHostEntry else {
            throw ToolingError.invalidArgument("window \"\(target.key)\" requires an AppWindowSpec to render headless")
        }
        var resolvedArgs = args
        resolvedArgs.windowName = nil
        return try entry.runHeadless(args: resolvedArgs)
    }

    /// Runs a multi-window application (`run_windows`).
    @MainActor
    public static func runWindows(
        _ windows: [AnyWindowSpec],
        options: RunOptions = RunOptions(),
        arguments: [String]? = nil
    ) throws {
        guard let parsed = try RuneStartup.arguments(arguments ?? options.arguments) else { return }
        if StartupScope.current == nil { ToolingProcessArgs.setProcessExtra(parsed.extraArgs) }
        if parsed.isHeadlessRequested {
            return try runHeadlessFactory(options: options, parsed: parsed) { _ in windows }
        }
        try runConfigured(windows, options: options, parsed: parsed)
    }

    @MainActor
    internal static func runConfigured(_ windows: [AnyWindowSpec], options: RunOptions, parsed: ToolingArgs,
                                       initialDisplays: [DisplayInfo]? = nil) throws {
        try runConfigured(windows, options: options, parsed: parsed, initialDisplays: initialDisplays,
                          launch: DesktopLaunchConfig(options: options))
    }

    @MainActor
    internal static func runConfigured(_ windows: [AnyWindowSpec], options: RunOptions, parsed: ToolingArgs,
                                       initialDisplays: [DisplayInfo]? = nil, launch: DesktopLaunchConfig) throws {
        let flat = flatten(windows)
        try validate(flat)
        if parsed.isHeadlessRequested {
            _ = try runHeadless(flat, args: parsed, options: options)
            return
        }
        guard try RuneStartup.validateWindows(flat, args: parsed) else { return }
        #if os(macOS)
        try RuneMultiWindowHost.run(flat, options: options, parsed: parsed, initialDisplays: initialDisplays,
                                    launch: launch)
        #elseif os(Windows) || os(Linux)
        try DesktopWindowGroup.run(flat, options: options, parsed: parsed, initialDisplays: initialDisplays)
        #else
        _ = try runHeadless(flat, args: parsed, options: options)
        #endif
    }

    /// Begin the native prewarm before calling into application code. A CPU
    /// hint controls only this speculative work. Each returned window still
    /// selects its own renderer using its own CpuFirst and loss policy.
    @MainActor
    internal static func runNativeFactory(
        options: RunOptions, parsed: ToolingArgs, cpuFirst: CpuFirst = .auto,
        _ build: () throws -> ([AnyWindowSpec], [DisplayInfo]?)
    ) throws {
        #if os(macOS)
        let launch = DesktopLaunchConfig(options: options, prewarmHandled: true)
        WarmGpuCoordinator.shared.reopenPrewarm()
        if launch.macOSWarmLaunch {
            MacCPUWindow.prewarmIfNeeded(mode: cpuFirst, policy: .recover, externalGPU: nil)
        }
        // A factory or validation failure can occur before a window takes
        // responsibility for ending prewarm. Never release a claimed device.
        defer { if launch.macOSWarmLaunch { discardPrewarm() } }
        #else
        let launch = DesktopLaunchConfig(options: options)
        #endif
        let (windows, displays) = try build()
        try runConfigured(windows, options: options, parsed: parsed, initialDisplays: displays, launch: launch)
    }

    /// Factories can query displays and open windows before creating the
    /// first spec. Replay the same script that supplied their display data.
    /// The original Swift entry points publish the completed report, while
    /// an enclosing launch keeps its own arguments and report.
    @MainActor
    internal static func runHeadlessFactory(
        options: RunOptions, parsed: ToolingArgs, _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
    ) throws {
        try StartupScope.runHeadlessProcess(parsed) { scope in
            try $openedScope.withValue(OpenedScope()) {
                let windows = factory(scope.displays)
                try runConfigured(windows, options: options, parsed: parsed, initialDisplays: scope.displays)
            }
        }
    }

    /// Runs a multi-window application constructed with explicit `arguments` (`rune::run_windows_with_args`).
    @MainActor
    public static func runWindowsWithArgs(
        options: RunOptions = RunOptions(),
        arguments: [String],
        _ factory: (ToolingArgs) -> [AnyWindowSpec]
    ) throws {
        guard let parsed = try RuneStartup.arguments(arguments) else { return }
        if StartupScope.current == nil { ToolingProcessArgs.setProcessExtra(parsed.extraArgs) }
        if parsed.isHeadlessRequested {
            return try runHeadlessFactory(options: options, parsed: parsed) { _ in factory(parsed) }
        }
        try runNativeFactory(options: options, parsed: parsed) { (factory(parsed), nil) }
    }

    /// Display-aware overload of `runWindowsWithArgs` mirroring `rune::run_windows_with_args(|displays| ...)`.
    @MainActor
    @_disfavoredOverload
    public static func runWindowsWithArgs(
        options: RunOptions = RunOptions(),
        arguments: [String],
        _ factory: ([DisplayInfo]) -> [AnyWindowSpec]
    ) throws {
        guard let parsed = try RuneStartup.arguments(arguments) else { return }
        if StartupScope.current == nil { ToolingProcessArgs.setProcessExtra(parsed.extraArgs) }
        if parsed.isHeadlessRequested {
            return try runHeadlessFactory(options: options, parsed: parsed, factory)
        }
        try runNativeFactory(options: options, parsed: parsed) {
            #if os(macOS) || os(Linux) || os(Windows)
            let displays = try DesktopDisplays.connected()
            #else
            let displays = VirtualDesktop.single(scale: Double(max(0.5, parsed.pixelScale))).displayInfos()
            #endif
            return (factory(displays), displays)
        }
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

/// Fallible multi-window startup with call-local tooling state.
@MainActor
public func tryRunWindowsWithArgs(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: (ToolingArgs) -> [AnyWindowSpec]
) throws {
    _ = try tryRunWindowsWithArgsReport(options: options, arguments: arguments, factory)
}

/// Non-throwing multi-window entry point reporting failures through `RuneStartup`.
@MainActor
public func runWindowsWithArgsOrExit(
    options: RunOptions = RunOptions(),
    arguments: [String],
    _ factory: (ToolingArgs) -> [AnyWindowSpec]
) {
    RuneStartup.startApplication {
        try RuneMultiWindow.runWindowsWithArgs(options: options, arguments: arguments, factory)
    }
}
