import Foundation
import RuneMotion

// MARK: - Monotonic Fade Fence (`crate::machine::Attempt` / `Seq`)

/// Monotonic generation token fencing async AppKit fade completions against newer show/hide transitions.
public struct FenceAttempt: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

/// Monotonic fence generator matching `crate::machine::Seq`.
public struct FenceSequence: Equatable, Sendable {
    public private(set) var last: UInt64 = 0

    public init() {}

    public mutating func next() -> FenceAttempt {
        last &+= 1
        return FenceAttempt(last)
    }
}

// MARK: - Native macOS Panel Presence State Machine (`platform/macos/presence.rs`)

/// Pure state machine governing whether a macOS overlay NSPanel belongs on screen,
/// whether capture exclusion is applied, and how prewarm/fade completions fence against newer requests.
public struct MacOSPanelPresence: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case orderedOut
        case prewarmed
        case shown(warming: Bool)
        case fadingIn(fence: FenceAttempt, warming: Bool)
        /// `seen`: whether the panel was ordered on screen when the hide started.
        case fadingOut(fence: FenceAttempt, seen: Bool, warming: Bool)

        static func atRest(warming: Bool) -> Phase {
            warming ? .prewarmed : .orderedOut
        }

        var isWarming: Bool {
            switch self {
            case .orderedOut:
                return false
            case .prewarmed:
                return true
            case let .shown(warming),
                 let .fadingIn(_, warming),
                 let .fadingOut(_, _, warming):
                return warming
            }
        }

        func withWarming(_ warming: Bool) -> Phase {
            switch self {
            case .orderedOut, .prewarmed:
                return .atRest(warming: warming)
            case .shown:
                return .shown(warming: warming)
            case let .fadingIn(fence, _):
                return .fadingIn(fence: fence, warming: warming)
            case let .fadingOut(fence, seen, _):
                return .fadingOut(fence: fence, seen: seen, warming: warming)
            }
        }
    }

    public enum Event: Equatable, Sendable {
        case show(fadeSeconds: Double)
        case hide(fadeSeconds: Double)
        case prewarmBegins
        case prewarmEnds
        case fadeEnded(fence: FenceAttempt)
        case request(exclude: Bool)
    }

    public enum Effect: Equatable, Sendable {
        /// `sharingType` `.none` when true, `.readOnly` when false.
        case setSharing(Bool)
        case rejoinSpaces
        case orderIn(clearAlpha: Bool)
        case orderOut
        case setAlpha(Double)
        case ignoreMouse
        /// Switches what `occlusionState` override reports (`drawsOccluded`).
        case drawOccluded(Bool)
        /// Animates alpha toward target over optional `(durationSeconds, fence)`.
        case fade(alpha: Double, overSeconds: Double?, fence: FenceAttempt?)
        case resignKey
    }

    public private(set) var phase: Phase = .orderedOut
    public private(set) var fences = FenceSequence()
    public private(set) var requested: Bool
    public private(set) var drawsOccluded: Bool = false

    public init(requested: Bool = false) {
        self.requested = requested
    }

    /// Whether capture exclusion (`sharingType == .none`) should currently be active.
    public var isExcluded: Bool {
        requested && isOrdered
    }

    /// Outside a scoped prewarm acquisition, only shown or fading-out-after-show panels are ordered in.
    public var isOrdered: Bool {
        switch phase {
        case .orderedOut, .prewarmed:
            return false
        case .shown, .fadingIn:
            return true
        case let .fadingOut(_, seen, _):
            return seen
        }
    }

    /// Whether the app wants the panel seen (from show until hide; false during fade-out).
    public var isVisible: Bool {
        switch phase {
        case .shown, .fadingIn:
            return true
        case .orderedOut, .prewarmed, .fadingOut:
            return false
        }
    }

    public func withDrawsOccluded(_ value: Bool) -> MacOSPanelPresence {
        var copy = self
        copy.drawsOccluded = value
        return copy
    }

    private var wantsDrawOccluded: Bool {
        if phase.isWarming { return true }
        switch phase {
        case .fadingIn, .fadingOut:
            return true
        case .orderedOut, .prewarmed, .shown:
            return false
        }
    }

    public mutating func step(_ event: Event) -> [Effect] {
        switch event {
        case let .show(fadeSeconds):
            return stepShow(fadeSeconds: fadeSeconds)
        case let .hide(fadeSeconds):
            return stepHide(fadeSeconds: fadeSeconds)
        case .prewarmBegins:
            phase = phase.withWarming(true)
            return [.setAlpha(0.0), .ignoreMouse, .orderIn(clearAlpha: false), .drawOccluded(true)]
        case .prewarmEnds:
            phase = phase.withWarming(false)
            var effects: [Effect] = [.drawOccluded(wantsDrawOccluded)]
            if !isOrdered {
                effects.append(.orderOut)
            }
            return effects
        case let .fadeEnded(fence):
            return stepFadeEnded(fence: fence)
        case let .request(exclude):
            requested = exclude
            return [.setSharing(isExcluded)]
        }
    }

    private mutating func stepShow(fadeSeconds: Double) -> [Effect] {
        let fence = fences.next()
        let warming = phase.isWarming
        let fading = fadeSeconds > 0.0
        phase = fading ? .fadingIn(fence: fence, warming: warming) : .shown(warming: warming)
        return [
            .setSharing(isExcluded),
            .rejoinSpaces,
            .orderIn(clearAlpha: fading),
            .drawOccluded(wantsDrawOccluded),
            .fade(alpha: 1.0, overSeconds: fading ? fadeSeconds : nil, fence: fading ? fence : nil)
        ]
    }

    private mutating func stepHide(fadeSeconds: Double) -> [Effect] {
        let fence = fences.next()
        let warming = phase.isWarming
        let fading = fadeSeconds > 0.0
        let seen = isOrdered
        phase = fading ? .fadingOut(fence: fence, seen: seen, warming: warming) : .atRest(warming: warming)
        var effects: [Effect] = [
            .drawOccluded(warming),
            .ignoreMouse,
            .drawOccluded(wantsDrawOccluded),
            .fade(alpha: 0.0, overSeconds: fading ? fadeSeconds : nil, fence: fading ? fence : nil)
        ]
        if !fading {
            effects.append(.orderOut)
        }
        effects.append(.resignKey)
        effects.append(.setSharing(isExcluded))
        return effects
    }

    private mutating func stepFadeEnded(fence ended: FenceAttempt) -> [Effect] {
        switch phase {
        case let .fadingIn(fence, warming) where fence == ended:
            phase = .shown(warming: warming)
            return [.drawOccluded(warming)]
        case let .fadingOut(fence, _, warming) where fence == ended:
            phase = .atRest(warming: warming)
            return [.drawOccluded(warming), .orderOut, .setSharing(isExcluded)]
        default:
            return []
        }
    }
}

public typealias OverlayPresenceMachine = MacOSPanelPresence

// MARK: - Overlay-Level Presence & GPU Release State (`overlay/presence.rs`)

/// What a hidden overlay does with its GPU surface.
public enum OverlayGpuRelease: Equatable, Sendable {
    case keep
    case now
    case after(Double)

    /// Mirrors `overlay::presence::Release::new`: macOS honors only `release_gpu_when_hidden` (`.now`),
    /// retaining prewarmed panels with non-zero `after` as `.keep`.
    public static func make(afterSeconds: Double?, isMacOS: Bool) -> OverlayGpuRelease {
        guard let afterSeconds else { return .keep }
        if afterSeconds <= 0.0 { return .now }
        if !isMacOS { return .after(afterSeconds) }
        return .keep
    }
}

public enum OverlayPresenceEvent: Equatable, Sendable {
    case show
    case hide(fadeSeconds: Double, now: Double)
    case due(now: Double)
}

public enum OverlayPresenceEffect: Equatable, Sendable {
    case stopDrawing
    case hideWindow(fadeSeconds: Double)
    case releaseGpu
}

/// High-level overlay drawing/visibility/release state matching `crates/rune/src/overlay/presence.rs`.
public enum OverlayPresence: Equatable, Sendable {
    case hidden(releaseAt: Double?)
    case shown(occluded: Bool)
    case fadingOut(until: Double, length: Double, occluded: Bool)

    public static let initial = OverlayPresence.hidden(releaseAt: nil)

    public var isShown: Bool {
        if case .shown = self { return true }
        return false
    }

    public var isDrawing: Bool {
        if case .hidden = self { return false }
        return true
    }

    public var isFading: Bool {
        if case .fadingOut = self { return true }
        return false
    }

    public var isOccluded: Bool {
        switch self {
        case let .shown(occluded), let .fadingOut(_, _, occluded):
            return occluded
        case .hidden:
            return false
        }
    }

    /// True when the overlay currently draws no frames (hidden or occluded) and must advance
    /// pending clipboard/popup work immediately rather than deferring to the next drawn frame (`#1249`).
    public var isFrameless: Bool {
        !isDrawing || isOccluded
    }

    public var fadeEnd: Double? {
        if case let .fadingOut(until, _, _) = self { return until }
        return nil
    }

    public var releaseAt: Double? {
        if case let .hidden(releaseAt) = self { return releaseAt }
        return nil
    }

    public var deadline: Double? {
        switch self {
        case let .hidden(releaseAt):
            return releaseAt
        case .shown:
            return nil
        case let .fadingOut(until, _, _):
            return until
        }
    }

    @discardableResult
    public mutating func setOccluded(_ covered: Bool) -> Bool {
        switch self {
        case .fadingOut where covered:
            return false
        case .shown:
            self = .shown(occluded: covered)
            return true
        case let .fadingOut(until, length, _):
            self = .fadingOut(until: until, length: length, occluded: covered)
            return true
        case .hidden:
            return true
        }
    }

    public mutating func step(_ event: OverlayPresenceEvent, release: OverlayGpuRelease) -> [OverlayPresenceEffect] {
        switch (self, event) {
        case (.shown, .show):
            return []
        case (_, .show):
            self = .shown(occluded: false)
            return []
        case let (.shown(occluded), .hide(fadeSeconds, now)) where fadeSeconds > 0.0,
             let (.fadingOut(_, _, occluded), .hide(fadeSeconds, now)) where fadeSeconds > 0.0:
            self = .fadingOut(until: now + fadeSeconds, length: fadeSeconds, occluded: occluded)
            return [.hideWindow(fadeSeconds: fadeSeconds)]
        case let (.hidden, .hide(fadeSeconds, _)):
            return [.stopDrawing, .hideWindow(fadeSeconds: fadeSeconds)]
        case let (_, .hide(_, now)):
            return hideNow(now: now, release: release)
        case let (.fadingOut(until, _, _), .due(now)) where until <= now:
            return hideNow(now: now, release: release)
        case let (.hidden(releaseAt?), .due(now)) where releaseAt <= now:
            self = .hidden(releaseAt: nil)
            return [.releaseGpu]
        case (_, .due):
            return []
        }
    }

    private mutating func hideNow(now: Double, release: OverlayGpuRelease) -> [OverlayPresenceEffect] {
        let nextReleaseAt: Double?
        switch release {
        case let .after(after):
            nextReleaseAt = now + after
        case .keep, .now:
            nextReleaseAt = nil
        }
        self = .hidden(releaseAt: nextReleaseAt)
        var effects: [OverlayPresenceEffect] = [.stopDrawing, .hideWindow(fadeSeconds: 0.0)]
        if release == .now {
            effects.append(.releaseGpu)
        }
        return effects
    }

    /// Whether a hidden overlay has already given back its GPU surface: it defers GPU release
    /// (`release != .keep`) and no release deadline remains pending (`presence.rs::gpu_released`,
    /// `72250ec39`).
    public func gpuReleased(_ release: OverlayGpuRelease) -> Bool {
        release != .keep && self == .hidden(releaseAt: nil)
    }

    /// Whether the hidden overlay's glyph masks (atlas pages, glyph cache, text quads) should be
    /// dropped with its GPU surface; a prewarmed overlay keeps them so it shows at once
    /// (`lifetime.rs::masks_released`, `72250ec39`).
    public func masksReleased(_ release: OverlayGpuRelease, prewarm: Bool) -> Bool {
        !prewarm && gpuReleased(release)
    }
}

// MARK: - Overlay Options, Capabilities, Availability & Geometry (`overlay/options.rs`, `overlay.rs`)

public enum OverlayLevel: Int, Sendable, Equatable, Hashable {
    case status = 25
    case aboveStatus = 26
    case aboveOverlays = 27

    public var macosWindowLevel: Int { rawValue }
}

public enum OverlayInput: String, Sendable, Equatable, Hashable {
    case legacy
    case none
    case regions
    case all

    public func resolved(interactive: Bool) -> OverlayInput {
        switch self {
        case .legacy:
            return interactive ? .all : .none
        case .none, .regions, .all:
            return self
        }
    }
}

public enum OverlayAlign: String, Sendable, Equatable, Hashable {
    case start
    case center
    case end
}

public enum OverlaySupport: String, Sendable, Equatable, Hashable {
    case unknown
    case supported
    case requested
    case unsupported
    case failed
}

public struct OverlayCapabilities: Sendable, Equatable {
    public var captureExclusion: OverlaySupport
    public var nonactivatingKeys: OverlaySupport
    public var globalPointer: OverlaySupport
    public var placement: OverlaySupport = .unknown
    public var alwaysOnTop: OverlaySupport = .unknown
    public var clickThrough: OverlaySupport = .unknown
    public var idleInhibit: OverlaySupport = .unknown
    public var shortcutsInhibit: OverlaySupport = .unknown
    /// Wayland layer-shell outside-press catcher support (`OverlayCapabilities::outside`, `1c21eea40`).
    public var outside: OverlaySupport = .unsupported

    public init(
        captureExclusion: OverlaySupport = .unknown,
        nonactivatingKeys: OverlaySupport = .unknown,
        globalPointer: OverlaySupport = .unknown
    ) {
        self.captureExclusion = captureExclusion
        self.nonactivatingKeys = nonactivatingKeys
        self.globalPointer = globalPointer
    }

    internal static func placed(captureExclusion: OverlaySupport, nonactivatingKeys: OverlaySupport,
                                globalPointer: OverlaySupport) -> Self {
        var caps = Self(captureExclusion: captureExclusion, nonactivatingKeys: nonactivatingKeys,
                        globalPointer: globalPointer)
        caps.placement = .supported
        caps.alwaysOnTop = .supported
        caps.clickThrough = .supported
        caps.idleInhibit = .unsupported
        caps.shortcutsInhibit = .unsupported
        return caps
    }

    /// An ordinary Wayland xdg_toplevel has no positioning or stacking request.
    /// Only an entire input region can be enabled or disabled on this fallback.
    internal static func toplevel(input: OverlayInput) -> Self {
        var caps = placed(captureExclusion: .unsupported, nonactivatingKeys: .unsupported,
                          globalPointer: .unsupported)
        caps.placement = .unsupported
        caps.alwaysOnTop = .unsupported
        caps.clickThrough = input == .regions ? .unsupported : .supported
        return caps
    }
}

public enum OverlayAvailability: String, Sendable, Equatable, Hashable {
    case pending
    case available
    case unavailable
}

public struct OverlayCreated: Sendable, Equatable {
    public var windowNumber: UInt32?
    public var capabilities: OverlayCapabilities

    public init(windowNumber: UInt32? = nil, capabilities: OverlayCapabilities = OverlayCapabilities()) {
        self.windowNumber = windowNumber
        self.capabilities = capabilities
    }
}

public struct OverlaySurfaceSnapshot: Sendable, Equatable {
    public var frameCount: UInt64
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var backingScale: Float
    public var srgbBlend: Bool
    public var isVisible: Bool
    public var isDrawing: Bool
    public var isAnimating: Bool

    public init(
        frameCount: UInt64 = 0,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        backingScale: Float = 1,
        srgbBlend: Bool = true,
        isVisible: Bool = false,
        isDrawing: Bool = false,
        isAnimating: Bool = false
    ) {
        self.frameCount = frameCount
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.backingScale = backingScale
        self.srgbBlend = srgbBlend
        self.isVisible = isVisible
        self.isDrawing = isDrawing
        self.isAnimating = isAnimating
    }
}

/// Pure display-local placement & multi-monitor math matching `crates/rune/src/overlay/options.rs`.
public enum OverlayGeometry {
    public struct Placement: Sendable, Equatable {
        public var size: Vec2
        public var edge: ScreenEdge
        public var margin: Float
        public var align: OverlayAlign
        public var inset: Float

        public init(
            size: Vec2,
            edge: ScreenEdge = .top,
            margin: Float = 0,
            align: OverlayAlign = .center,
            inset: Float = 0
        ) {
            self.size = size
            self.edge = edge
            self.margin = margin
            self.align = align
            self.inset = inset
        }
    }

    /// Computes `[x, y, width, height]` in display-local top-left logical points.
    public static func localRect(
        at: Placement,
        placement: OverlayPlacement?,
        area: Vec2
    ) -> [Float] {
        let edge: ScreenEdge
        let margin: Float
        let align: OverlayAlign
        let inset: Float

        switch placement {
        case .fullDisplay:
            return [0, 0, area.x, area.y]
        case let .rect(rect):
            return [rect.x, rect.y, max(rect.width, 1), max(rect.height, 1)]
        case let .atPointer(offset), let .followPointer(offset):
            // No pointer known here: centers (`local_rect` -> `local_rect_with_pointer(.., None)`, `68ec9b5e6`).
            let (w, h) = (max(at.size.x, 1), max(at.size.y, 1))
            let (x, y) = clampAtPointer(size: (w, h), offset: offset, pointer: nil, area: (area.x, area.y))
            return [x, y, w, h]
        case let .edge(e, m):
            edge = e
            margin = m
            align = at.align
            inset = at.inset
        case let .edgeAligned(e, m, a, i):
            edge = e
            margin = m
            align = a
            inset = i
        case nil:
            edge = at.edge
            margin = at.margin
            align = at.align
            inset = at.inset
        }

        let w = max(at.size.x, 1)
        let h = max(at.size.y, 1)
        // Top/bottom align along x; left/right align along y (`ae992b12f`).
        func along(_ span: Float, _ size: Float) -> Float {
            switch align {
            case .start: return inset
            case .center: return (span - size) / 2
            case .end: return span - size - inset
            }
        }
        switch edge {
        case .top: return [along(area.x, w), margin, w, h]
        case .bottom: return [along(area.x, w), area.y - h - margin, w, h]
        case .left: return [margin, along(area.y, h), w, h]
        case .right: return [area.x - w - margin, along(area.y, h), w, h]
        }
    }

    /// Point-in-bounds check against `[left, top, right, bottom]` (`options::contains`).
    public static func contains(_ rect: [Float], x: Float, y: Float) -> Bool {
        guard rect.count >= 4 else { return false }
        return x >= rect[0] && y >= rect[1] && x < rect[2] && y < rect[3]
    }

    /// Point-in-XYWH check against `[x, y, width, height]`.
    public static func containsXYWH(_ rect: [Float], x: Float, y: Float) -> Bool {
        guard rect.count >= 4 else { return false }
        return x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
    }

    /// Picks the target display index given native bounds `[left, top, right, bottom]`.
    public static func chooseDisplay(
        bounds: [[Double]],
        primary: Int?,
        requested: Int?,
        pointer: (Double, Double)?
    ) -> Int? {
        if let requested, bounds.indices.contains(requested) {
            return requested
        }
        if let (px, py) = pointer {
            if let hit = bounds.firstIndex(where: { r in
                r.count >= 4 && px >= r[0] && py >= r[1] && px < r[2] && py < r[3]
            }) {
                return hit
            }
        }
        if let primary, bounds.indices.contains(primary) {
            return primary
        }
        return bounds.isEmpty ? nil : 0
    }

    /// Scale of the display holding most overlap area of `frame` (`[x, y, w, h]`).
    public static func scaleUnder(
        frame: [Double],
        displays: [(frame: [Double], scale: Double)]
    ) -> Double? {
        guard frame.count >= 4 else { return nil }
        func overlapArea(_ d: [Double]) -> Double {
            guard d.count >= 4 else { return 0 }
            let w = min(frame[0] + frame[2], d[0] + d[2]) - max(frame[0], d[0])
            let h = min(frame[1] + frame[3], d[1] + d[3]) - max(frame[1], d[1])
            return max(w, 0) * max(h, 0)
        }

        var bestArea: Double = 0
        var bestScale: Double?
        for (displayFrame, scale) in displays {
            let area = overlapArea(displayFrame)
            if area > 0 && area > bestArea {
                bestArea = area
                bestScale = scale
            }
        }
        return bestScale
    }

    /// Converts top-left display-local `[x, y, w, h]` into AppKit bottom-left screen coordinates.
    public static func appKitFrame(
        localRect: [Float],
        screenOrigin: (Double, Double),
        screenSize: (Double, Double)
    ) -> (x: Double, y: Double, width: Double, height: Double) {
        let x = Double(localRect[0])
        let y = Double(localRect[1])
        let w = Double(localRect[2])
        let h = Double(localRect[3])
        return (
            x: screenOrigin.0 + x,
            y: screenOrigin.1 + screenSize.1 - (y + h),
            width: w,
            height: h
        )
    }

    /// AppKit uses a bottom-up desktop. Clamp in top-down logical points, then
    /// reconstruct the origin preserving the window's original fractional size.
    static func followAppKitOrigin(
        screenOrigin: (Double, Double), screenSize: (Double, Double),
        size: (Double, Double), offset: Vec2, pointer: (Double, Double),
        policy: PointerEdgePolicy = .clamp
    ) -> (x: Double, y: Double) {
        let local = (Float(pointer.0 - screenOrigin.0), Float(screenOrigin.1 + screenSize.1 - pointer.1))
        let (x, y) = placeAtPointer(size: (Float(size.0), Float(size.1)), offset: offset,
                                    pointer: local, area: (Float(screenSize.0), Float(screenSize.1)), policy: policy)
        return (screenOrigin.0 + Double(x), screenOrigin.1 + screenSize.1 - Double(y) - size.1)
    }
}

// MARK: - Overlay Press Capture & Lost-Release State Machine (`platform/macos/hold.rs`, `pointer.rs`)

public struct OverlayHoldClick: Equatable, Sendable {
    public var down: Bool
    public var at: Vec2
    public var ends: Vec2?

    public init(down: Bool, at: Vec2, ends: Vec2? = nil) {
        self.down = down
        self.at = at
        self.ends = ends
    }

    public static func up(_ at: Vec2) -> OverlayHoldClick {
        OverlayHoldClick(down: false, at: at, ends: nil)
    }
}

public enum OverlayHoldEvent: Equatable, Sendable {
    case seen(down: Bool, at: Vec2, over: Bool)
    case dispatched(down: Bool)
    case positioning
    case released
    case sampled(buttonDown: Bool, now: Double, at: Vec2)
    case viewLost(last: Vec2?)
    case stopped
}

public enum OverlayHoldEffect: Equatable, Sendable {
    case deliver(Vec2)
    case releaseLost(Vec2)
}

public enum OverlayHoldState: Equatable, Sendable {
    case free(ups: [Vec2])
    case pressed(clicks: [OverlayHoldClick], at: Vec2)
    case releasing(clicks: [OverlayHoldClick], since: Double, at: Vec2)
    case rebound(clicks: [OverlayHoldClick], at: Vec2)
}

/// Overlay press capture & lost-release state machine (`crates/rune/src/platform/macos/hold.rs`).
public struct OverlayHold: Equatable, Sendable {
    public static let queuedUpGraceSeconds: Double = 2.0
    public static let unseenUpGraceSeconds: Double = 0.100

    public var state: OverlayHoldState

    public init(state: OverlayHoldState = .free(ups: [])) {
        self.state = state
    }

    public var isCaptured: Bool {
        if case .free = state { return false }
        return true
    }

    public var deadline: Double? {
        guard case let .releasing(clicks, since, _) = state else { return nil }
        let hasQueuedUp = clicks.contains { !$0.down }
        return since + (hasQueuedUp ? Self.queuedUpGraceSeconds : Self.unseenUpGraceSeconds)
    }

    public var isAheadOfClicks: Bool {
        switch state {
        case .free:
            return false
        case .releasing, .rebound:
            return true
        case let .pressed(clicks, _):
            return !clicks.isEmpty
        }
    }

    public var hasQueuedClicks: Bool {
        switch state {
        case let .free(ups):
            return !ups.isEmpty
        case let .pressed(clicks, _), let .releasing(clicks, _, _), let .rebound(clicks, _):
            return !clicks.isEmpty
        }
    }

    public var isButtonUp: Bool {
        switch state {
        case let .free(ups):
            return !ups.isEmpty
        case .releasing, .rebound:
            return true
        case let .pressed(clicks, _):
            return clicks.first.map { !$0.down } ?? false
        }
    }

    public var clicks: [OverlayHoldClick] {
        switch state {
        case let .free(ups):
            return ups.map { OverlayHoldClick.up($0) }
        case let .pressed(c, _), let .releasing(c, _, _), let .rebound(c, _):
            return c
        }
    }

    private var hasQueuedDown: Bool {
        switch state {
        case .free:
            return false
        case let .pressed(c, _), let .releasing(c, _, _), let .rebound(c, _):
            return c.contains { $0.down }
        }
    }

    private var lostPoint: Vec2? {
        let rose: Vec2
        let list: [OverlayHoldClick]
        switch state {
        case .free:
            return nil
        case let .pressed(c, at), let .releasing(c, _, at), let .rebound(c, at):
            list = c
            rose = at
        }
        if let first = list.first {
            return (first.down ? first.ends : first.at) ?? rose
        }
        return rose
    }

    private var lostBefore: Vec2? {
        let rose: Vec2
        let list: [OverlayHoldClick]
        switch state {
        case .free:
            return nil
        case let .pressed(c, at), let .releasing(c, _, at), let .rebound(c, at):
            list = c
            rose = at
        }
        return (list.last?.down ?? true) ? rose : nil
    }

    @discardableResult
    public mutating func step(_ event: OverlayHoldEvent) -> [OverlayHoldEffect] {
        switch event {
        case let .seen(down, at, over):
            switch state {
            case .free where !over:
                return []
            case .free(var ups) where !down:
                ups.append(at)
                state = .free(ups: ups)
                return []
            case .pressed(var c, let prevAt) where !down:
                c.append(.up(at))
                state = .pressed(clicks: c, at: prevAt)
                return []
            case .releasing(var c, let since, let prevAt) where !down:
                c.append(.up(at))
                state = .releasing(clicks: c, since: since, at: prevAt)
                return []
            case .rebound(var c, let prevAt) where !down:
                c.append(.up(at))
                state = .rebound(clicks: c, at: prevAt)
                return []
            default:
                let ends = lostBefore
                var list = clicks
                list.append(OverlayHoldClick(down: true, at: at, ends: ends))
                state = .pressed(clicks: list, at: at)
                return []
            }

        case let .dispatched(down):
            let popped: OverlayHoldClick?
            switch state {
            case .free(var ups) where !down && !ups.isEmpty:
                popped = .up(ups.removeFirst())
                state = .free(ups: ups)
            case .pressed(var c, let at) where c.first?.down == down:
                popped = c.removeFirst()
                state = .pressed(clicks: c, at: at)
            case .releasing(var c, let since, let at) where c.first?.down == down:
                popped = c.removeFirst()
                state = .releasing(clicks: c, since: since, at: at)
            case .rebound(var c, let at) where c.first?.down == down:
                popped = c.removeFirst()
                state = .rebound(clicks: c, at: at)
            default:
                popped = nil
            }
            guard let click = popped else { return [] }
            var effects: [OverlayHoldEffect] = []
            if let ends = click.ends {
                effects.append(.releaseLost(ends))
            }
            effects.append(.deliver(click.at))
            return effects

        case .positioning:
            var ends: Vec2? = nil
            switch state {
            case .free:
                break
            case .pressed(var c, let at):
                if !c.isEmpty {
                    ends = c[0].ends
                    c[0].ends = nil
                    state = .pressed(clicks: c, at: at)
                }
            case .releasing(var c, let since, let at):
                if !c.isEmpty {
                    ends = c[0].ends
                    c[0].ends = nil
                    state = .releasing(clicks: c, since: since, at: at)
                }
            case .rebound(var c, let at):
                if !c.isEmpty {
                    ends = c[0].ends
                    c[0].ends = nil
                    state = .rebound(clicks: c, at: at)
                }
            }
            return ends.map { [.releaseLost($0)] } ?? []

        case .released:
            if !hasQueuedDown {
                let ups = clicks.map(\.at)
                state = .free(ups: ups)
            }
            return []

        case let .sampled(buttonDown, now, at):
            return stepSampled(buttonDown: buttonDown, now: now, point: at)

        case let .viewLost(last):
            let lost = lostPoint ?? last
            state = .free(ups: [])
            return lost.map { [.releaseLost($0)] } ?? []

        case .stopped:
            state = .free(ups: [])
            return []
        }
    }

    private mutating func stepSampled(buttonDown: Bool, now: Double, point: Vec2) -> [OverlayHoldEffect] {
        let due = deadline
        switch state {
        case .free:
            return []
        case let .pressed(c, _) where buttonDown:
            state = .pressed(clicks: c, at: point)
            return []
        case .rebound where buttonDown:
            return []
        case let .pressed(c, _):
            state = .releasing(clicks: c, since: now, at: point)
            return []
        case let .rebound(c, at):
            state = .releasing(clicks: c, since: now, at: at)
            return []
        case let .releasing(c, _, at) where buttonDown:
            state = .rebound(clicks: c, at: at)
            return []
        case .releasing:
            if let due, now < due {
                return []
            }
            let lost = lostPoint
            state = .free(ups: [])
            return lost.map { [.releaseLost($0)] } ?? []
        }
    }
}

/// Overlay pointer capture state pairing `OverlayInput` hit regions with `OverlayHold` (`platform/macos/pointer.rs`).
public final class OverlayPointerState {
    public var input: OverlayInput
    public var interactive: Bool
    public var regions: [MotionRect]
    public var followPointer: Bool
    public private(set) var hold = OverlayHold()
    public private(set) var matched: Bool = false
    public private(set) var last: Vec2? = nil
    public private(set) var inside: Bool = false
    public private(set) var displayId: UInt32? = nil
    public private(set) var pending: Vec2? = nil
    public private(set) var recoveredRelease: Vec2? = nil
    public private(set) var cursor: Cursor?
    public private(set) var pollAt: Double?

    public init(input: OverlayInput = .legacy, interactive: Bool = true, regions: [MotionRect] = [], followPointer: Bool = false) {
        self.input = input
        self.interactive = interactive
        self.regions = regions
        self.followPointer = followPointer
    }

    public var resolvedInput: OverlayInput {
        input.resolved(interactive: interactive)
    }

    public var isCaptured: Bool {
        hold.isCaptured
    }

    public var isWanted: Bool {
        resolvedInput != .none || followPointer || isCaptured || cursor != nil
    }

    /// Whether a `.regions` overlay actually needs active pointer polling (`#1507`):
    /// empty hit regions with no active capture or pointer-follow need no polling.
    /// Event monitors cover motion without installing a perpetual timer.
    /// Region hit testing alone needs periodic sampling of the pointer.
    public var needsMonitors: Bool {
        followPointer || resolvedInput == .regions || isCaptured || cursor != nil
    }

    public var needsPoll: Bool {
        resolvedInput == .regions && (!regions.isEmpty || isCaptured || cursor != nil)
    }

    public func syncPoll(visible: Bool, now: Double) {
        if visible && needsPoll {
            if pollAt == nil { pollAt = now }
        } else {
            pollAt = nil
        }
    }

    public func pollDue(_ now: Double) -> Bool { pollAt.map { $0 <= now } ?? false }

    public func rearmPoll(now: Double) {
        pollAt = needsPoll ? now + 1.0 / 120.0 : nil
    }

    public func pollDeadline(occluded: Bool) -> Double? {
        deadline(poll: pollAt, occluded: occluded)
    }

    @discardableResult
    public func setRegions(_ value: [MotionRect], visible: Bool, now: Double) -> Bool {
        guard value != regions else { return false }
        regions = value
        syncPoll(visible: visible, now: now)
        return true
    }

    /// Return the cursor to apply. Release ownership with the arrow exactly
    /// once when leaving a hit region, then leave the next window alone.
    @discardableResult
    public func setCursor(_ next: Cursor?) -> Cursor? {
        let hadCursor = cursor != nil
        cursor = next
        if let next { return next }
        return hadCursor ? .default : nil
    }

    public func reapplyCursor(at point: Vec2, inside: Bool) -> Cursor? {
        guard let cursor else { return nil }
        return inside && hit(point) ? cursor : setCursor(nil)
    }

    func cursorForPointer(_ want: Cursor, at point: Vec2, inside: Bool, shown: Bool,
                          injected: Bool) -> Cursor? {
        guard shown else { return setCursor(nil) }
        guard !injected else { return nil }
        return setCursor(inside && resolvedInput != .none && hit(point) ? want : nil)
    }

    public var wantsPointerPolling: Bool {
        switch resolvedInput {
        case .none, .legacy:
            return followPointer || isCaptured
        case .all:
            return true
        case .regions:
            return !regions.isEmpty || followPointer || isCaptured || inside
        }
    }

    public var deadline: Double? {
        hold.deadline
    }

    public func deadline(poll: Double?, occluded: Bool) -> Double? {
        let activePoll = occluded ? nil : poll
        switch (activePoll, hold.deadline) {
        case let (a?, b?):
            return min(a, b)
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        case (nil, nil):
            return nil
        }
    }

    public func over(_ point: Vec2) -> Bool {
        switch resolvedInput {
        case .all:
            return true
        case .regions:
            return regions.contains { rect in
                point.x >= rect.x &&
                    point.y >= rect.y &&
                    point.x < rect.x + rect.width &&
                    point.y < rect.y + rect.height
            }
        case .none, .legacy:
            return false
        }
    }

    public func hit(_ point: Vec2) -> Bool {
        isCaptured || over(point)
    }

    @discardableResult
    public func apply(_ event: OverlayHoldEvent) -> Vec2? {
        var delivered: Vec2? = nil
        for effect in hold.step(event) {
            switch effect {
            case let .deliver(pt):
                delivered = pt
            case let .releaseLost(pt):
                if recoveredRelease == nil {
                    recoveredRelease = pt
                }
            }
        }
        return delivered
    }

    public func observeRelease(buttons: UInt, now: Double, at point: Vec2) {
        _ = apply(.sampled(buttonDown: (buttons & 1) != 0, now: now, at: point))
    }

    public func takeRecoveredRelease() -> Vec2? {
        let lost = recoveredRelease
        recoveredRelease = nil
        return lost
    }

    public func recordClick(down: Bool, at point: Vec2) {
        _ = apply(.seen(down: down, at: point, over: over(point)))
    }

    public func takeEdge(down: Bool) -> (lostRelease: Vec2?, point: Vec2?) {
        let pt = apply(.dispatched(down: down))
        if down {
            matched = (pt != nil) && !hold.hasQueuedClicks
        }
        let lost = recoveredRelease
        recoveredRelease = nil
        return (lost, pt)
    }

    public func takeLostBeforePosition() -> Vec2? {
        _ = apply(.positioning)
        let lost = recoveredRelease
        recoveredRelease = nil
        return lost
    }

    public func takePosition() -> Vec2? {
        if hold.isAheadOfClicks { return nil }
        let p = pending
        pending = nil
        return p
    }

    @discardableResult
    public func sampleDisplay(_ id: UInt32?) -> Bool {
        guard let id, id != displayId else { return false }
        displayId = id
        return true
    }

    @discardableResult
    public func read(buttons: UInt, now: Double, at point: Vec2, inside: Bool, displayChanged: Bool = false) -> Bool {
        _ = apply(.sampled(buttonDown: (buttons & 1) != 0, now: now, at: point))
        let wasInside = self.inside
        self.inside = inside
        guard inside || wasInside || isCaptured || displayChanged, last != point else { return false }
        last = point
        pending = point
        return true
    }

    public func released() {
        _ = apply(.released)
    }

    public var isButtonUp: Bool {
        matched && hold.isButtonUp
    }

    public func viewLost() {
        _ = apply(.viewLost(last: last))
    }

    public func stopped() {
        _ = hold.step(.stopped)
        pollAt = nil
        cursor = nil
        displayId = nil
        pending = nil
        last = nil
        inside = false
        recoveredRelease = nil
        matched = false
    }
}

// MARK: - Overlay Content Sizing (`overlay/sizing.rs`, #2317, #2321, #2335)

extension ContentSizing {
    public var isFixed: Bool { self == .fixed }
    public var fitsWidth: Bool { self == .fit || self == .fitWidth }
    public var fitsHeight: Bool { self == .fit || self == .fitHeight }
    public var fitsAny: Bool { self != .fixed }
}

/// Configured content-sizing mode and optional logical-point bounds (`overlay/sizing.rs::SizingConfig`).
public struct OverlaySizingConfig: Equatable, Sendable {
    public var mode: ContentSizing
    public var minSize: (Float, Float)?
    public var maxSize: (Float, Float)?

    public init(
        mode: ContentSizing = .fixed,
        minSize: (Float, Float)? = nil,
        maxSize: (Float, Float)? = nil
    ) {
        self.mode = mode
        self.minSize = minSize
        self.maxSize = maxSize
    }

    public static func == (lhs: OverlaySizingConfig, rhs: OverlaySizingConfig) -> Bool {
        lhs.mode == rhs.mode &&
            lhs.minSize?.0 == rhs.minSize?.0 &&
            lhs.minSize?.1 == rhs.minSize?.1 &&
            lhs.maxSize?.0 == rhs.maxSize?.0 &&
            lhs.maxSize?.1 == rhs.maxSize?.1
    }
}

/// Pure content-sizing clamping, rounding, and Wayland async-configure helpers (`overlay/sizing.rs`).
public enum OverlaySizing {
    public static let defaultMaxPhysDim: UInt32 = 8192

    /// Rounds a logical-point dimension up to whole physical pixels at `scale`.
    public static func ceilLogicalToPixels(points: Float, scale: Float) -> Float {
        let s = (scale.isFinite && scale > 0) ? scale : 1.0
        let p = (points.isFinite && points > 0) ? points : 0.0
        return (p * s).rounded(.up) / s
    }

    /// Computes effective logical-point `(min, max)` bounds clamped to `workArea` and `maxPhysDim / scale`.
    public static func effectiveBounds(
        config: OverlaySizingConfig,
        workArea: (Float, Float)?,
        scale: Float,
        maxPhysDim: UInt32 = defaultMaxPhysDim
    ) -> ((Float, Float), (Float, Float)) {
        let s = (scale.isFinite && scale > 0) ? scale : 1.0
        let physMax = max(1.0, Float(max(1, maxPhysDim)) / s)
        func cap(_ limit: Float, _ opt: Float?) -> Float {
            if let v = opt, v.isFinite, v > 0 { return min(limit, v) }
            return limit
        }
        var maxW = cap(physMax, workArea?.0)
        var maxH = cap(physMax, workArea?.1)
        maxW = max(1.0, cap(maxW, config.maxSize?.0))
        maxH = max(1.0, cap(maxH, config.maxSize?.1))

        func cleanMin(_ opt: Float?, _ hi: Float) -> Float {
            if let v = opt, v.isFinite, v > 0 { return min(max(v, 1.0), hi) }
            return min(1.0, hi)
        }
        let minW = cleanMin(config.minSize?.0, maxW)
        let minH = cleanMin(config.minSize?.1, maxH)
        return ((minW, minH), (maxW, maxH))
    }

    /// Root `(min, max)` layout constraints for Taffy (`layout_limits`).
    public static func layoutLimits(
        config: OverlaySizingConfig,
        workArea: (Float, Float)?,
        scale: Float,
        maxPhysDim: UInt32 = defaultMaxPhysDim
    ) -> ((Float, Float)?, (Float, Float)?) {
        if config.mode.isFixed { return (nil, nil) }
        let (lo, hi) = effectiveBounds(config: config, workArea: workArea, scale: scale, maxPhysDim: maxPhysDim)
        return (lo, hi)
    }

    /// Resolves the final logical overlay size `(width, height)` (`resolve_content_size`).
    public static func resolveContentSize(
        config: OverlaySizingConfig,
        placement: OverlayPlacement?,
        fixedSize: (Float, Float),
        measured: (Float, Float),
        workArea: (Float, Float)?,
        scale: Float,
        maxPhysDim: UInt32 = defaultMaxPhysDim
    ) -> (Float, Float) {
        if case .fullDisplay = placement {
            let full = workArea ?? fixedSize
            return (max(1.0, full.0), max(1.0, full.1))
        }
        let base: (Float, Float)
        if case let .rect(rect) = placement {
            base = (max(1.0, rect.width), max(1.0, rect.height))
        } else {
            base = (max(1.0, fixedSize.0), max(1.0, fixedSize.1))
        }
        if config.mode.isFixed {
            return base
        }
        let (lo, hi) = effectiveBounds(config: config, workArea: workArea, scale: scale, maxPhysDim: maxPhysDim)
        func fitAxis(_ v: Float, _ minVal: Float, _ maxVal: Float) -> Float {
            min(max(ceilLogicalToPixels(points: v, scale: scale), minVal), maxVal)
        }
        let w = config.mode.fitsWidth ? fitAxis(measured.0, lo.0, hi.0) : base.0
        let h = config.mode.fitsHeight ? fitAxis(measured.1, lo.1, hi.1) : base.1
        return (max(1.0, w), max(1.0, h))
    }

    /// Whether `next` differs materially from `current` at backing `scale` (`size_changed`).
    public static func sizeChanged(
        current: (Float, Float),
        next: (Float, Float),
        scale: Float
    ) -> Bool {
        let s = (scale.isFinite && scale > 0) ? scale : 1.0
        func pixel(_ coordinate: Float) -> Int64 {
            // The product can overflow even when both operands are finite.
            let rounded = (coordinate * s).rounded()
            if rounded.isNaN { return 0 }
            if rounded >= Float(Int64.max) { return .max }
            if rounded <= Float(Int64.min) { return .min }
            return Int64(rounded)
        }
        let curPx = (pixel(current.0), pixel(current.1))
        let nxtPx = (pixel(next.0), pixel(next.1))
        return curPx != nxtPx || abs(current.0 - next.0) > 1e-3 || abs(current.1 - next.1) > 1e-3
    }

    /// Local rect preserving `(x, y)` on `OverlayPlacement.rect` while substituting fitted axes (`local_rect_for`).
    public static func localRectFor(
        at: OverlayGeometry.Placement,
        placement: OverlayPlacement?,
        area: Vec2,
        sizing: ContentSizing
    ) -> [Float] {
        if case let .rect(rect) = placement {
            let w = sizing.fitsWidth ? max(1.0, at.size.x) : max(1.0, rect.width)
            let h = sizing.fitsHeight ? max(1.0, at.size.y) : max(1.0, rect.height)
            return [rect.x, rect.y, w, h]
        }
        return OverlayGeometry.localRect(at: at, placement: placement, area: area)
    }

    /// Selects the physical pixel bounds capping fitted axes (`target_area_px`).
    public static func targetAreaPx(
        placement: OverlayPlacement?,
        displaySize: (UInt32, UInt32),
        workAreaSize: (UInt32, UInt32)?
    ) -> (UInt32, UInt32) {
        targetAreaPx(placement: placement, displaySize: displaySize, workAreaSize: workAreaSize, policy: .clamp)
    }

    /// Use the same bounds for content fitting and placement, including
    /// the Windows taskbar for an overflowing cursor indicator.
    public static func targetAreaPx(
        placement: OverlayPlacement?,
        displaySize: (UInt32, UInt32),
        workAreaSize: (UInt32, UInt32)?,
        policy: PointerEdgePolicy
    ) -> (UInt32, UInt32) {
        if policy == .allowOverflow, placement?.pointerOffset != nil { return displaySize }
        switch placement {
        case .fullDisplay, .rect:
            return displaySize
        case .edge, .edgeAligned, .atPointer, .followPointer, nil:
            return workAreaSize ?? displaySize
        }
    }
}

/// Wayland layer-shell asynchronous content-driven resize state machine (`overlay/sizing.rs::WaylandResize`).
public enum WaylandOverlayResize: Equatable, Sendable {
    case ready
    case pendingConfigure(width: UInt32, height: UInt32)

    public enum Event: Equatable, Sendable {
        case requestResize(width: UInt32, height: UInt32)
        case configured(width: UInt32, height: UInt32)
        case reset
    }

    public enum Effect: Equatable, Sendable {
        case commitAndHold(width: UInt32, height: UInt32)
        case applyConfigured(width: UInt32, height: UInt32)
    }

    public var isPending: Bool {
        if case .pendingConfigure = self { return true }
        return false
    }

    @discardableResult
    public mutating func step(_ event: Event) -> [Effect] {
        switch (self, event) {
        case (_, .reset):
            self = .ready
            return []
        case (.ready, .requestResize(let w, let h)):
            let cw = max(1, w), ch = max(1, h)
            self = .pendingConfigure(width: cw, height: ch)
            return [.commitAndHold(width: cw, height: ch)]
        case (.pendingConfigure(let curW, let curH), .requestResize(let w, let h)):
            let cw = max(1, w), ch = max(1, h)
            if cw == curW && ch == curH { return [] }
            self = .pendingConfigure(width: cw, height: ch)
            return [.commitAndHold(width: cw, height: ch)]
        case (.pendingConfigure(let tw, let th), .configured(let w, let h)):
            // A `configure(0, 0)` axis means "client decides": resolve it to the pending target
            // so the swapchain rescales to what was asked for (`c4b6020e0`).
            self = .ready
            return [.applyConfigured(width: w == 0 ? tw : w, height: h == 0 ? th : h)]
        case (.ready, .configured(let w, let h)):
            self = .ready
            return [.applyConfigured(width: w, height: h)]
        }
    }
}

// MARK: - Overlay afterHidden State Machine (`overlay/after_hidden.rs`, #2508)

public enum OverlayAfterHiddenPhase: Equatable, Sendable {
    case idle
    case waitingForHide
    case waitingSync
    case waitingNextTurn
    case readyToRun
}

public enum OverlayAfterHiddenEvent: Equatable, Sendable {
    case queued(hidden: Bool, usesSync: Bool)
    case shown
    case hidden(usesSync: Bool, surfaceDestroyed: Bool)
    case newTurn
    case syncAnswered
    case syncFailed
    case aboutToWaitHidden
    case cancel
}

public enum OverlayAfterHiddenEffect: Equatable, Sendable {
    case startSync
    case cancelSync
    case wake
    case runCallbacks
    case dropCallbacks
}

/// Pure transition function for `OverlayHandle.afterHidden` (`overlay/after_hidden.rs::step`, `#2508`).
@discardableResult
public func stepOverlayAfterHidden(
    phase: inout OverlayAfterHiddenPhase,
    event: OverlayAfterHiddenEvent
) -> [OverlayAfterHiddenEffect] {
    switch (phase, event) {
    case (.idle, .queued(hidden: false, usesSync: _)),
         (.waitingForHide, .queued(hidden: false, usesSync: _)):
        phase = .waitingForHide
        return []
    case (.idle, .queued(hidden: true, usesSync: true)),
         (.waitingForHide, .queued(hidden: true, usesSync: true)):
        phase = .waitingSync
        return [.startSync]
    case (.idle, .queued(hidden: true, usesSync: false)),
         (.waitingForHide, .queued(hidden: true, usesSync: false)):
        phase = .waitingNextTurn
        return [.wake]
    case (.waitingSync, .queued(hidden: true, usesSync: _)):
        return []
    case (.waitingSync, .queued(hidden: false, usesSync: _)):
        phase = .waitingForHide
        return [.cancelSync]
    case (.waitingNextTurn, .queued(hidden: true, usesSync: _)),
         (.readyToRun, .queued(hidden: true, usesSync: _)):
        return []
    case (.waitingNextTurn, .queued(hidden: false, usesSync: _)),
         (.readyToRun, .queued(hidden: false, usesSync: _)):
        phase = .waitingForHide
        return []

    case (.idle, .shown):
        return []
    case (.waitingSync, .shown):
        phase = .waitingForHide
        return [.cancelSync]
    case (.waitingForHide, .shown), (.waitingNextTurn, .shown), (.readyToRun, .shown):
        phase = .waitingForHide
        return []

    case (.idle, .hidden):
        return []
    case (.waitingForHide, .hidden(usesSync: true, surfaceDestroyed: _)):
        phase = .waitingSync
        return [.startSync]
    case (.waitingForHide, .hidden(usesSync: false, surfaceDestroyed: _)):
        phase = .waitingNextTurn
        return [.wake]
    case (.waitingSync, .hidden(usesSync: true, surfaceDestroyed: true)):
        return [.startSync]
    case (.waitingSync, .hidden(usesSync: true, surfaceDestroyed: false)):
        return []
    case (.waitingSync, .hidden(usesSync: false, surfaceDestroyed: _)):
        phase = .waitingNextTurn
        return [.cancelSync, .wake]
    case (.waitingNextTurn, .hidden(usesSync: true, surfaceDestroyed: _)),
         (.readyToRun, .hidden(usesSync: true, surfaceDestroyed: _)):
        phase = .waitingSync
        return [.startSync]
    case (.waitingNextTurn, .hidden(usesSync: false, surfaceDestroyed: _)):
        return []
    case (.readyToRun, .hidden(usesSync: false, surfaceDestroyed: _)):
        phase = .waitingNextTurn
        return [.wake]

    case (.waitingNextTurn, .newTurn):
        phase = .readyToRun
        return []
    case (_, .newTurn):
        return []

    case (.waitingSync, .syncAnswered):
        phase = .idle
        return [.runCallbacks]
    case (_, .syncAnswered):
        return []

    case (.waitingSync, .syncFailed):
        phase = .idle
        return [.cancelSync, .dropCallbacks]
    case (_, .syncFailed):
        return []

    case (.readyToRun, .aboutToWaitHidden):
        phase = .idle
        return [.runCallbacks]
    case (_, .aboutToWaitHidden):
        return []

    case (.idle, .cancel):
        return []
    case (.waitingSync, .cancel):
        phase = .idle
        return [.cancelSync, .dropCallbacks]
    case (.waitingForHide, .cancel), (.waitingNextTurn, .cancel), (.readyToRun, .cancel):
        phase = .idle
        return [.dropCallbacks]
    }
}

// MARK: - Overlay Pointer Injection & Ownership (`overlay/pointer_inject.rs`, #2325, #2332)

/// Cross-thread pointer event injected via `OverlayHandle.sendPointer` (`rune::PointerInput`).
public enum OverlayPointerInput: Equatable, Sendable {
    case move(x: Float, y: Float, mods: Mods = .none)
    case down(x: Float, y: Float, button: PointerButton = .primary, mods: Mods = .none)
    case up(x: Float, y: Float, button: PointerButton = .primary, mods: Mods = .none)
    case wheel(x: Float, y: Float, deltaX: Float, deltaY: Float, mods: Mods = .none)
    case phasedWheel(x: Float, y: Float, delta: WheelDelta, mods: Mods, phase: GesturePhase)
    case leave
    case cancel

    public var isFinite: Bool {
        switch self {
        case .move(let x, let y, _), .down(let x, let y, _, _), .up(let x, let y, _, _):
            return x.isFinite && y.isFinite
        case .wheel(let x, let y, let dx, let dy, _):
            return x.isFinite && y.isFinite && dx.isFinite && dy.isFinite
        case .phasedWheel(let x, let y, let delta, _, _):
            switch delta {
            case .points(let dx, let dy), .lines(let dx, let dy):
                return x.isFinite && y.isFinite && dx.isFinite && dy.isFinite
            }
        case .leave, .cancel:
            return true
        }
    }
}

/// Bounded 128-entry ring buffer coalescing consecutive moves and preserving down/up pairs on overflow.
public struct OverlayPointerQueue: Sendable {
    public static let maxQueued: Int = 128

    private var items: [OverlayPointerInput] = []

    public init() {
        items.reserveCapacity(Self.maxQueued)
    }

    public var count: Int { items.count }
    public var isEmpty: Bool { items.isEmpty }

    /// Queues `event` if finite. Returns `true` when transitioning from empty to non-empty.
    @discardableResult
    public mutating func push(_ event: OverlayPointerInput) -> Bool {
        guard event.isFinite else { return false }
        let wasEmpty = items.isEmpty
        if case .move = event, let last = items.last, case .move = last {
            items[items.count - 1] = event
            return false
        }
        if items.count >= Self.maxQueued {
            if let oldestMove = items.firstIndex(where: { if case .move = $0 { return true }; return false }) {
                items.remove(at: oldestMove)
            } else {
                items.removeFirst()
            }
        }
        items.append(event)
        return wasEmpty
    }

    /// Swap with an empty scratch buffer so the producer can enqueue a
    /// second batch while the first is being delivered.
    mutating func drain(into scratch: inout [OverlayPointerInput]) {
        precondition(scratch.isEmpty)
        swap(&items, &scratch)
    }

    public mutating func drain() -> [OverlayPointerInput] {
        guard !items.isEmpty else { return [] }
        let out = items
        items.removeAll(keepingCapacity: true)
        return out
    }

    public mutating func clear() {
        items.removeAll(keepingCapacity: true)
    }
}

public enum OverlayInputSource: Equatable, Sendable {
    case native
    case injected
}

public enum OverlayOwnershipEvent: Equatable, Sendable {
    case move(OverlayInputSource)
    case down(source: OverlayInputSource, button: PointerButton)
    case up(source: OverlayInputSource, button: PointerButton)
    case wheel(OverlayInputSource)
    case leave(OverlayInputSource)
    case cancel(OverlayInputSource)
    case reset
}

public enum OverlayOwnershipEffect: Equatable, Sendable {
    case dispatch
    case cancelCapture
}

/// Interleaving ownership between native OS pointer input and `OverlayHandle.sendPointer` (`PointerOwnership`).
public enum OverlayPointerOwnership: Equatable, Sendable {
    case idle
    case hovering(OverlayInputSource)
    case captured(owner: OverlayInputSource, buttons: UInt8)

    public static func buttonMask(_ button: PointerButton) -> UInt8 {
        switch button {
        case .primary: return 1 << 0
        case .secondary: return 1 << 1
        case .middle: return 1 << 2
        case .back: return 1 << 3
        case .forward: return 1 << 4
        case .other: return 1 << 5
        }
    }

    public var isInjected: Bool {
        switch self {
        case .hovering(.injected), .captured(owner: .injected, buttons: _): return true
        default: return false
        }
    }

    public var capturedByInjected: Bool {
        if case .captured(owner: .injected, buttons: _) = self { return true }
        return false
    }

    @discardableResult
    public mutating func step(_ event: OverlayOwnershipEvent) -> [OverlayOwnershipEffect] {
        switch (self, event) {
        case (_, .reset):
            self = .idle
            return []
        case (.idle, .move(let s)), (.hovering, .move(let s)),
             (.idle, .wheel(let s)), (.hovering, .wheel(let s)):
            self = .hovering(s)
            return [.dispatch]
        case (.captured(let owner, _), .move(let s)) where owner == s,
             (.captured(let owner, _), .wheel(let s)) where owner == s:
            return [.dispatch]
        case (.captured, .move), (.captured, .wheel):
            return []
        case (.idle, .down(let s, let btn)), (.hovering, .down(let s, let btn)):
            self = .captured(owner: s, buttons: Self.buttonMask(btn))
            return [.dispatch]
        case (.captured(let owner, let buttons), .down(let s, let btn)) where owner == s:
            self = .captured(owner: owner, buttons: buttons | Self.buttonMask(btn))
            return [.dispatch]
        case (.captured, .down):
            return []
        case (.captured(let owner, let buttons), .up(let s, let btn)) where owner == s:
            let remaining = buttons & ~Self.buttonMask(btn)
            self = remaining == 0 ? .hovering(s) : .captured(owner: owner, buttons: remaining)
            return [.dispatch]
        case (.captured, .up):
            return []
        case (.idle, .up(let s, _)), (.hovering, .up(let s, _)):
            self = .hovering(s)
            return [.dispatch]
        case (.idle, .leave):
            return [.dispatch]
        case (.hovering(let owner), .leave(let s)) where owner == s:
            self = .idle
            return [.dispatch]
        case (.hovering, .leave):
            return []
        case (.captured(let owner, _), .leave(let s)) where owner == s:
            return [.dispatch]
        case (.captured, .leave):
            return []
        case (.idle, .cancel):
            return [.cancelCapture]
        case (.hovering(let owner), .cancel(let s)) where owner == s,
             (.captured(let owner, _), .cancel(let s)) where owner == s:
            self = .idle
            return [.cancelCapture]
        case (.hovering, .cancel), (.captured, .cancel):
            return []
        }
    }
}

/// Converts physical desktop screen pixels into overlay-local logical points (`overlay/pointer_inject.rs::screen_to_local`, `#2332`).
public func overlayScreenToLocal(
    transform: ((Int32, Int32), Float)?,
    screenPx: (Int32, Int32)
) -> (Float, Float)? {
    guard let (origin, scale) = transform, scale.isFinite, scale > 0 else { return nil }
    let dx = (Double(screenPx.0) - Double(origin.0)) / Double(scale)
    let dy = (Double(screenPx.1) - Double(origin.1)) / Double(scale)
    let x = Float(dx)
    let y = Float(dy)
    return (x.isFinite && y.isFinite) ? (x, y) : nil
}
