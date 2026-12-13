import Foundation
import Rune
import RuneMotion

// MARK: - ScrollBar Constants (`rune_kit::scroll_bar`)

public enum ScrollBarMetrics {
    public static let thumbWidth: Float = 6.0
    public static let thumbHoverWidth: Float = 10.0
    public static let inset: Float = 2.0
    public static let stripWidth: Float = 14.0
    public static let hoverStripWidth: Float = 20.0
    public static let minThumbLength: Float = 24.0
    public static let fadeDelay: Double = 0.75
    public static let pageDelay: Double = 0.3
    public static let pageInterval: Double = 0.06
    public static let enterSpring = Spring(duration: 0.14, bounce: 0.0)
    public static let leaveSpring = Spring(duration: 0.28, bounce: 0.0)
    public static let widenSpring = Spring(duration: 0.12, bounce: 0.0)
    public static let enterAnim = Anim<Float>(curve: .spring(enterSpring))
    public static let leaveAnim = Anim<Float>(curve: .spring(leaveSpring))
    /// CSS `transition: opacity 200ms ease` with merge retargeting and zero initial velocity (`scroll_bar/style.rs::CSS_FADE`).
    public static let cssFadeAnim = Anim<Float>(
        curve: .tween(duration: 0.2, easing: .ease),
        blend: .merge,
        velocityRule: .zero
    )
    public static let keptLimit: Int = 256
}

// MARK: - Style & Configuration (`KitScrollBarStyle`)

/// Whether a scroll bar follows the system preference, stays an overlay, or stays always shown
/// while content overflows (`scroll_bar/style.rs::ShowMode`).
public enum ScrollBarShowMode: Sendable, Equatable {
    /// Follow `Rune.systemScrollBars()` and `Rune.systemScrollerOverlay()`.
    case system
    /// Overlaid and faded at rest regardless of system preference.
    case overlay
    /// Always shown whenever content overflows, regardless of system preference.
    case always
}

/// Visual and behavioral configuration for a RuneKit scrollbar (`rune_kit::scroll_bar::ScrollBarStyle`).
/// Named `KitScrollBarStyle` to avoid colliding with `Rune.ScrollBarStyle` (the OS preference enum).
public struct KitScrollBarStyle: Sendable, Equatable {
    public var key: String = "scroll-bar"
    public var thumbKey: String = "thumb"
    public var horizontal: Bool = false
    public var inside: Bool = false
    public var overlay: Bool = false
    public var showMode: ScrollBarShowMode = .system
    public var gutter: Bool = false
    public var areaReveals: Bool = false
    public var scrollOnly: Bool = false
    public var thumbOnly: Bool = false
    public var border: Float = 0.0
    public var hoverTarget: String? = nil
    public var targeted: Bool = false
    public var trackStartInset: Float = ScrollBarMetrics.inset
    public var trackEndInset: Float = ScrollBarMetrics.inset
    public var topOffset: Float = 0.0
    public var endOffset: Float = 0.0
    public var edgeInset: Float = ScrollBarMetrics.inset
    public var stripWidth: Float = ScrollBarMetrics.stripWidth
    public var hoverStripWidth: Float = ScrollBarMetrics.hoverStripWidth
    public var width: Float = ScrollBarMetrics.thumbWidth
    public var hoverWidth: Float = ScrollBarMetrics.thumbHoverWidth
    public var minThumb: Float = ScrollBarMetrics.minThumbLength
    public var holdDuration: Double = ScrollBarMetrics.fadeDelay
    public var enterSpring: Spring = ScrollBarMetrics.enterSpring
    public var leaveSpring: Spring = ScrollBarMetrics.leaveSpring
    public var enterAnim: Anim<Float> = ScrollBarMetrics.enterAnim
    public var leaveAnim: Anim<Float> = ScrollBarMetrics.leaveAnim
    public var tintSpring: Spring = ScrollBarMetrics.widenSpring
    public var thumbColor: Color
    public var thumbHoverColor: Color
    public var thumbPressColor: Color?
    public var trackColor: Color? = nil
    public var trackHoverColor: Color? = nil
    public var trackBorderColor: Color? = nil
    /// Explicit strip-edge width. A color alone retains Swift's original
    /// 1-point all-sides outline from track(_:border:).
    public private(set) var trackBorderWidth: Float?
    public var trackRadius: Float = 999
    public var thumbRadius: Float = 999
    public var devicePixels: Bool = false
    public var scale: Float = 1.0
    public var webkitParts: Bool = false
    public var alwaysVisible: Bool = false
    /// Length along the scroll axis of the arrow button at each end of the strip, or 0 for none
    /// (`Track::arrow`, upstream 5aeff50b6).
    public var arrow: Float = 0.0
    /// Centres the thumb across the strip instead of pinning it `edgeInset` points from the outer
    /// side (`Track::centered`).
    public var centered: Bool = false
    /// Uses Shift+click as the track-jump modifier on every platform (on Windows, Shift+click
    /// always jumps regardless of this flag) (`Track::shift_jumps`).
    public var shiftJumps: Bool = false
    /// Colours for end arrow buttons when the style draws them (`ScrollBarStyle::arrows`).
    public var arrows: ScrollBarArrowColors? = nil
    /// Uniform row pitch in points for quarter-row drag and page steering, or 0 for none
    /// (`Track::row_pitch`, upstream b4356d3d7). Set through `rowPitch(_:)`.
    public var rowPitch: Float = 0.0

    public init(
        thumbColor: Color,
        thumbHoverColor: Color,
        trackColor: Color? = nil,
        trackBorderColor: Color? = nil
    ) {
        self.thumbColor = thumbColor
        self.thumbHoverColor = thumbHoverColor
        self.trackColor = trackColor
        self.trackBorderColor = trackBorderColor
    }

    public static func neutral(dark: Bool) -> KitScrollBarStyle {
        fromKit(Kit.neutral(dark: dark))
    }

    public static func fromKit(_ kit: Kit) -> KitScrollBarStyle {
        var s = KitScrollBarStyle(
            thumbColor: kit.c.borderBase,
            thumbHoverColor: kit.c.borderStrong,
            trackColor: nil
        )
        s.width = ScrollBarMetrics.thumbWidth
        s.hoverWidth = ScrollBarMetrics.thumbHoverWidth
        s.stripWidth = ScrollBarMetrics.stripWidth
        s.hoverStripWidth = ScrollBarMetrics.hoverStripWidth
        s.minThumb = ScrollBarMetrics.minThumbLength
        s.edgeInset = ScrollBarMetrics.inset
        s.holdDuration = ScrollBarMetrics.fadeDelay
        s.showMode = .system
        s.enterAnim = ScrollBarMetrics.enterAnim
        s.leaveAnim = ScrollBarMetrics.leaveAnim
        return s
    }

    /// Preset tuned for `@opencode/ui` ScrollView (`SCROLL_VIEW_TRACK`).
    public static func scrollView(_ kit: Kit) -> KitScrollBarStyle {
        scrollView(thumb: kit.c.borderMuted, thumbHover: kit.c.borderStrong)
    }

    static func tableOverlay(thumb: Color, thumbHover: Color) -> Self {
        var style = scrollView(thumb: thumb, thumbHover: thumbHover)
        style.stripWidth = 8
        style.edgeInset = 2
        style.trackStartInset = 4
        style.trackEndInset = 4
        style.minThumb = 24
        return style
    }

    private static func scrollView(thumb: Color, thumbHover: Color) -> Self {
        var s = KitScrollBarStyle(thumbColor: thumb, thumbHoverColor: thumbHover)
        s.stripWidth = 12.0
        s.edgeInset = 4.0
        s.trackStartInset = 8.0
        s.trackEndInset = 8.0
        s.minThumb = 32.0
        s.width = 4.0
        s.hoverWidth = 4.0
        s.overlay = true
        s.showMode = .overlay
        s.inside = true
        s.areaReveals = true
        s.thumbOnly = true
        s.holdDuration = 0.8
        s.enterSpring = Spring(duration: 0.2, bounce: 0.0)
        s.leaveSpring = Spring(duration: 0.2, bounce: 0.0)
        s.enterAnim = ScrollBarMetrics.cssFadeAnim
        s.leaveAnim = ScrollBarMetrics.cssFadeAnim
        s.tintSpring = Spring(duration: 0.15, bounce: 0.0)
        return s
    }

    /// Native `@opencode/ui` `scrollbar.css` preset (`NATIVE_TRACK`).
    public static func native(thumb: Color, thumbHover: Color) -> KitScrollBarStyle {
        var s = KitScrollBarStyle(thumbColor: thumb, thumbHoverColor: thumbHover)
        s.stripWidth = 8.0
        s.edgeInset = 2.0
        s.trackStartInset = 4.0
        s.trackEndInset = 4.0
        s.minThumb = 32.0
        s.border = 2.0
        s.width = 4.0
        s.hoverWidth = 4.0
        s.overlay = true
        s.showMode = .overlay
        s.gutter = true
        s.areaReveals = true
        s.holdDuration = 0.0
        s.enterSpring = .none
        s.leaveSpring = .none
        s.enterAnim = .instant
        s.leaveAnim = .instant
        s.tintSpring = .none
        return s
    }

    /// Native `@opencode/ui` `scrollbar.css` preset derived from `Kit` tokens (`NATIVE_TRACK`).
    public static func native(_ kit: Kit) -> KitScrollBarStyle {
        native(thumb: kit.c.borderMuted, thumbHover: kit.c.borderStrong)
    }

    /// Compact scrollbar preset for menus, popups, and lists (`MENU_SCROLL_TRACK`).
    public static func menuScroll(thumb: Color, thumbHover: Color) -> KitScrollBarStyle {
        var s = KitScrollBarStyle(thumbColor: thumb, thumbHoverColor: thumbHover)
        s.stripWidth = 8.0
        s.edgeInset = 2.0
        s.trackStartInset = 4.0
        s.trackEndInset = 4.0
        s.minThumb = 24.0
        s.width = 4.0
        s.hoverWidth = 4.0
        s.overlay = true
        s.showMode = .overlay
        s.inside = true
        s.areaReveals = true
        s.scrollOnly = true
        s.thumbOnly = true
        s.holdDuration = 0.8
        s.enterSpring = Spring(duration: 0.2, bounce: 0.0)
        s.leaveSpring = Spring(duration: 0.2, bounce: 0.0)
        s.enterAnim = ScrollBarMetrics.cssFadeAnim
        s.leaveAnim = ScrollBarMetrics.cssFadeAnim
        s.tintSpring = .none
        return s
    }

    /// Compact scrollbar preset derived from `Kit` tokens (`MENU_SCROLL_TRACK`).
    public static func menuScroll(_ kit: Kit) -> KitScrollBarStyle {
        menuScroll(thumb: kit.c.borderMuted, thumbHover: kit.c.borderStrong)
    }

    /// Whether this style is targeted by an external `El.scrollBarHover(...)` ancestor.
    public var isTargeted: Bool {
        targeted || hoverTarget != nil
    }

    /// Resolves whether this scrollbar should behave as an overlay bar under the active system settings.
    public func resolvedOverlay(
        systemBars: ScrollBars = Rune.systemScrollBars(),
        systemOverlay: Bool = Rune.systemScrollerOverlay()
    ) -> Bool {
        if alwaysVisible {
            return false
        }
        switch showMode {
        case .always:
            return false
        case .overlay:
            return true
        case .system:
            return overlay || systemBars.isOverlay(scrollerOverlay: systemOverlay)
        }
    }

    /// Subtracts the clear border around Chromium-style pills (`Track::pill`).
    public func pillExtent(start: Float, length: Float) -> (start: Float, length: Float) {
        (start + border, max(0, length - 2.0 * border))
    }

    public func key(_ value: String) -> Self {
        var copy = self; copy.key = value; return copy
    }

    public func thumbKey(_ value: String) -> Self {
        var copy = self; copy.thumbKey = value; return copy
    }

    public func horizontal(_ value: Bool = true) -> Self {
        var copy = self; copy.horizontal = value; return copy
    }

    public func inside(_ value: Bool = true) -> Self {
        var copy = self
        copy.inside = value
        if value { copy.gutter = false }
        return copy
    }

    /// Marks this scrollbar as revealed by an external `El.scrollBarHover(...)` target (`ScrollBarStyle::hover_target`).
    public func hoverTarget(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.targeted = enabled
        if !enabled { copy.hoverTarget = nil }
        return copy
    }

    public func hoverTarget(_ value: String?) -> Self {
        var copy = self
        copy.hoverTarget = value
        copy.targeted = (value != nil)
        return copy
    }

    /// Sets top and bottom/end track inset identically (legacy convenience).
    public func trackOffset(_ value: Float) -> Self {
        var copy = self
        copy.trackStartInset = max(0, value)
        copy.trackEndInset = max(0, value)
        return copy
    }

    /// Starts the track `top` points below the viewport's top and ends its strip `end` points in
    /// from the viewport's end edge (`ScrollBarStyle::track_offset(top, end)`).
    public func trackOffset(top: Float, end: Float) -> Self {
        var copy = self
        copy.topOffset = max(0.0, top)
        copy.endOffset = end
        return copy
    }

    /// Sets the track's gap from both ends of the viewport (`ScrollBarStyle::track_inset`).
    public func trackInset(_ inset: Float) -> Self {
        var copy = self
        let clamped = max(0.0, inset)
        copy.trackStartInset = clamped
        copy.trackEndInset = clamped
        return copy
    }

    public func trackInsets(start: Float, end: Float) -> Self {
        var copy = self
        copy.trackStartInset = max(0, start)
        copy.trackEndInset = max(0, end)
        return copy
    }

    public func strip(_ value: Float) -> Self {
        var copy = self; copy.stripWidth = max(1, value); return copy
    }

    /// Returns the resolved strip width (`ScrollBarStyle::strip()`).
    public func strip() -> Float {
        resolvedStripWidth
    }

    public func edgeInset(_ value: Float) -> Self {
        var copy = self; copy.edgeInset = max(0, value); return copy
    }

    public func thumb(_ color: Color) -> Self {
        var copy = self; copy.thumbColor = color; return copy
    }

    public func thumbHover(_ color: Color) -> Self {
        var copy = self; copy.thumbHoverColor = color; return copy
    }

    public func thumbPress(_ color: Color) -> Self {
        var copy = self
        copy.thumbPressColor = color
        return copy
    }

    public func track(_ color: Color?) -> Self {
        var copy = self
        copy.trackColor = color
        return copy
    }

    public func track(_ color: Color?, border: Color?) -> Self {
        var copy = self
        copy.trackColor = color
        copy.trackBorderColor = border
        copy.trackBorderWidth = nil
        return copy
    }

    /// Draw a border along the inner edge, without increasing strip width.
    public func trackBorder(_ width: Float, _ color: Color) -> Self {
        var copy = self
        let visible = width.isFinite && width > 0
        copy.trackBorderWidth = visible ? width : nil
        copy.trackBorderColor = visible ? color : nil
        return copy
    }

    fileprivate func applyTrackBorder<State>(_ track: El<State>) -> El<State> {
        guard let color = trackBorderColor else { return track }
        guard let width = trackBorderWidth else { return track.border(1, color) }
        if horizontal { return track.borderSides(top: width, color: color) }
        return track.borderSides(left: width, color: color)
    }

    /// Paints a trough fill while the pointer is over the strip or dragging (`ScrollBarStyle::track_hover`).
    public func trackHover(_ color: Color) -> Self {
        var copy = self
        copy.trackHoverColor = color
        return copy
    }

    public func width(_ value: Float) -> Self {
        var copy = self; copy.width = max(1, value); return copy
    }

    public func hoverWidth(_ value: Float) -> Self {
        var copy = self; copy.hoverWidth = max(1, value); return copy
    }

    public func minThumb(_ value: Float) -> Self {
        var copy = self; copy.minThumb = max(0, value); return copy
    }

    public func devicePixels(_ enabled: Bool = true, scale: Float = 1.0) -> Self {
        var copy = self
        copy.devicePixels = enabled
        copy.scale = max(1, scale)
        return copy
    }

    public func webkitParts(_ enabled: Bool = true) -> Self {
        var copy = self; copy.webkitParts = enabled; return copy
    }

    /// Configures `::-webkit-scrollbar` parts (`size`, `thumbBorder`, `trackMargin`) (`ScrollBarStyle::webkit_parts`).
    public func webkitParts(size: Float, thumbBorder: Float, trackMargin: Float) -> Self {
        var copy = self
        let s = max(1.0, size)
        let tb = max(0.0, thumbBorder)
        let w = max(1.0, s - 2.0 * tb)
        let tm = max(0.0, trackMargin)
        copy.webkitParts = true
        copy.stripWidth = s
        copy.edgeInset = tb
        copy.border = tb
        copy.trackStartInset = tm
        copy.trackEndInset = tm
        copy.width = w
        copy.hoverWidth = w
        return copy
    }

    /// Keeps the scroll bar visible whenever content overflows (`ScrollBarStyle::always_visible`).
    public func alwaysVisible(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.alwaysVisible = enabled
        if enabled {
            copy.showMode = .always
            copy.overlay = false
        } else if copy.showMode == .always {
            copy.showMode = .system
        }
        return copy
    }

    public func thumbOnly(_ enabled: Bool = true) -> Self {
        var copy = self; copy.thumbOnly = enabled; return copy
    }

    /// Widest thumb dimension (`ScrollBarStyle::widest`).
    public var widestThumb: Float {
        max(width, hoverWidth)
    }

    /// Total interactive press strip width (always wide enough to contain the widest thumb + inset).
    public var resolvedStripWidth: Float {
        max(stripWidth, widestThumb + edgeInset * 2.0)
    }
}

// MARK: - Axis Geometry & Pure Math (`scroll_bar.rs`, `scroll_bar/bar.rs`)

/// Single-axis viewport/content/offset metrics for scrollbar calculations.
public struct ScrollAxisMetrics: Sendable, Equatable {
    public var offset: Float
    public var content: Float
    public var viewport: Float

    public init(offset: Float, content: Float, viewport: Float) {
        self.offset = offset
        self.content = content
        self.viewport = viewport
    }

    public var maxScroll: Float {
        max(0, content - viewport)
    }
}

public enum ScrollBarMath {
    /// Aligns a coordinate/size to `pixelStep` when `devicePixels` is enabled.
    @inline(__always)
    public static func align(_ value: Float, devicePixels: Bool, scale: Float = 1.0) -> Float {
        guard devicePixels, scale > 0 else { return value }
        return (value * scale).rounded() / scale
    }

    /// Computes usable track length and whether the scrollbar should appear (`len >= minThumb`).
    public static func trackLength(
        for metrics: ScrollAxisMetrics,
        startInset: Float = ScrollBarMetrics.inset,
        endInset: Float = ScrollBarMetrics.inset,
        minThumb: Float = ScrollBarMetrics.minThumbLength,
        topOffset: Float = 0.0,
        corner: Float = 0.0,
        arrow: Float = 0.0
    ) -> (length: Float, shows: Bool) {
        // The thumb track excludes any end arrow buttons (`track_len_with`).
        let len = max(0, metrics.viewport - topOffset - startInset - endInset - corner - 2.0 * arrow)
        let shows = metrics.content > metrics.viewport + 0.5 && len >= minThumb
        return (len, shows)
    }

    /// Computes `(verticalCorner, horizontalCorner)` clearance when both axes on an `El.scrollXY`
    /// viewport sit inside the viewport and overflow simultaneously (`scroll_bar/bar.rs::resolve_corners`).
    public static func resolveCorners(
        pos: ScrollPos,
        vertical v: KitScrollBarStyle,
        horizontal h: KitScrollBarStyle
    ) -> (vertical: Float, horizontal: Float) {
        if (v.gutter && !v.inside) || (h.gutter && !h.inside) {
            return (0.0, 0.0)
        }
        let vp = (pos.drawn.x > 0 && pos.drawn.y > 0) ? pos.drawn : pos.viewport
        let vMetrics = ScrollAxisMetrics(offset: pos.offset.y, content: vp.y + pos.max.y, viewport: vp.y)
        let hMetrics = ScrollAxisMetrics(offset: pos.offset.x, content: vp.x + pos.max.x, viewport: vp.x)
        let vShows0 = trackLength(
            for: vMetrics,
            startInset: v.trackStartInset,
            endInset: v.trackEndInset,
            minThumb: v.minThumb,
            topOffset: v.topOffset,
            corner: 0.0,
            arrow: v.arrow
        ).shows
        let hShows0 = trackLength(
            for: hMetrics,
            startInset: h.trackStartInset,
            endInset: h.trackEndInset,
            minThumb: h.minThumb,
            topOffset: h.topOffset,
            corner: 0.0,
            arrow: h.arrow
        ).shows
        guard vShows0 && hShows0 else {
            return (0.0, 0.0)
        }
        let cv = max(0.0, h.resolvedStripWidth + h.endOffset)
        let ch = max(0.0, v.resolvedStripWidth + v.endOffset)
        let vShowsC = trackLength(
            for: vMetrics,
            startInset: v.trackStartInset,
            endInset: v.trackEndInset,
            minThumb: v.minThumb,
            topOffset: v.topOffset,
            corner: cv,
            arrow: v.arrow
        ).shows
        let hShowsC = trackLength(
            for: hMetrics,
            startInset: h.trackStartInset,
            endInset: h.trackEndInset,
            minThumb: h.minThumb,
            topOffset: h.topOffset,
            corner: ch,
            arrow: h.arrow
        ).shows
        switch (vShowsC, hShowsC) {
        case (true, true): return (cv, ch)
        case (false, true): return (cv, 0.0)
        case (true, false), (false, false): return (0.0, ch)
        }
    }

    /// Computes thumb `(start, length)` along the track, including Chromium pixel alignment
    /// (length rounded, position truncated, `(0..<1) -> 1`) and rubber-band overscroll compression.
    public static func thumbAlong(
        _ metrics: ScrollAxisMetrics,
        trackLength: Float,
        minThumb: Float = ScrollBarMetrics.minThumbLength,
        devicePixels: Bool = false,
        scale: Float = 1.0
    ) -> (start: Float, length: Float) {
        guard trackLength > 0, metrics.content > 0, metrics.viewport > 0 else {
            return (0, 0)
        }
        let maxScroll = metrics.maxScroll
        let over = max(0, -metrics.offset, metrics.offset - maxScroll)
        let thumb = scrollThumbGeometry(
            shown: metrics.viewport, maximum: maxScroll, offset: metrics.offset, trackLength: trackLength,
            minThumb: minThumb, devicePixels: devicePixels ? scale : 0, overscroll: over
        )
        return (thumb.offset, thumb.length)
    }

    /// Maps a thumb start position along the track back to content scroll offset (`currentOffset` when `travel <= 0`).
    public static func offsetAlong(
        thumbStart: Float,
        trackLength: Float,
        thumbLength: Float,
        maxScroll: Float,
        currentOffset: Float = 0
    ) -> Float {
        let travel = trackLength - thumbLength
        guard travel > 0 else { return currentOffset }
        guard maxScroll > 0 else { return 0 }
        let frac = (thumbStart / travel).clamped(to: 0...1)
        return frac * maxScroll
    }

    /// Converts a drag position along the track (and initial thumb grab offset) into a scroll offset.
    public static func turnedOffset(
        pointerAlongTrack: Float,
        grab: Float,
        trackLength: Float,
        thumbLength: Float,
        maxScroll: Float,
        currentOffset: Float = 0
    ) -> Float {
        offsetAlong(
            thumbStart: pointerAlongTrack - grab,
            trackLength: trackLength,
            thumbLength: thumbLength,
            maxScroll: maxScroll,
            currentOffset: currentOffset
        )
    }
}

// MARK: - Reach State Machine (`scroll_bar/reach.rs`)

/// Where the pointer stands against a scroll bar: away, near its reveal edge, or on its thumb
/// (`scroll_bar/reach.rs::Reach`).
public enum ScrollBarReach: Sendable, Equatable {
    case away
    case edge
    case thumb

    /// Near the edge, or on the thumb there.
    public var isNear: Bool { self != .away }

    /// Directly on the thumb (or strip when the style widens on strip hover).
    public var isOnThumb: Bool { self == .thumb }
}

public enum ScrollBarReachEvent: Sendable, Equatable {
    case pointed(near: Bool, onThumb: Bool)
    case left
}

public enum ScrollBarReachEffect: Sendable, Equatable {
    case widen
}

public enum ScrollBarReachMachine {
    public static func step(_ reach: inout ScrollBarReach, _ event: ScrollBarReachEvent) -> [ScrollBarReachEffect] {
        let next: ScrollBarReach
        switch event {
        case .pointed(near: false, _), .left:
            next = .away
        case .pointed(near: true, onThumb: false):
            next = .edge
        case .pointed(near: true, onThumb: true):
            next = .thumb
        }
        let widen = reach.isOnThumb != next.isOnThumb
        reach = next
        return widen ? [.widen] : []
    }
}

// MARK: - Press State Machine (`scroll_bar/press.rs`)

/// Active pointer press on a scrollbar: dragging the thumb, paging along the track toward the
/// pointer (-1 up/start, 1 down/end), or stepping one line from an end arrow button
/// (`scroll_bar/press.rs::BarPress`). The row-pitch drag bookkeeping upstream keeps on
/// `BarPress::Thumb` lives on `ScrollBarLiveSlot`.
public enum ScrollBarPress: Sendable, Equatable {
    case thumb(grab: Float)
    case pages(toward: Int32)
    case arrow(toward: Int32)

    /// Selects `.thumb` vs `.pages` for a track pointer-down event (`Scrollbar::MouseDown`,
    /// upstream 5aeff50b6): a track press on either axis pages toward itself, or jumps there when
    /// exactly one of `jumpPreference` (`systemScrollerJumps`) and `jumpModifier` (Shift on
    /// Windows and `KitScrollBarStyle.windows`, Option/Alt elsewhere) is set. A press on the thumb
    /// holds it where it was caught; a jump centres it there.
    public static func begin(
        pointerAlongTrack: Float,
        thumbStart: Float,
        thumbLength: Float,
        jumpModifier: Bool,
        jumpPreference: Bool,
        thumbOnly: Bool = false
    ) -> ScrollBarPress {
        if thumbOnly {
            return .thumb(grab: 0.0)
        }
        let thumb = ThumbGeometry(offset: thumbStart, length: thumbLength)
        let action = classifyTrackPress(pointerAlongTrack, thumb: thumb, jump: jumpPreference != jumpModifier) { $0 }
        switch action {
        case .page(let toward): return .pages(toward: toward)
        case .jump(_, let grab), .grabThumb(_, let grab): return .thumb(grab: grab)
        }
    }

    /// Pre-5aeff50b6 rule kept for source compatibility: Option/Alt is the jump modifier and a
    /// horizontal track press always jumps. The runtime bar uses
    /// `begin(pointerAlongTrack:thumbStart:thumbLength:jumpModifier:jumpPreference:thumbOnly:)`.
    public static func begin(
        pointerAlongTrack: Float,
        thumbStart: Float,
        thumbLength: Float,
        altPressed: Bool,
        jumpPreference: Bool,
        horizontal: Bool,
        thumbOnly: Bool = false
    ) -> ScrollBarPress {
        if thumbOnly {
            return .thumb(grab: 0.0)
        }
        let onThumb = pointerAlongTrack >= thumbStart && pointerAlongTrack <= (thumbStart + thumbLength)
        if !onThumb && (jumpPreference == altPressed) && !horizontal {
            return .pages(toward: pointerAlongTrack < thumbStart ? -1 : 1)
        }
        let grab = onThumb ? (pointerAlongTrack - thumbStart) : (thumbLength * 0.5)
        return .thumb(grab: grab)
    }
}

/// Manages `Grip<ScrollBarPress>` transitions across press, drag moves, lost releases, and pointer moves.
public struct ScrollBarPressTracker: Sendable, Equatable {
    public private(set) var grip: Grip<ScrollBarPress> = .idle

    public init() {}

    public var isHeld: Bool { grip.isHeld }
    public var activePress: ScrollBarPress? { grip.data }

    @discardableResult
    public mutating func pointerDown(_ press: ScrollBarPress, at point: Vec2?) -> ScrollBarPress? {
        grip.press(press, at: point)
    }

    public mutating func dragMoved(to point: Vec2) -> ScrollBarPress? {
        grip.moved(to: point)
    }

    @discardableResult
    public mutating func pointerUp() -> ScrollBarPress? {
        grip.release()
    }

    /// Detects a lost release when non-drag pointer moves arrive while still marked held.
    @discardableResult
    public mutating func observePointerMove(at point: Vec2) -> ScrollBarPress? {
        grip.pointerMoved(to: point)
    }

    @discardableResult
    public mutating func cancel() -> ScrollBarPress? {
        grip.lose()
    }
}

// MARK: - Visibility & Fade State Machine (`scroll_bar/visibility.rs`)

/// Overlay vs always-visible reveal, hover-widen, and timed auto-hide state machine.
public struct ScrollBarVisibility: Sendable, Equatable {
    public var shows: Bool
    public var alwaysVisible: Bool
    public var insideViewport: Bool
    public var overBar: Bool
    public var held: Bool
    public var hideAt: Double?
    public private(set) var visible: Bool
    public private(set) var opacity: Float
    public private(set) var isWide: Bool

    public init(alwaysVisible: Bool = false, shows: Bool = false) {
        self.alwaysVisible = alwaysVisible
        self.shows = shows
        self.insideViewport = false
        self.overBar = false
        self.held = false
        self.hideAt = nil
        self.visible = alwaysVisible && shows
        self.opacity = self.visible ? 1.0 : 0.0
        self.isWide = false
        reconcile(now: 0)
    }

    public mutating func setShows(_ shows: Bool, now: Double = 0) {
        self.shows = shows
        if !shows {
            overBar = false
            held = false
            hideAt = nil
        }
        reconcile(now: now)
    }

    public mutating func setAlwaysVisible(_ always: Bool, now: Double = 0) {
        self.alwaysVisible = always
        reconcile(now: now)
    }

    public mutating func setPointerInside(_ inside: Bool, now: Double) {
        insideViewport = inside
        if !inside {
            overBar = false
        }
        reconcile(now: now)
    }

    public mutating func setPointerOverBar(_ over: Bool, now: Double) {
        overBar = over
        if over && shows {
            visible = true
            hideAt = nil
        } else if !over && visible && !alwaysVisible && !held {
            hideAt = now + ScrollBarMetrics.fadeDelay
        }
        reconcile(now: now)
    }

    public mutating func setHeld(_ held: Bool, now: Double) {
        self.held = held
        if held && shows {
            visible = true
            hideAt = nil
        } else if !held && !overBar && visible && !alwaysVisible {
            hideAt = now + ScrollBarMetrics.fadeDelay
        }
        reconcile(now: now)
    }

    public mutating func scrolled(now: Double) {
        guard shows else { return }
        visible = true
        if !alwaysVisible && !overBar && !held {
            hideAt = now + ScrollBarMetrics.fadeDelay
        } else {
            hideAt = nil
        }
        reconcile(now: now)
    }

    public mutating func tick(now: Double) {
        if let deadline = hideAt, now >= deadline {
            if !alwaysVisible && !overBar && !held {
                visible = false
                hideAt = nil
            }
        }
        reconcile(now: now)
    }

    /// Whether the scrollbar accepts pointer hits right now (hidden overlay bars pass clicks through!).
    public var acceptsPointerHits: Bool {
        shows && (alwaysVisible || visible || held || overBar)
    }

    private mutating func reconcile(now: Double) {
        if !shows {
            visible = false
            opacity = 0.0
            isWide = false
            return
        }
        if alwaysVisible {
            visible = true
            hideAt = nil
        } else if overBar || held {
            visible = true
            hideAt = nil
        } else if let deadline = hideAt, now >= deadline {
            visible = false
            hideAt = nil
        }
        opacity = visible ? 1.0 : 0.0
        isWide = overBar || held
    }
}

/// Deterministic visibility & thumb-length glide state machine (`crates/rune-kit/src/scroll_bar/visibility.rs`).
public enum ScrollBarVisibilityMachine {
    public static let fadeTail: Double = 0.35
    public static let glideSpan: Double = 0.5

    public enum Phase: Equatable, Sendable {
        case hidden
        case pulsing(until: Double)
        case held
        /// Held up by pointer/press while a recent scroll's hold lasts until `holdUntil` (`#1351`).
        case heldScrolled(holdUntil: Double)

        public func visible(at now: Double) -> Bool {
            switch self {
            case .hidden: return false
            case .pulsing(let until): return now < until
            case .held, .heldScrolled: return true
            }
        }
    }

    public enum Glide: Equatable, Sendable {
        case idle
        case running(until: Double)
    }

    public enum BarState: Equatable, Sendable {
        case uninit
        case noOverflow
        case always(glide: Glide)
        case overlay(phase: Phase, glide: Glide)

        public func gliding(at now: Double) -> Bool {
            switch glide {
            case .idle: return false
            case .running(let until): return now < until
            }
        }

        public func seen(at now: Double) -> Bool {
            switch self {
            case .always: return true
            case .overlay(let phase, _): return phase.visible(at: now)
            case .uninit, .noOverflow: return false
            }
        }

        public var pulseUntil: Double {
            switch self {
            case .overlay(let phase, _):
                switch phase {
                case .pulsing(let until): return until
                case .held, .heldScrolled: return .infinity
                case .hidden: return -1.0
                }
            default:
                return -1.0
            }
        }

        private var glide: Glide {
            switch self {
            case .always(let g), .overlay(_, let g): return g
            case .uninit, .noOverflow: return .idle
            }
        }
    }

    public struct Follow: Equatable, Sendable {
        public var shows: Bool
        public var overlay: Bool
        public var scrolled: Bool
        public var instant: Bool
        public var resized: Bool
        public var lengthened: Bool
        public var extentChanged: Bool
        public var pressed: Bool
        public var revealed: Bool
        public var now: Double
        public var holdSeconds: Double

        public init(
            shows: Bool,
            overlay: Bool,
            scrolled: Bool,
            instant: Bool,
            resized: Bool,
            lengthened: Bool,
            extentChanged: Bool,
            pressed: Bool,
            revealed: Bool,
            now: Double,
            holdSeconds: Double
        ) {
            self.shows = shows
            self.overlay = overlay
            self.scrolled = scrolled
            self.instant = instant
            self.resized = resized
            self.lengthened = lengthened
            self.extentChanged = extentChanged
            self.pressed = pressed
            self.revealed = revealed
            self.now = now
            self.holdSeconds = holdSeconds
        }
    }

    public enum Event: Equatable, Sendable {
        case follow(Follow)
        case hold
        case letGo(pressed: Bool, revealed: Bool, areaReveals: Bool, now: Double, holdSeconds: Double)
    }

    public enum OpacityEffect: Equatable, Sendable {
        case set(Float)
        case snap(Float)
        case pulse(holdSeconds: Double)
    }

    public enum Effect: Equatable, Sendable {
        case glide(glides: Bool, cut: Bool)
        case opacity(OpacityEffect)
    }

    public static func step(_ state: inout BarState, _ event: Event) -> [Effect] {
        switch event {
        case .follow(let f):
            return follow(&state, f)
        case .hold:
            return hold(&state)
        case .letGo(let pressed, let revealed, let areaReveals, let now, let holdSeconds):
            guard case .overlay(let prevPhase, let glide) = state else { return [] }
            if pressed || revealed { return [] }
            let phase: Phase
            let opacity: OpacityEffect
            if areaReveals {
                if case .heldScrolled(let holdUntil) = prevPhase, now < holdUntil {
                    let remaining = max(0.0, holdUntil - now)
                    phase = .pulsing(until: holdUntil + fadeTail)
                    opacity = .pulse(holdSeconds: remaining)
                } else {
                    phase = .hidden
                    opacity = .set(0.0)
                }
            } else {
                phase = .pulsing(until: now + (holdSeconds + fadeTail))
                opacity = .pulse(holdSeconds: holdSeconds)
            }
            state = .overlay(phase: phase, glide: glide)
            return [.opacity(opacity)]
        }
    }

    private static func hold(_ state: inout BarState) -> [Effect] {
        guard case .overlay(let phase, let glide) = state else { return [] }
        let next: Phase
        switch phase {
        case .pulsing(let until):
            next = .heldScrolled(holdUntil: until - fadeTail)
        case .heldScrolled(let holdUntil):
            next = .heldScrolled(holdUntil: holdUntil)
        case .hidden, .held:
            next = .held
        }
        state = .overlay(phase: next, glide: glide)
        return [.opacity(.set(1.0))]
    }

    private static func follow(_ state: inout BarState, _ f: Follow) -> [Effect] {
        let prev = state
        let gliding = prev.gliding(at: f.now)
        let glides = f.shows && !f.scrolled && !f.instant && !f.resized && (f.lengthened || gliding) && prev.seen(at: f.now)
        let cut = gliding && !glides
        let glide: Glide
        if !glides {
            glide = .idle
        } else if f.lengthened {
            glide = .running(until: f.now + glideSpan)
        } else {
            switch prev {
            case .always(let g), .overlay(_, let g): glide = g
            case .uninit, .noOverflow: glide = .idle
            }
        }
        var effects: [Effect] = [.glide(glides: glides, cut: cut)]

        if !f.shows {
            state = .noOverflow
            if prev != .noOverflow {
                effects.append(.opacity(.snap(1.0)))
            }
            return effects
        }

        if !f.overlay {
            state = .always(glide: glide)
            switch prev {
            case .overlay where !f.instant:
                effects.append(.opacity(.set(1.0)))
            case .always:
                break
            default:
                effects.append(.opacity(.snap(1.0)))
            }
            return effects
        }

        if f.pressed || f.revealed {
            let phase: Phase
            if f.scrolled && !f.instant {
                phase = .heldScrolled(holdUntil: f.now + f.holdSeconds)
            } else {
                switch prev {
                case .overlay(.heldScrolled(let holdUntil), _) where f.now < holdUntil:
                    phase = .heldScrolled(holdUntil: holdUntil)
                case .overlay(.pulsing(let until), _) where f.now < until - fadeTail:
                    phase = .heldScrolled(holdUntil: until - fadeTail)
                default:
                    phase = .held
                }
            }
            state = .overlay(phase: phase, glide: glide)
            effects.append(.opacity(.set(1.0)))
            return effects
        }

        func makePulse() -> (Phase, OpacityEffect?) {
            (.pulsing(until: f.now + (f.holdSeconds + fadeTail)), .pulse(holdSeconds: f.holdSeconds))
        }

        let phase: Phase
        let opacity: OpacityEffect?
        switch prev {
        case .always:
            if f.scrolled && !f.instant {
                (phase, opacity) = makePulse()
            } else if f.instant {
                (phase, opacity) = (.hidden, .snap(0.0))
            } else {
                (phase, opacity) = (.hidden, .set(0.0))
            }
        case .overlay(let oldPhase, _):
            if (f.scrolled && !f.instant) || ((f.scrolled || f.extentChanged) && f.instant && oldPhase.visible(at: f.now)) {
                (phase, opacity) = makePulse()
            } else {
                (phase, opacity) = (oldPhase, nil)
            }
        case .uninit, .noOverflow:
            if f.scrolled && !f.instant {
                (phase, opacity) = makePulse()
            } else {
                (phase, opacity) = (.hidden, .snap(0.0))
            }
        }
        state = .overlay(phase: phase, glide: glide)
        if let opacity {
            effects.append(.opacity(opacity))
        }
        return effects
    }
}

// MARK: - Live Kept Store (`KEPT = 256`) & El / Kit ScrollBar Builders

/// Live presentation bindings + interaction trackers retained across frames per scrollbar path.
public final class ScrollBarLiveSlot: @unchecked Sendable {
    private let lock = NSLock()
    public let liveTrack: Live<MotionRect>
    public let liveSlot: Live<MotionRect>
    public let liveThumb: Live<MotionRect>
    public let liveOpacity: Live<Float>
    internal let liveHit = Live<Float>(0)
    internal let liveHoverHit = Live<Float>(0)
    internal let liveTrackHit = Live(MotionRect.fromXYWH(0, 0, 0, 0))
    internal let liveSlotHit = Live(MotionRect.fromXYWH(0, 0, 0, 0))
    public let liveFill: Live<Color>
    public let liveTrackFill: Live<Color>
    public let liveTrackBorder: Live<Color>
    /// End arrow button rects and colours (`Bar::arrow_*`), zero-sized for styles without arrows.
    public let liveArrowStart: Live<MotionRect>
    public let liveArrowEnd: Live<MotionRect>
    public let liveArrowStartFill: Live<Color>
    public let liveArrowEndFill: Live<Color>
    public let liveArrowStartInk: Live<Color>
    public let liveArrowEndInk: Live<Color>
    public var visibility: ScrollBarVisibility
    public private(set) var barState: ScrollBarVisibilityMachine.BarState = .uninit
    internal private(set) var hitGate: ScrollBarHitGate = .off
    public private(set) var reach: ScrollBarReach = .away
    /// Which end arrow button (if any) the pointer hovers while the bar is shown.
    public private(set) var arrowHover: ScrollBarArrowHit = .none
    public var pressTracker: ScrollBarPressTracker
    public var lastMetrics: ScrollAxisMetrics

    private var lastPos: ScrollPos = ScrollPos()
    private var lastStyle: KitScrollBarStyle
    private var hasAppliedStyle: Bool = false
    private var corner: Float = 0.0
    private var overTrack: Bool = false
    private var insideArea: Bool = false
    private var targetHovered: Bool = false
    private var lastNow: Double = 0.0
    private var thumbDragOriginStart: Float? = nil
    private var thumbDragOriginWindow: Vec2? = nil
    /// Raw linear thumb target and clock from the prior timestamp (base for fine nudges), and from
    /// the latest move along the scroll axis (`BarPress::Thumb { prev_to, prev_at, cur_to, cur_at }`).
    private var thumbPrevTo: Float = 0.0
    private var thumbPrevAt: Double = 0.0
    private var thumbCurTo: Float = 0.0
    private var thumbCurAt: Double = 0.0

    public init(style: KitScrollBarStyle) {
        self.lastStyle = style
        self.liveTrack = Live(MotionRect(left: 0, top: 0, right: style.resolvedStripWidth, bottom: 100))
        self.liveSlot = Live(MotionRect(
            left: style.resolvedStripWidth - style.edgeInset - style.widestThumb,
            top: 0,
            right: style.resolvedStripWidth - style.edgeInset,
            bottom: style.minThumb
        ))
        self.liveThumb = Live(MotionRect(
            left: max(0, style.hoverWidth - style.width),
            top: 0,
            right: style.widestThumb,
            bottom: style.minThumb
        ))
        let initiallyOverlay = style.resolvedOverlay()
        self.liveOpacity = Live(initiallyOverlay ? 0.0 : 1.0)
        self.liveFill = Live(style.thumbColor)
        self.liveTrackFill = Live(style.trackColor ?? .transparent)
        self.liveTrackBorder = Live(style.trackBorderColor ?? .transparent)
        self.liveArrowStart = Live(MotionRect.fromXYWH(0, 0, 0, 0))
        self.liveArrowEnd = Live(MotionRect.fromXYWH(0, 0, 0, 0))
        self.liveArrowStartFill = Live(Color.transparent)
        self.liveArrowEndFill = Live(Color.transparent)
        self.liveArrowStartInk = Live(Color.transparent)
        self.liveArrowEndInk = Live(Color.transparent)
        self.visibility = ScrollBarVisibility(alwaysVisible: !initiallyOverlay, shows: true)
        self.pressTracker = ScrollBarPressTracker()
        self.lastMetrics = ScrollAxisMetrics(offset: 0, content: 400, viewport: 100)
    }

    public var currentStyle: KitScrollBarStyle {
        lock.lock()
        defer { lock.unlock() }
        return lastStyle
    }

    public var currentScrollPos: ScrollPos {
        lock.lock()
        defer { lock.unlock() }
        return lastPos
    }

    public func currentScrollOffset() -> Vec2 {
        lock.lock()
        defer { lock.unlock() }
        return lastPos.offset
    }

    private var wideLocked: Bool {
        if reach.isOnThumb { return true }
        switch pressTracker.activePress {
        case .thumb?: return true
        case .pages?: return lastStyle.arrow == 0.0
        case .arrow?, nil: return false
        }
    }

    private func thumbFillColorLocked(style: KitScrollBarStyle) -> Color {
        if case .thumb? = pressTracker.activePress {
            return style.thumbPressColor ?? style.thumbHoverColor
        }
        return wideLocked ? style.thumbHoverColor : style.thumbColor
    }

    private var trackHoveredLocked: Bool {
        overTrack || pressTracker.isHeld
    }

    private var revealedLocked: Bool {
        reach.isNear
            || targetHovered
            || (insideArea && lastStyle.areaReveals && !lastStyle.isTargeted && !lastStyle.scrollOnly)
    }

    private var isRTLLocked: Bool {
        lastPos.direction == .rtl
    }

    private func trackFillColorLocked(style: KitScrollBarStyle) -> Color {
        if trackHoveredLocked {
            return style.trackHoverColor ?? style.trackColor ?? .transparent
        }
        return style.trackColor ?? .transparent
    }

    private func turnedRect(_ style: KitScrollBarStyle, across: Float, along: Float, thick: Float, long: Float) -> MotionRect {
        if style.horizontal {
            return MotionRect.fromXYWH(along, across, long, thick)
        }
        return MotionRect.fromXYWH(across, along, thick, long)
    }

    private func flowedRect(_ r: MotionRect, within: Float) -> MotionRect {
        if isRTLLocked {
            return MotionRect.fromXYWH(within - r.x - r.width, r.y, r.width, r.height)
        }
        return r
    }

    private func trackMetrics(for pos: ScrollPos, style: KitScrollBarStyle, corner: Float) -> (metrics: ScrollAxisMetrics, trackLen: Float, shows: Bool, effectiveLen: Float) {
        let axisOffset = style.horizontal ? pos.offset.x : pos.offset.y
        let axisViewport = style.horizontal ? pos.viewport.x : pos.viewport.y
        let axisMax = style.horizontal ? pos.max.x : pos.max.y
        let metrics = ScrollAxisMetrics(
            offset: axisOffset,
            content: axisViewport + axisMax,
            viewport: axisViewport
        )
        let (len, shows) = ScrollBarMath.trackLength(
            for: metrics,
            startInset: style.trackStartInset,
            endInset: style.trackEndInset,
            minThumb: style.minThumb,
            topOffset: style.topOffset,
            corner: corner,
            arrow: style.arrow
        )
        let effectiveLen = max(0, len)
        return (metrics, len, shows, effectiveLen)
    }

    private func thumbGeometry(metrics: ScrollAxisMetrics, effectiveLen: Float, shows: Bool, style: KitScrollBarStyle) -> (top: Float, length: Float) {
        let (rawStart, rawLen) = ScrollBarMath.thumbAlong(
            metrics,
            trackLength: effectiveLen,
            minThumb: style.minThumb,
            devicePixels: style.devicePixels,
            scale: style.scale
        )
        let (pillStart, pillLen) = style.pillExtent(start: rawStart, length: rawLen)
        return (pillStart, shows ? pillLen : 0.0)
    }

    private func trackRect(pos: ScrollPos, len: Float, shows: Bool, style: KitScrollBarStyle) -> MotionRect {
        let stripW = style.resolvedStripWidth
        let viewportW = pos.drawn.x > 0 ? pos.drawn.x : pos.viewport.x
        let viewportH = pos.drawn.y > 0 ? pos.drawn.y : pos.viewport.y
        let acrossSpan = (style.horizontal ? viewportH : viewportW) - style.endOffset
        let from = (style.gutter && !style.inside) ? acrossSpan : (acrossSpan - stripW)
        // The strip spans the thumb track plus an arrow button at each end (`strip_len`).
        let drawnLen = shows ? style.stripLength(trackLength: max(0, len)) : 0.0
        return flowedRect(
            turnedRect(style, across: from, along: style.topOffset + style.trackStartInset, thick: stripW, long: drawnLen),
            within: viewportW
        )
    }

    private func slotRect(top: Float, h: Float, trackLen: Float, style: KitScrollBarStyle) -> MotionRect {
        let stripW = style.resolvedStripWidth
        let widest = style.widestThumb
        let start: Float
        if style.thumbOnly {
            start = 0.0
        } else if style.centered {
            start = (stripW - widest) * 0.5
        } else {
            start = stripW - style.edgeInset - widest
        }
        let width = style.thumbOnly ? stripW : widest
        let within = style.horizontal ? style.stripLength(trackLength: max(0, trackLen)) : stripW
        return flowedRect(turnedRect(style, across: start, along: style.arrow + top, thick: width, long: h), within: within)
    }

    private func thumbRect(h: Float, style: KitScrollBarStyle) -> MotionRect {
        let widest = style.widestThumb
        let w = wideLocked ? style.hoverWidth : style.width
        let slotSpan = style.thumbOnly ? style.resolvedStripWidth : widest
        let across: Float
        if style.thumbOnly {
            across = slotSpan - style.edgeInset - w
        } else if style.centered {
            // Centred across its slot for styles such as `KitScrollBarStyle.windows`.
            across = (widest - w) * 0.5
        } else {
            across = widest - w
        }
        let within = style.horizontal ? h : slotSpan
        return flowedRect(turnedRect(style, across: across, along: 0, thick: w, long: h), within: within)
    }

    /// The end arrow buttons' rects in the strip (`Bar::arrow_rects`).
    private func arrowRectsLocked(stripLen: Float, shows: Bool, style: KitScrollBarStyle) -> (start: MotionRect, end: MotionRect) {
        guard shows, style.arrow > 0.0 else {
            return (MotionRect.fromXYWH(0, 0, 0, 0), MotionRect.fromXYWH(0, 0, 0, 0))
        }
        let strip = style.resolvedStripWidth
        let within = style.horizontal ? stripLen : strip
        let start = flowedRect(turnedRect(style, across: 0, along: 0, thick: strip, long: style.arrow), within: within)
        let end = flowedRect(turnedRect(style, across: 0, along: stripLen - style.arrow, thick: strip, long: style.arrow), within: within)
        return (start, end)
    }

    /// An arrow button's fill and ink for the pointer and press (`Bar::arrow_colors`).
    private func arrowColorsLocked(_ which: ScrollBarArrowHit, style: KitScrollBarStyle) -> (fill: Color, ink: Color) {
        guard let a = style.arrows else {
            return (.transparent, .transparent)
        }
        let pressed: Bool
        switch (which, pressTracker.activePress) {
        case (.start, .arrow(let toward)?) where toward < 0: pressed = true
        case (.end, .arrow(let toward)?) where toward > 0: pressed = true
        default: pressed = false
        }
        let hovered = arrowHover == which
        let fill: Color = pressed ? a.press : (hovered ? a.hover : .transparent)
        let ink = pressed ? (a.inkPress ?? a.inkHover) : (hovered ? a.inkHover : a.ink)
        return (fill, ink)
    }

    private func setArrowRectsLocked(stripLen: Float, shows: Bool, style: KitScrollBarStyle, snap: Bool) {
        let (startRect, endRect) = arrowRectsLocked(stripLen: stripLen, shows: shows, style: style)
        if snap {
            liveArrowStart.snap(startRect)
            liveArrowEnd.snap(endRect)
        } else {
            liveArrowStart.set(startRect)
            liveArrowEnd.set(endRect)
        }
    }

    private func setArrowColorsLocked(style: KitScrollBarStyle, snap: Bool) {
        let (sf, si) = arrowColorsLocked(.start, style: style)
        let (ef, ei) = arrowColorsLocked(.end, style: style)
        if snap {
            liveArrowStartFill.snap(sf)
            liveArrowStartInk.snap(si)
            liveArrowEndFill.snap(ef)
            liveArrowEndInk.snap(ei)
        } else {
            liveArrowStartFill.set(sf)
            liveArrowStartInk.set(si)
            liveArrowEndFill.set(ef)
            liveArrowEndInk.set(ei)
        }
    }

    private func currentThumbLenLocked(style: KitScrollBarStyle) -> Float {
        let r = liveThumb.get()
        return style.horizontal ? r.width : r.height
    }

    private func widenLocked(style: KitScrollBarStyle) {
        let h = currentThumbLenLocked(style: style)
        liveThumb.set(thumbRect(h: h, style: style))
        liveFill.set(thumbFillColorLocked(style: style))
        liveTrackFill.set(trackFillColorLocked(style: style))
        setArrowColorsLocked(style: style, snap: false)
    }

    private func syncCompatibilityVisibility(overlay: Bool, shows: Bool, now: Double) {
        visibility.shows = shows
        visibility.alwaysVisible = !overlay
        visibility.overBar = reach.isOnThumb
        visibility.held = pressTracker.isHeld
        visibility.insideViewport = revealedLocked
        visibility.tick(now: now)
    }

    @discardableResult
    private func stepVisibilityLocked(_ event: ScrollBarVisibilityMachine.Event, style: KitScrollBarStyle) -> (glides: Bool, cut: Bool) {
        let previous = barState
        let effects = ScrollBarVisibilityMachine.step(&barState, event)
        var glides = false
        var cut = false
        for effect in effects {
            switch effect {
            case let .glide(g, c):
                glides = g
                cut = c
            case .opacity(let change):
                syncHitLocked(previous: previous, event: event, change: change, style: style)
                switch change {
                case .set(let o):
                    liveOpacity.set(o)
                case .snap(let o):
                    liveOpacity.snap(o)
                case .pulse(let hold):
                    liveOpacity.pulse(active: 1.0, rest: 0.0, holdSeconds: hold)
                }
            }
        }
        return (glides, cut)
    }

    private func syncHitLocked(
        previous: ScrollBarVisibilityMachine.BarState, event: ScrollBarVisibilityMachine.Event,
        change: ScrollBarVisibilityMachine.OpacityEffect, style: KitScrollBarStyle
    ) {
        // Above the hit threshold (0.001) but below the 0.02 visible-ink floor.
        let active: Float = 0.019
        switch hitGate.step(previous: previous, next: barState, event: event, change: change,
                            now: lastNow, delay: Double(style.revealHitDelay), pressed: pressTracker.isHeld) {
        case .clear:
            liveHit.snap(0)
            liveHoverHit.snap(0)
        case .arm:
            liveHoverHit.snap(0)
            liveHit.snap(active)
        case .pulse(let hold):
            liveHoverHit.snap(0)
            liveHit.pulse(active: active, rest: 0, holdSeconds: hold)
        case .keepHoverPress:
            liveHoverHit.snap(active)
            liveHit.snap(0)
        case .waitForHover:
            liveHit.snap(0)
            liveHoverHit.set(active)
        }
    }

    private func setStripLocked(_ rect: MotionRect, thumb: Bool, snap: Bool) {
        let bounds = MotionRect.fromXYWH(0, 0, rect.width, rect.height)
        let area = thumb ? liveSlot : liveTrack
        let hit = thumb ? liveSlotHit : liveTrackHit
        if snap {
            area.snap(rect)
            hit.snap(bounds)
        } else {
            area.set(rect)
            hit.set(bounds)
        }
    }

    private func holdLocked(style: KitScrollBarStyle) {
        _ = stepVisibilityLocked(.hold, style: style)
    }

    private func letGoLocked(style: KitScrollBarStyle, now: Double) {
        _ = stepVisibilityLocked(
            .letGo(
                pressed: pressTracker.isHeld,
                revealed: revealedLocked,
                areaReveals: style.areaReveals,
                now: now,
                holdSeconds: style.holdDuration
            ),
            style: style
        )
    }

    private func revealLocked(style: KitScrollBarStyle, now: Double, _ change: () -> Void) {
        let was = revealedLocked
        change()
        switch (was, revealedLocked) {
        case (false, true):
            holdLocked(style: style)
        case (true, false):
            letGoLocked(style: style, now: now)
        default:
            break
        }
    }

    private func stepReachLocked(_ event: ScrollBarReachEvent) -> Bool {
        !ScrollBarReachMachine.step(&reach, event).isEmpty
    }

    /// Keeps `lastNow` monotonic across pointer, hover, and drag events (`scroll_bar/bar.rs::note_now`).
    public func noteNow(_ now: Double) {
        lock.lock()
        defer { lock.unlock() }
        if now > lastNow {
            lastNow = now
        }
    }

    public func syncStyle(_ style: KitScrollBarStyle, corner newCorner: Float = 0.0) {
        lock.lock()
        defer { lock.unlock() }
        let styleSame = hasAppliedStyle && style == lastStyle
        let cornerSame = hasAppliedStyle && abs(corner - newCorner) < 0.01
        if styleSame && cornerSame {
            return
        }
        hasAppliedStyle = true
        lastStyle = style
        corner = newCorner
        liveFill.snap(thumbFillColorLocked(style: style))
        liveTrackBorder.snap(style.trackBorderColor ?? .transparent)
        liveTrackFill.snap(trackFillColorLocked(style: style))
        setArrowColorsLocked(style: style, snap: true)
        let info = trackMetrics(for: lastPos, style: style, corner: newCorner)
        let (top, h) = thumbGeometry(metrics: info.metrics, effectiveLen: info.effectiveLen, shows: info.shows, style: style)
        setStripLocked(trackRect(pos: lastPos, len: info.trackLen, shows: info.shows, style: style), thumb: false, snap: true)
        setArrowRectsLocked(stripLen: info.shows ? style.stripLength(trackLength: info.effectiveLen) : 0.0, shows: info.shows, style: style, snap: true)
        setStripLocked(slotRect(top: top, h: h, trackLen: info.trackLen, style: style), thumb: true, snap: true)
        liveThumb.snap(thumbRect(h: h, style: style))
    }

    /// Pointer entered or left the bar's own scroll-area wrapper (`scroll_bar/bar.rs::area_hover`).
    /// Keeps `insideArea` even while content fits so area-revealed bars show immediately on overflow.
    public func areaHover(_ inside: Bool, style: KitScrollBarStyle? = nil, now: Double) {
        lock.lock()
        defer { lock.unlock() }
        let s = style ?? lastStyle
        lastStyle = s
        if now > lastNow { lastNow = now }
        revealLocked(style: s, now: lastNow) {
            insideArea = inside
            if !inside {
                let reachChanged = stepReachLocked(.left)
                let trackChanged = overTrack
                overTrack = false
                let arrowChanged = arrowHover != .none
                arrowHover = .none
                if reachChanged || trackChanged || arrowChanged {
                    widenLocked(style: s)
                }
            }
        }
        syncCompatibilityVisibility(overlay: s.resolvedOverlay(), shows: visibility.shows, now: lastNow)
    }

    public func hover(_ inside: Bool, style: KitScrollBarStyle, now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        lastStyle = style
        if now > lastNow { lastNow = now }
        revealLocked(style: style, now: lastNow) {
            let reachChanged = stepReachLocked(inside ? .pointed(near: true, onThumb: true) : .left)
            let trackChanged = (overTrack != inside)
            overTrack = inside
            if reachChanged || trackChanged {
                widenLocked(style: style)
            }
        }
        syncCompatibilityVisibility(overlay: style.resolvedOverlay(), shows: visibility.shows, now: lastNow)
    }

    public func hoverTarget(_ inside: Bool, style: KitScrollBarStyle? = nil, now: Double) {
        lock.lock()
        defer { lock.unlock() }
        let s = style ?? lastStyle
        if now > lastNow { lastNow = now }
        revealLocked(style: s, now: lastNow) {
            targetHovered = inside
        }
        syncCompatibilityVisibility(overlay: s.resolvedOverlay(), shows: visibility.shows, now: lastNow)
    }

    public func pointer(localPoint: Vec2?, windowPoint: Vec2?, style: KitScrollBarStyle, now: Double) {
        lock.lock()
        defer { lock.unlock() }
        lastStyle = style
        if now > lastNow { lastNow = now }
        if let wp = windowPoint, pressTracker.observePointerMove(at: wp) != nil {
            widenLocked(style: style)
            letGoLocked(style: style, now: lastNow)
        }
        pointLocked(localPoint: localPoint, style: style, now: lastNow)
        syncCompatibilityVisibility(overlay: style.resolvedOverlay(), shows: visibility.shows, now: lastNow)
    }

    private func pointLocked(localPoint: Vec2?, style: KitScrollBarStyle, now: Double) {
        let info = trackMetrics(for: lastPos, style: style, corner: corner)
        let w = style.horizontal ? lastPos.viewport.y : lastPos.viewport.x
        let hAll = style.horizontal ? lastPos.viewport.x : lastPos.viewport.y
        let gutter = (style.gutter && !style.inside) ? style.resolvedStripWidth : 0.0
        let trackW = style.resolvedStripWidth
        let barEnd = w + gutter - style.endOffset
        let lo = style.topOffset + style.trackStartInset
        let len = max(0, info.trackLen)
        let arrow = style.arrow
        let stripLen = style.stripLength(trackLength: len)
        let rawP = localPoint.map { p in
            let mx = isRTLLocked ? (lastPos.viewport.x - p.x) : p.x
            return style.horizontal ? Vec2(p.y, mx) : Vec2(mx, p.y)
        }
        let (thumbTop, thumbH) = ScrollBarMath.thumbAlong(
            info.metrics,
            trackLength: info.effectiveLen,
            minThumb: style.minThumb,
            devicePixels: style.devicePixels,
            scale: style.scale
        )
        func inStrip(_ across: Float, _ along: Float) -> Bool {
            across >= (barEnd - trackW) && across <= barEnd && along >= lo && along <= (lo + stripLen)
        }
        func hitArrow(_ p: Vec2) -> ScrollBarArrowHit {
            guard arrow > 0.0, info.shows, inStrip(p.x, p.y) else { return .none }
            let local = p.y - lo
            if local < arrow { return .start }
            if local > stripLen - arrow { return .end }
            return .none
        }
        func onThumb(_ p: Vec2) -> Bool {
            inStrip(p.x, p.y)
                && hitArrow(p) == .none
                && (!(style.areaReveals || arrow > 0.0 || style.thumbOnly || style.scrollOnly)
                    || (p.y >= lo + arrow + thumbTop && p.y <= lo + arrow + thumbTop + thumbH))
        }
        let targeted = style.isTargeted
        let seen = barState.seen(at: lastNow)
        let nextNear: Bool
        if info.shows, let p = rawP {
            if style.scrollOnly {
                nextNear = onThumb(p) && (reach.isNear || seen)
            } else if targeted {
                nextNear = onThumb(p)
            } else if style.areaReveals {
                nextNear = p.x >= 0 && p.x <= (w + gutter) && p.y >= 0 && p.y <= hAll
            } else {
                let revealEdge = max(style.hoverStripWidth, trackW)
                nextNear = p.x >= (barEnd - revealEdge) && p.x <= barEnd && p.y >= lo && p.y <= (lo + stripLen)
            }
        } else {
            nextNear = false
        }
        let nextArrowHover: ScrollBarArrowHit = (nextNear || seen) ? (rawP.map(hitArrow) ?? .none) : .none
        let nextOnThumb = rawP.map(onThumb) ?? false
        let nextOverTrack = info.shows && (nextNear || seen) && (rawP.map { inStrip($0.x, $0.y) } ?? false)
        revealLocked(style: style, now: now) {
            let overChanged = stepReachLocked(.pointed(near: nextNear, onThumb: nextOnThumb))
            let trackChanged = (overTrack != nextOverTrack)
            overTrack = nextOverTrack
            let arrowChanged = arrowHover != nextArrowHover
            arrowHover = nextArrowHover
            if overChanged || trackChanged || arrowChanged {
                widenLocked(style: style)
            }
        }
    }

    public enum PointerDownResult: Sendable, Equatable {
        case grabThumb
        case jump(Float)
        case page(Int32)
        /// An end arrow button pressed, stepping one line toward `-1` (start) or `1` (end).
        case arrow(Int32)
    }

    @discardableResult
    public func pointerDown(
        along: Float,
        windowPoint: Vec2 = .zero,
        trackLength: Float,
        altPressed: Bool,
        shiftPressed: Bool = false,
        jumpPreference: Bool,
        style: KitScrollBarStyle,
        now: Double = ProcessInfo.processInfo.systemUptime
    ) -> ScrollBarPress {
        let (action, _) = pointerDownDetail(
            along: along,
            windowPoint: windowPoint,
            trackLength: trackLength,
            trackSize: nil,
            altPressed: altPressed,
            shiftPressed: shiftPressed,
            jumpPreference: jumpPreference,
            style: style,
            now: now
        )
        return action
    }

    public func pointerDownWithResult(
        along: Float,
        windowPoint: Vec2,
        trackLength: Float,
        trackSize: Vec2,
        altPressed: Bool,
        shiftPressed: Bool = false,
        jumpPreference: Bool,
        style: KitScrollBarStyle,
        now: Double = ProcessInfo.processInfo.systemUptime
    ) -> PointerDownResult {
        let (_, result) = pointerDownDetail(
            along: along,
            windowPoint: windowPoint,
            trackLength: trackLength,
            trackSize: trackSize,
            altPressed: altPressed,
            shiftPressed: shiftPressed,
            jumpPreference: jumpPreference,
            style: style,
            now: now
        )
        return result
    }

    /// `trackLength` is the pressed strip's length along the bar; the thumb runs on it less an
    /// arrow button at each end (`strip_len`). Returns the strip span, the thumb track's length,
    /// and `along` measured down the thumb track from its start (its right edge right to left).
    private func thumbTrackAlong(_ along: Float, stripLength: Float, style: KitScrollBarStyle) -> (stripSpan: Float, trackLen: Float, stripAlong: Float, along: Float) {
        let arrow = style.arrow
        let stripSpan = max(style.minThumb + 2.0 * arrow, stripLength)
        let stripAlong = (style.horizontal && isRTLLocked && !style.thumbOnly) ? (stripSpan - along) : along
        return (stripSpan, stripSpan - 2.0 * arrow, stripAlong, stripAlong - arrow)
    }

    private func pointerDownDetail(
        along: Float,
        windowPoint: Vec2,
        trackLength: Float,
        trackSize: Vec2?,
        altPressed: Bool,
        shiftPressed: Bool,
        jumpPreference: Bool,
        style: KitScrollBarStyle,
        now: Double
    ) -> (ScrollBarPress, PointerDownResult) {
        lock.lock()
        defer { lock.unlock() }
        lastStyle = style
        if now > lastNow { lastNow = now }
        let info = trackMetrics(for: lastPos, style: style, corner: corner)
        let arrow = style.arrow
        let (stripSpan, effTrack, stripAlong, logicalAlong) = thumbTrackAlong(along, stripLength: trackLength, style: style)
        let (rawStart, rawLen) = ScrollBarMath.thumbAlong(
            info.metrics,
            trackLength: effTrack,
            minThumb: style.minThumb,
            devicePixels: style.devicePixels,
            scale: style.scale
        )
        let onThumb = style.thumbOnly || (logicalAlong >= rawStart && logicalAlong <= (rawStart + rawLen))
        // Following Chromium (`Scrollbar::MouseDown`), a track press on either axis pages toward
        // itself (90% of the visible viewport below `trackOffset`'s top), or jumps there under
        // `systemScrollerJumps` / the platform jump modifier (Shift on Windows and
        // `KitScrollBarStyle.windows`, Option/Alt elsewhere).
        let jumpModifier = style.jumpsWithShift ? shiftPressed : altPressed
        let action: ScrollBarPress
        if !style.thumbOnly && arrow > 0.0 && stripAlong < arrow {
            action = .arrow(toward: -1)
        } else if !style.thumbOnly && arrow > 0.0 && stripAlong > stripSpan - arrow {
            action = .arrow(toward: 1)
        } else {
            action = ScrollBarPress.begin(
                pointerAlongTrack: style.thumbOnly ? rawStart : logicalAlong,
                thumbStart: rawStart,
                thumbLength: rawLen,
                jumpModifier: jumpModifier,
                jumpPreference: jumpPreference,
                thumbOnly: style.thumbOnly
            )
        }
        pressTracker.pointerDown(action, at: windowPoint)
        if style.thumbOnly {
            thumbDragOriginStart = rawStart
            thumbDragOriginWindow = windowPoint
        } else {
            thumbDragOriginStart = nil
            thumbDragOriginWindow = nil
        }
        holdLocked(style: style)
        widenLocked(style: style)
        syncCompatibilityVisibility(overlay: style.resolvedOverlay(), shows: info.shows, now: lastNow)
        switch action {
        case .pages(let toward):
            return (action, .page(toward))
        case .arrow(let toward):
            return (action, .arrow(toward))
        case .thumb(let grab):
            // Seed the row-pitch bookkeeping with the linear target the press holds.
            let start = (style.thumbOnly ? rawStart : logicalAlong - grab).clamped(to: 0...max(0, effTrack - rawLen))
            let to = ScrollBarMath.offsetAlong(
                thumbStart: start,
                trackLength: effTrack,
                thumbLength: rawLen,
                maxScroll: lastMetrics.maxScroll,
                currentOffset: lastMetrics.offset
            )
            thumbPrevTo = to
            thumbCurTo = to
            thumbPrevAt = lastNow
            thumbCurAt = lastNow
            if !onThumb {
                let nextOffset = applyThumbDragLocked(along: logicalAlong, trackLen: effTrack, style: style, steer: false) ?? lastMetrics.offset
                return (action, .jump(nextOffset))
            }
            return (action, .grabThumb)
        }
    }

    public func drag(
        along: Float,
        windowPoint: Vec2,
        trackSize: Vec2,
        style: KitScrollBarStyle
    ) -> Float {
        dragIfThumb(along: along, windowPoint: windowPoint, trackSize: trackSize, style: style) ?? lastMetrics.offset
    }

    public func liveTrackSize() -> Vec2 {
        lock.lock()
        defer { lock.unlock() }
        let r = liveTrack.get()
        return Vec2(r.width, r.height)
    }

    /// The offset a held track page moves to next, while the thumb has not yet reached the pointer.
    public func pageTargetOffset(
        along: Float,
        trackLength: Float,
        style: KitScrollBarStyle
    ) -> Float? {
        repeatPage(along: along, trackLength: trackLength, style: style)
    }

    /// The next held track page, while the thumb has not yet reached the pointer (`Phase::Move`
    /// with `BarPress::Pages` under `Tx::drag_repeat`).
    public func repeatPage(
        along: Float,
        trackLength: Float,
        style: KitScrollBarStyle
    ) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        guard case .pages(let dir) = pressTracker.activePress else {
            return nil
        }
        let info = trackMetrics(for: lastPos, style: style, corner: corner)
        let (_, effTrack, _, y) = thumbTrackAlong(along, stripLength: trackLength, style: style)
        let (currentStart, currentLen) = ScrollBarMath.thumbAlong(
            info.metrics,
            trackLength: effTrack,
            minThumb: style.minThumb,
            devicePixels: style.devicePixels,
            scale: style.scale
        )
        let stillNeedsPage = dir > 0
            ? (y > currentStart + currentLen)
            : (y < currentStart)
        guard stillNeedsPage else {
            return nil
        }
        return pageLocked(toward: dir, style: style)
    }

    /// The offset a track page toward `toward` lands on (`scroll_page`).
    public func pageOffset(toward: Int32, style: KitScrollBarStyle) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        return pageLocked(toward: toward, style: style)
    }

    private func pageLocked(toward: Int32, style: KitScrollBarStyle) -> Float? {
        let step = ScrollBarMath.trackPageStep(viewport: lastMetrics.viewport, style: style)
        let nextOffset = (lastMetrics.offset + Float(toward) * step).clamped(to: 0...lastMetrics.maxScroll)
        if abs(nextOffset - lastMetrics.offset) < 1e-4 {
            return nil
        }
        lastMetrics.offset = nextOffset
        return nextOffset
    }

    /// The offset an arrow press toward `toward` steps to, `ScrollBarMetrics.arrowStep` points
    /// along the bar (`scroll_step`).
    public func arrowStep(toward: Int32, style: KitScrollBarStyle) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        return arrowStepLocked(toward: toward)
    }

    private func arrowStepLocked(toward: Int32) -> Float? {
        let nextOffset = (lastMetrics.offset + ScrollBarMetrics.arrowStep * Float(toward)).clamped(to: 0...lastMetrics.maxScroll)
        if abs(nextOffset - lastMetrics.offset) < 1e-4 {
            return nil
        }
        lastMetrics.offset = nextOffset
        return nextOffset
    }

    /// The next held arrow step, while the pointer stays over the pressed arrow button
    /// (`Phase::Move` with `BarPress::Arrow` under `Tx::drag_repeat`, `on_arrow`).
    public func repeatArrow(local: Vec2, trackSize: Vec2, style: KitScrollBarStyle) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        guard case .arrow(let toward) = pressTracker.activePress, style.arrow > 0.0 else {
            return nil
        }
        let arrow = style.arrow
        let stripSpan = style.horizontal ? trackSize.x : trackSize.y
        let rawAlong = style.horizontal ? local.x : local.y
        let along = (style.horizontal && isRTLLocked) ? (stripSpan - rawAlong) : rawAlong
        let across = style.horizontal ? local.y : local.x
        let onArrow = across >= 0.0 && across <= style.resolvedStripWidth
            && (toward < 0 ? (along >= 0.0 && along < arrow) : (along >= stripSpan - arrow && along <= stripSpan))
        guard onArrow else {
            return nil
        }
        return arrowStepLocked(toward: toward)
    }

    public func dragIfThumb(
        along: Float,
        windowPoint: Vec2,
        trackSize: Vec2,
        style: KitScrollBarStyle
    ) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        // The drag recognizer may deliver an initial move at the exact
        // press location. Inverting a pixel-snapped thumb there would move
        // the document by a partial row before the pointer starts moving.
        let stationary: Bool
        if case .held(_, let prior?, _) = pressTracker.grip {
            stationary = style.horizontal ? prior.x == windowPoint.x : prior.y == windowPoint.y
        } else { stationary = false }
        _ = pressTracker.dragMoved(to: windowPoint)
        if style.devicePixels && stationary { return nil }
        guard case .thumb = pressTracker.activePress else {
            return nil
        }
        let resolvedSize = (trackSize.x > 0 && trackSize.y > 0)
            ? trackSize
            : Vec2(liveTrack.get().width, liveTrack.get().height)
        let (_, effTrack, _, logicalAlong) = thumbTrackAlong(
            along,
            stripLength: style.horizontal ? resolvedSize.x : resolvedSize.y,
            style: style
        )
        var effectiveAlong = logicalAlong
        if style.thumbOnly {
            guard let originStart = thumbDragOriginStart, let originW = thumbDragOriginWindow else {
                return nil
            }
            let rawDelta = style.horizontal
                ? (isRTLLocked ? (originW.x - windowPoint.x) : (windowPoint.x - originW.x))
                : (windowPoint.y - originW.y)
            if abs(rawDelta) < 1e-6 {
                return nil
            }
            effectiveAlong = originStart + rawDelta
        }
        return applyThumbDragLocked(along: effectiveAlong, trackLen: effTrack, style: style, steer: true)
    }

    /// Moves the thumb's linear target to `along` down a thumb track `trackLen` long and returns
    /// the offset to scroll to, steered by `rowPitch` on a drag (`steer`), or `nil` when a pitched
    /// drag has not moved along the scroll axis.
    private func applyThumbDragLocked(along: Float, trackLen: Float, style: KitScrollBarStyle, steer: Bool) -> Float? {
        let effectiveLen = max(style.minThumb, trackLen)
        let info = trackMetrics(for: lastPos, style: style, corner: corner)
        let (_, thumbLen) = ScrollBarMath.thumbAlong(
            info.metrics,
            trackLength: effectiveLen,
            minThumb: style.minThumb,
            devicePixels: style.devicePixels,
            scale: style.scale
        )
        let grab: Float
        if case .thumb(let g) = pressTracker.activePress {
            grab = g
        } else {
            grab = thumbLen * 0.5
        }
        let maxScroll = lastMetrics.maxScroll
        let clampedStart = (along - grab).clamped(to: 0...max(0, effectiveLen - thumbLen))
        let to = ScrollBarMath.offsetAlong(
            thumbStart: clampedStart,
            trackLength: effectiveLen,
            thumbLength: thumbLen,
            maxScroll: maxScroll,
            currentOffset: lastMetrics.offset
        )
        let pitched = steer && style.rowPitch > 0.0
        let nextOffset: Float
        if !pitched {
            thumbPrevTo = to
            thumbPrevAt = lastNow
            thumbCurTo = to
            thumbCurAt = lastNow
            nextOffset = to
        } else if abs(to - thumbCurTo) > 1e-6 {
            if lastNow > thumbCurAt {
                thumbPrevTo = thumbCurTo
                thumbPrevAt = thumbCurAt
                thumbCurAt = lastNow
            }
            thumbCurTo = to
            let shown = style.horizontal ? lastPos.offset.x : lastPos.offset.y
            nextOffset = ScrollBarMath.steerDrag(
                shown: shown,
                to: to,
                lastTo: thumbPrevTo,
                dt: lastNow - thumbPrevAt,
                max: maxScroll,
                pitch: style.rowPitch
            )
        } else {
            return nil
        }
        lastMetrics.offset = nextOffset
        if !pitched {
            // A steered drag leaves the thumb to follow the offset it lands on.
            let (pillStart, pillLen) = style.pillExtent(start: clampedStart, length: thumbLen)
            setStripLocked(slotRect(top: pillStart, h: pillLen, trackLen: effectiveLen, style: style), thumb: true, snap: true)
            liveThumb.snap(thumbRect(h: pillLen, style: style))
        }
        return nextOffset
    }

    public func release(style: KitScrollBarStyle, now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        if now > lastNow { lastNow = now }
        _ = pressTracker.pointerUp()
        thumbDragOriginStart = nil
        thumbDragOriginWindow = nil
        widenLocked(style: style)
        letGoLocked(style: style, now: lastNow)
        syncCompatibilityVisibility(overlay: style.resolvedOverlay(), shows: visibility.shows, now: lastNow)
    }

    public func updateFromScrollPos(
        _ pos: ScrollPos,
        style: KitScrollBarStyle,
        watch: ScrollWatchState? = nil,
        corner newCorner: Float = 0.0,
        resolvedOverlay: Bool? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        lastStyle = style
        var at = pos
        if at.drawn.x > 0 && at.drawn.y > 0 {
            at.viewport = at.drawn
        }
        let prevAt = lastPos
        let prevCorner = corner
        let wasUninit = (barState == .uninit)
        lastPos = at
        corner = newCorner
        let w = watch ?? scrollWatchState()
        lastNow = w.now
        let info = trackMetrics(for: at, style: style, corner: newCorner)
        lastMetrics = info.metrics
        let overlay = resolvedOverlay ?? style.resolvedOverlay()

        let prevOffset = style.horizontal ? prevAt.offset.x : prevAt.offset.y
        let curOffset = style.horizontal ? at.offset.x : at.offset.y
        let axisScrolled = w.scrolled && (wasUninit || abs(prevOffset - curOffset) > 0.01)

        setStripLocked(trackRect(pos: at, len: info.trackLen, shows: info.shows, style: style), thumb: false, snap: false)
        setArrowRectsLocked(stripLen: info.shows ? style.stripLength(trackLength: info.effectiveLen) : 0.0, shows: info.shows, style: style, snap: false)
        let (top, h) = thumbGeometry(metrics: info.metrics, effectiveLen: info.effectiveLen, shows: info.shows, style: style)

        let prevVp = style.horizontal ? prevAt.viewport.x : prevAt.viewport.y
        let curVp = style.horizontal ? at.viewport.x : at.viewport.y
        let prevMax = style.horizontal ? prevAt.max.x : prevAt.max.y
        let curMax = style.horizontal ? at.max.x : at.max.y
        let cornerChanged = abs(prevCorner - newCorner) > 0.5
        let resized = abs(prevVp - curVp) > 0.5 || cornerChanged
        let lengthened = !resized && abs(prevMax - curMax) > 0.5
        let extentChanged = abs(prevMax - curMax) > 0.5 || resized

        let (glides, cut) = stepVisibilityLocked(
            .follow(ScrollBarVisibilityMachine.Follow(
                shows: info.shows,
                overlay: overlay,
                scrolled: axisScrolled,
                instant: w.instant,
                resized: resized,
                lengthened: lengthened,
                extentChanged: extentChanged,
                pressed: pressTracker.isHeld,
                revealed: revealedLocked,
                now: w.now,
                holdSeconds: style.holdDuration
            )),
            style: style
        )

        let sr = slotRect(top: top, h: h, trackLen: info.trackLen, style: style)
        setStripLocked(sr, thumb: true, snap: !glides)
        if cut || abs(currentThumbLenLocked(style: style) - h) > 1e-5 {
            let tr = thumbRect(h: h, style: style)
            if glides {
                liveThumb.set(tr)
            } else {
                liveThumb.snap(tr)
            }
        }
        visibility.shows = info.shows
        visibility.alwaysVisible = !overlay
        if axisScrolled {
            visibility.scrolled(now: w.now)
        }
        syncCompatibilityVisibility(overlay: overlay, shows: info.shows, now: w.now)
    }
}

extension ScrollBarLiveSlot {
    /// The renderer checks the complete snapshot against its paint and hit
    /// streams before certifying a slot. Read it while holding the same lock
    /// used by hover, drag and ordinary scroll delivery.
    internal func snapshotVerticalNative(overlay: Bool, now: Double) -> VerticalNativeBarSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        let style = lastStyle
        guard style.isCertifiedVerticalNative, abs(corner) <= 1e-4, !pressTracker.isHeld,
              !barState.gliding(at: now) else { return nil }
        let at = lastPos
        let shows = trackMetrics(for: at, style: style, corner: 0).shows
        let thumbWidth = wideLocked ? style.hoverWidth : style.width
        let visible: Bool
        var onPlateau = false
        switch barState {
        case .noOverflow where !shows: visible = false
        case .overlay(phase: .hidden, glide: .idle) where overlay && liveOpacity.get() <= 1e-4:
            visible = false
        case let .overlay(phase: .pulsing(until), glide: .idle)
            where overlay && shows && now < until - ScrollBarVisibilityMachine.fadeTail:
            guard (style.gutter && !style.inside) || hitGate.ready(after: Double(style.revealHitDelay), at: now)
            else { return nil }
            visible = true
            onPlateau = true
        case .always(glide: .idle) where shows && !overlay: visible = true
        case .overlay(phase: .held, glide: .idle), .overlay(phase: .heldScrolled, glide: .idle):
            let holding: Bool
            if case let .overlay(.heldScrolled(until), _) = barState { holding = now < until }
            else { holding = false }
            guard shows && overlay && (revealedLocked || holding),
                  (style.gutter && !style.inside) || hitGate.ready(after: Double(style.revealHitDelay), at: now)
            else { return nil }
            visible = true
        default: return nil
        }
        if visible {
            // During a pulse, the Live stores its rest value while the painted
            // track holds at one. The renderer still certifies the thumb quad.
            let opacity = liveOpacity.get()
            guard abs(opacity - 1) <= 1e-4 || (onPlateau && abs(opacity) <= 1e-4),
                  abs(liveThumb.get().width - thumbWidth) <= 1e-3,
                  liveFill.get() == thumbFillColorLocked(style: style) else { return nil }
        }
        let spec = VerticalNativeChromeSpec(
            viewportSize: SIMD2(at.viewport.x, at.viewport.y), maxScroll: SIMD2(at.max.x, at.max.y),
            stripWidth: style.resolvedStripWidth, thumbWidth: thumbWidth,
            widestWidth: style.widestThumb, edgeGap: style.edgeInset, topOffset: style.topOffset,
            endOffset: style.endOffset, inset: style.trackStartInset, minThumb: style.minThumb,
            clearBorder: style.border, devicePixels: style.devicePixels ? style.scale : 0,
            gutter: style.gutter && !style.inside, centered: style.centered, thumbOnly: style.thumbOnly,
            rtl: isRTLLocked
        )
        return VerticalNativeBarSnapshot(spec: spec, visible: visible, overlay: overlay)
    }

    internal func commitPoseScroll(_ at: ScrollPos, slot: MotionRect, thumb: MotionRect, overlay: Bool, now: Double) {
        lock.lock()
        defer { lock.unlock() }
        lastPos = at
        lastPos.viewport = at.drawn
        lastMetrics = trackMetrics(for: lastPos, style: lastStyle, corner: corner).metrics
        lastNow = now
        if overlay, case let .overlay(phase, _) = barState, phase != .hidden {
            barState = .overlay(phase: .heldScrolled(holdUntil: now + lastStyle.holdDuration), glide: .idle)
            if case .pulsing = phase {
                liveOpacity.storeQuiet(1)
                liveHit.storeQuiet(0.019)
                hitGate = .ready
            }
        }
        // Scene already landed the rects. Do not request a redundant frame.
        liveSlot.storeQuiet(slot)
        liveSlotHit.storeQuiet(MotionRect.fromXYWH(0, 0, slot.width, slot.height))
        liveThumb.storeQuiet(thumb)
    }

    internal func postPoseHoldWake(at now: Double) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard !revealedLocked, !pressTracker.isHeld, lastStyle.holdDuration > 0,
              case let .overlay(.heldScrolled(until), _) = barState, until.isFinite, until > now else { return nil }
        return until
    }

    /// End an unrevealed scroll hold directly. Running the normal release
    /// transition here would schedule a second hold before the fade.
    internal func pollExpiredPoseHold(at now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !revealedLocked, !pressTracker.isHeld,
              case let .overlay(.heldScrolled(until), glide) = barState, now >= until else { return false }
        lastNow = max(lastNow, now)
        barState = .overlay(phase: .hidden, glide: glide)
        hitGate = .off
        liveHit.snap(0)
        liveHoverHit.snap(0)
        liveOpacity.set(0)
        syncCompatibilityVisibility(overlay: true, shows: visibility.shows, now: lastNow)
        return true
    }
}

/// Bounded kept scrollbar live-binding store (`KEPT = 256`), isolated per `(runtimeId, areaPath)`
/// (`#1799`) while preserving legacy `MemoScope`-scoped lookup compatibility.
public final class ScrollBarLiveStore: @unchecked Sendable {
    public static let shared = ScrollBarLiveStore()

    private struct PathKey: Hashable {
        let runtimeId: UInt64
        let path: String
    }

    private final class Weak<Value: AnyObject> {
        weak var value: Value?
        init(_ value: Value) { self.value = value }
    }

    /// Runtime-scoped storage keeps a busy window from evicting the visible
    /// bindings in another window. Only the scope compatibility index is
    /// process-wide. Its aliases do not keep a closed window alive.
    private final class PathStore {
        var slots: [PathKey: ScrollBarLiveSlot] = [:]

        func slot(_ key: PathKey, style: KitScrollBarStyle) -> ScrollBarLiveSlot {
            if let existing = slots[key] { return existing }
            if slots.count >= ScrollBarMetrics.keptLimit {
                for id in Array(slots.keys) {
                    guard var candidate = slots.removeValue(forKey: id) else { continue }
                    if !isKnownUniquelyReferenced(&candidate) { slots[id] = candidate }
                }
                if slots.count >= ScrollBarMetrics.keptLimit { slots.removeAll(keepingCapacity: true) }
            }
            let result = ScrollBarLiveSlot(style: style)
            slots[key] = result
            return result
        }
    }

    private final class ScopeBucket {
        weak var owner: AnyObject?
        var slots: [String: ScrollBarLiveSlot] = [:]
        var aliases: [String: Weak<ScrollBarLiveSlot>] = [:]

        func lookup(_ key: String) -> ScrollBarLiveSlot? { slots[key] ?? aliases[key]?.value }
        func mirror(_ key: String, _ slot: ScrollBarLiveSlot) {
            if lookup(key) != nil { return }
            if aliases.count >= ScrollBarMetrics.keptLimit {
                aliases = aliases.filter { $0.value.value != nil }
                if aliases.count >= ScrollBarMetrics.keptLimit { aliases.removeAll(keepingCapacity: true) }
                areaSlotsByViewportKey = areaSlotsByViewportKey.compactMapValues { keys in
                    let kept = keys.filter { lookup($0) != nil }
                    return kept.isEmpty ? nil : kept
                }
            }
            aliases[key] = Weak(slot)
        }
        var areaSlotsByViewportKey: [String: [String]] = [:]

        init(owner: AnyObject?) {
            self.owner = owner
        }
    }

    private let lock = NSLock()
    private let detachedPaths = PathStore()
    private var windows: [UInt64: Weak<PathStore>] = [:]

    private func pathsLocked(for id: UInt64) -> PathStore {
        if let existing = windows[id]?.value { return existing }
        guard id != 0, id == currentRuntimeId(), self === Self.shared else { return detachedPaths }
        let paths = runtimeSlot { PathStore() }.value
        windows = windows.filter { $0.value.value != nil }
        windows[id] = Weak(paths)
        return paths
    }

    private var scopedBuckets: [ObjectIdentifier: ScopeBucket] = [:]
    private var unscopedBucket = ScopeBucket(owner: nil)

    public init() {}

    private func bucketLocked(for scope: AnyObject?) -> ScopeBucket {
        guard let scope else {
            return unscopedBucket
        }
        let id = ObjectIdentifier(scope)
        if let existing = scopedBuckets[id], existing.owner === scope {
            return existing
        }
        scopedBuckets = scopedBuckets.filter { $0.value.owner != nil }
        let created = ScopeBucket(owner: scope)
        scopedBuckets[id] = created
        return created
    }

    /// Path-scoped kept slot lookup (`(runtimeId, areaPath)`), optionally mirroring into a legacy
    /// alias key when unambiguous so existing callers/tests reading `slot(for:)` get the same slot.
    internal func slotByPath(
        runtimeId: UInt64,
        areaPath: String,
        style: KitScrollBarStyle,
        corner: Float = 0.0,
        legacyAliasKey: String? = nil,
        viewportKey: String? = nil,
        scope: AnyObject? = MemoScope.activeCacheObject,
        syncStyleNow: Bool = true
    ) -> ScrollBarLiveSlot {
        lock.lock()
        let key = PathKey(runtimeId: runtimeId, path: areaPath)
        let slot = pathsLocked(for: runtimeId).slot(key, style: style)
        if let legacyAliasKey {
            let bucket = bucketLocked(for: scope)
            bucket.mirror(legacyAliasKey, slot)
            if let vp = viewportKey {
                var list = bucket.areaSlotsByViewportKey[vp] ?? []
                if !list.contains(legacyAliasKey) {
                    list.append(legacyAliasKey)
                    bucket.areaSlotsByViewportKey[vp] = list
                }
            }
        }
        lock.unlock()
        if syncStyleNow {
            slot.syncStyle(style, corner: corner)
        }
        return slot
    }

    /// Resolves the scroll bar (and its `#x` horizontal twin on `scrollXY`) whose wrapper path ends
    /// with `areaSegment` nearest `scopePath`, searching inside `scopePath` first and then walking
    /// up ancestors innermost-first (`scroll_bar.rs::bars_for_hover`).
    internal func slotsForHover(
        runtimeId: UInt64,
        scopePath: String,
        areaSegments: (keyed: String, plain: String),
        viewportKey: String,
        fallbackScope: AnyObject?
    ) -> [ScrollBarLiveSlot] {
        lock.lock()
        let pathSlots = pathsLocked(for: runtimeId).slots
        var cur: Substring? = scopePath[...]
        while let prefix = cur {
            let prefixStr = String(prefix)
            var bestPath: String?
            var bestSlot: ScrollBarLiveSlot?
            for (pk, bar) in pathSlots {
                guard pk.runtimeId == runtimeId else { continue }
                guard !pk.path.hasSuffix("#x") else { continue }
                let lastSeg = pk.path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init)
                guard lastSeg == areaSegments.keyed || lastSeg == areaSegments.plain else { continue }
                let inScope = pk.path == prefixStr
                    || (pk.path.hasPrefix(prefixStr) && pk.path.dropFirst(prefixStr.count).first == "/")
                guard inScope else { continue }
                if let bp = bestPath {
                    if (pk.path.count, pk.path) < (bp.count, bp) {
                        bestPath = pk.path
                        bestSlot = bar
                    }
                } else {
                    bestPath = pk.path
                    bestSlot = bar
                }
            }
            if let foundPath = bestPath, let foundBar = bestSlot {
                var result = [foundBar]
                if let horiz = pathSlots[PathKey(runtimeId: runtimeId, path: "\(foundPath)#x")] {
                    result.append(horiz)
                }
                lock.unlock()
                return result
            }
            if let slash = prefix.lastIndex(of: "/"), slash > prefix.startIndex {
                cur = prefix[..<slash]
            } else if !prefix.isEmpty && prefix != "/" {
                cur = ""[...]
            } else {
                cur = nil
            }
        }

        // Fallback to legacy viewportKey index when invoked outside a path-bound Runtime.
        var fallback: [ScrollBarLiveSlot] = []
        if let scope = fallbackScope {
            let bucket = bucketLocked(for: scope)
            for k in (bucket.areaSlotsByViewportKey[viewportKey] ?? []) {
                if let s = bucket.lookup(k) { fallback.append(s) }
            }
        }
        lock.unlock()
        return fallback
    }

    public func slot(
        for key: String,
        style: KitScrollBarStyle,
        viewportKey: String? = nil,
        scope: AnyObject? = MemoScope.activeCacheObject
    ) -> ScrollBarLiveSlot {
        lock.lock()
        defer { lock.unlock() }
        let bucket = bucketLocked(for: scope)
        if bucket.slots.count >= ScrollBarMetrics.keptLimit, bucket.slots[key] == nil {
            bucket.slots.removeAll(keepingCapacity: true)
            bucket.areaSlotsByViewportKey.removeAll(keepingCapacity: true)
        }
        if let vp = viewportKey {
            var list = bucket.areaSlotsByViewportKey[vp] ?? []
            if !list.contains(key) {
                list.append(key)
                bucket.areaSlotsByViewportKey[vp] = list
            }
        }
        if let existing = bucket.lookup(key) {
            existing.syncStyle(style)
            return existing
        }
        let created = ScrollBarLiveSlot(style: style)
        bucket.slots[key] = created
        return created
    }

    public func notifyHoverTarget(
        viewportKey: String,
        inside: Bool,
        now: Double,
        scope: AnyObject? = MemoScope.activeCacheObject
    ) {
        lock.lock()
        let targets: [ScrollBarLiveSlot]
        if let scope {
            let bucket = bucketLocked(for: scope)
            let keys = bucket.areaSlotsByViewportKey[viewportKey] ?? []
            targets = keys.compactMap { bucket.lookup($0) }
        } else {
            scopedBuckets = scopedBuckets.filter { $0.value.owner != nil }
            var found: [ScrollBarLiveSlot] = []
            for bucket in scopedBuckets.values {
                for k in (bucket.areaSlotsByViewportKey[viewportKey] ?? []) {
                    if let s = bucket.lookup(k) { found.append(s) }
                }
            }
            for k in (unscopedBucket.areaSlotsByViewportKey[viewportKey] ?? []) {
                if let s = unscopedBucket.lookup(k) { found.append(s) }
            }
            targets = found
        }
        lock.unlock()
        for slot in targets {
            slot.hoverTarget(inside, style: nil, now: now)
        }
    }
}

private final class ScrollTargetBox {
    var path: String
    init(_ path: String) { self.path = path }
}

private func buildScrollBarTrack<State>(
    slot: ScrollBarLiveSlot,
    style: KitScrollBarStyle,
    trackKey: String,
    targetBox: ScrollTargetBox,
    jumps: Bool
) -> El<State> {
    let gatedOverlay = style.overlay && !(style.gutter && !style.inside)
    let thumb: El<State> = el()
        .key(style.thumbKey)
        // The painted pill must never block its sibling press surfaces,
        // or a button under an overlay that is just beginning to fade in.
        .inert(gatedOverlay)
        .rounded(style.resolvedThumbRadius)
        .bg(style.thumbColor)
        .absolute(x: 0, y: 0)
        .liveRect(slot.liveThumb.smooth(style.tintSpring))
        .liveFill(slot.liveFill.smooth(style.tintSpring))

    let thumbSlot: El<State> = el()
        .key("thumb-slot")
        .absolute(x: 0, y: 0)
        .liveRect(slot.liveSlot.smooth(style.tintSpring))
        .child(thumb)

    func scrollTargetOffset(slot: ScrollBarLiveSlot, axisValue: Float) -> Vec2 {
        let cur = slot.currentScrollOffset()
        return style.horizontal ? Vec2(axisValue, cur.y) : Vec2(cur.x, axisValue)
    }

    func attachDragHandlers(_ target: El<State>) -> El<State> {
        target
            .onDrag { _, d, tx in
                slot.noteNow(tx.clock)
                let trackDims = (style.thumbOnly || d.size.x <= 0 || d.size.y <= 0)
                    ? slot.liveTrackSize()
                    : d.size
                let along = style.horizontal ? d.local.x : d.local.y
                // The repeat deadline belongs to the active drag. A pointer
                // callback runs before that drag exists and cannot arm it.
                if d.phase == .down {
                    let trackSpan = max(
                        style.minThumb,
                        style.horizontal ? trackDims.x : trackDims.y
                    )
                    let result = slot.pointerDownWithResult(
                        along: along,
                        windowPoint: d.window,
                        trackLength: trackSpan,
                        trackSize: trackDims,
                        altPressed: d.mods.alt,
                        shiftPressed: d.mods.shift,
                        jumpPreference: jumps,
                        style: style,
                        now: tx.clock
                    )
                    switch result {
                    case .page(let toward):
                        if let page = slot.pageOffset(toward: toward, style: style) {
                            tx.scrollBarTo(targetBox.path, offset: scrollTargetOffset(slot: slot, axisValue: page))
                        }
                        tx.dragRepeatAfter(ScrollBarMetrics.pageDelay)
                        tx.liveOnly()
                    case .arrow(let toward):
                        if let step = slot.arrowStep(toward: toward, style: style) {
                            tx.scrollBarTo(targetBox.path, offset: scrollTargetOffset(slot: slot, axisValue: step))
                        }
                        tx.dragRepeatAfter(ScrollBarMetrics.pageDelay)
                        tx.liveOnly()
                    case .jump(let nextOffset):
                        tx.scrollBarTo(targetBox.path, offset: scrollTargetOffset(slot: slot, axisValue: nextOffset))
                        tx.liveOnly()
                    case .grabThumb:
                        tx.liveOnly()
                    }
                    return
                }
                if tx.isDragRepeat {
                    let trackSpan = max(
                        style.minThumb,
                        style.horizontal ? trackDims.x : trackDims.y
                    )
                    // Paging and line stepping go on while held: pages until the thumb reaches the
                    // pointer, steps while the pointer stays over the arrow button.
                    switch slot.pressTracker.activePress {
                    case .pages?:
                        tx.dragRepeatAfter(ScrollBarMetrics.pageInterval)
                        if let nextPage = slot.repeatPage(along: along, trackLength: trackSpan, style: style) {
                            tx.scrollBarTo(targetBox.path, offset: scrollTargetOffset(slot: slot, axisValue: nextPage))
                        }
                    case .arrow?:
                        tx.dragRepeatAfter(ScrollBarMetrics.pageInterval)
                        if let nextStep = slot.repeatArrow(local: d.local, trackSize: trackDims, style: style) {
                            tx.scrollBarTo(targetBox.path, offset: scrollTargetOffset(slot: slot, axisValue: nextStep))
                        }
                    case .thumb?, nil:
                        break
                    }
                } else if let nextOffset = slot.dragIfThumb(along: along, windowPoint: d.window, trackSize: trackDims, style: style) {
                    tx.scrollBarTo(targetBox.path, offset: scrollTargetOffset(slot: slot, axisValue: nextOffset))
                }
                tx.liveOnly()
            }
            .onDragEnd { _, _, tx in
                slot.noteNow(tx.clock)
                slot.release(style: style, now: tx.clock)
                tx.liveOnly()
            }
    }

    func interactive(_ element: El<State>) -> El<State> {
        guard gatedOverlay else { return attachDragHandlers(element) }
        let bounds = style.thumbOnly ? slot.liveSlotHit.smooth(style.tintSpring) : slot.liveTrackHit.binding
        let instant = Anim<Float>.instant
        let main: El<State> = el().key("press-strip").absolute(x: 0, y: 0)
            .liveRect(bounds)
            .liveOpacity(slot.liveHit.smoothWith(instant).restWith(instant))
        var host = element.child(attachDragHandlers(main))
        if style.revealHitDelay > 0 {
            let hover: El<State> = el().key("press-hover").absolute(x: 0, y: 0)
                .liveRect(bounds)
                .liveOpacity(slot.liveHoverHit.smoothWith(instant.delay(style.revealHitDelay)).restWith(instant))
            host = host.child(attachDragHandlers(hover))
        }
        return host
    }

    let wiredThumbSlot = style.thumbOnly ? interactive(thumbSlot) : thumbSlot
    var baseTrack: El<State> = el()
        .key(trackKey)
        .rounded(style.trackRadius)
        .absolute(x: 0, y: 0)
        .liveRect(slot.liveTrack.binding)
        .liveOpacity(slot.liveOpacity.smoothWith(style.enterAnim).restWith(style.leaveAnim))
        .a11yHidden()
        .wheelScrolls(targetBox.path)

    if style.trackColor != nil || style.trackHoverColor != nil {
        baseTrack = baseTrack.liveFill(slot.liveTrackFill.smooth(style.tintSpring))
    }
    if style.trackBorderColor != nil {
        baseTrack = style.applyTrackBorder(baseTrack).liveBorder(slot.liveTrackBorder.binding)
    }
    if style.arrow > 0.0 {
        let (startIcon, endIcon) = style.horizontal
            ? (ScrollBarArrowIcons.left, ScrollBarArrowIcons.right)
            : (ScrollBarArrowIcons.up, ScrollBarArrowIcons.down)
        var start: El<State> = icon(startIcon, size: style.arrow)
            .key("arrow-start")
            .absolute(x: 0, y: 0)
            .liveRect(slot.liveArrowStart.binding)
            .liveFill(slot.liveArrowStartFill.smooth(style.tintSpring))
            .liveTextColor(slot.liveArrowStartInk.smooth(style.tintSpring))
        var end: El<State> = icon(endIcon, size: style.arrow)
            .key("arrow-end")
            .absolute(x: 0, y: 0)
            .liveRect(slot.liveArrowEnd.binding)
            .liveFill(slot.liveArrowEndFill.smooth(style.tintSpring))
            .liveTextColor(slot.liveArrowEndInk.smooth(style.tintSpring))
        if style.horizontal {
            start = start.mirrorInRtl()
            end = end.mirrorInRtl()
        }
        baseTrack = baseTrack.child(start).child(end)
    }

    return (style.thumbOnly ? baseTrack : interactive(baseTrack))
        .child(wiredThumbSlot)
}

extension Kit {
    /// Renders an interactive standalone scrollbar strip using `KitScrollBarStyle` math.
    public func styledScrollBar<State>(
        _ style: KitScrollBarStyle,
        metrics: ScrollAxisMetrics,
        hovered: Bool = false,
        held: Bool = false,
        visible: Bool = true,
        onJump: ((inout State, Float, inout Tx) -> Void)? = nil
    ) -> El<State> {
        let (trackLen, shows) = ScrollBarMath.trackLength(
            for: metrics,
            startInset: style.trackStartInset,
            endInset: style.trackEndInset,
            minThumb: style.minThumb,
            topOffset: style.topOffset
        )
        let effectiveLen = max(trackLen, max(0, metrics.viewport - style.topOffset - style.trackStartInset - style.trackEndInset))
        let (rawStart, rawLen) = ScrollBarMath.thumbAlong(
            metrics,
            trackLength: effectiveLen,
            minThumb: style.minThumb,
            devicePixels: style.devicePixels,
            scale: style.scale
        )
        let (thumbStart, thumbLen) = style.pillExtent(start: rawStart, length: rawLen)
        let activeWidth = (hovered || held) ? style.hoverWidth : style.width
        let thumbFill = held ? (style.thumbPressColor ?? style.thumbHoverColor)
            : (hovered ? style.thumbHoverColor : style.thumbColor)
        let strip = style.resolvedStripWidth
        let showOpacity: Float = (shows && (style.alwaysVisible || visible || hovered || held)) ? 1.0 : 0.0

        var thumbEl: El<State> = el()
            .key(style.thumbKey)
            .rounded(style.thumbRadius)
            .bg(thumbFill)
            .opacity(showOpacity)

        var trackEl: El<State> = el()
            .key(style.key)
            .rounded(style.trackRadius)

        if let trackColor = (hovered || held) ? (style.trackHoverColor ?? style.trackColor) : style.trackColor {
            trackEl = trackEl.bg(trackColor)
        }
        trackEl = style.applyTrackBorder(trackEl)

        if style.horizontal {
            let yOffset = max(0, strip - style.edgeInset - activeWidth)
            thumbEl = thumbEl
                .w(thumbLen)
                .h(activeWidth)
                .absolute(x: style.topOffset + style.trackStartInset + thumbStart, y: yOffset)
            trackEl = trackEl
                .w(metrics.viewport)
                .h(strip)
        } else {
            let xOffset = max(0, strip - style.edgeInset - activeWidth)
            thumbEl = thumbEl
                .w(activeWidth)
                .h(thumbLen)
                .absolute(x: xOffset, y: style.topOffset + style.trackStartInset + thumbStart)
            trackEl = trackEl
                .w(strip)
                .h(metrics.viewport)
        }

        if let onJump {
            trackEl = trackEl.onDrag { s, d, tx in
                guard effectiveLen > 0, metrics.maxScroll > 0 else { return }
                let along = style.horizontal
                    ? (d.local.x - style.topOffset - style.trackStartInset)
                    : (d.local.y - style.topOffset - style.trackStartInset)
                let nextOffset = ScrollBarMath.turnedOffset(
                    pointerAlongTrack: along,
                    grab: thumbLen * 0.5,
                    trackLength: effectiveLen,
                    thumbLength: thumbLen,
                    maxScroll: metrics.maxScroll,
                    currentOffset: metrics.offset
                )
                onJump(&s, nextOffset, &tx)
            }
        }

        return trackEl.child(thumbEl)
    }
}

extension KitScrollBarStyle {
    /// Wrap a viewport whose width and height are determined by its parent.
    /// Inside tracks pin all four edges. Gutter tracks participate in flex
    /// layout so wrapper padding can continue to reserve space for the bar.
    /// For a viewport sized by its content, use El.scrollBarStyled instead.
    public func fillViewport<State>(
        _ viewport: El<State>, file: String = #fileID,
        line: UInt = #line, column: UInt = #column
    ) -> El<State> {
        viewport.attachScrollBar(self, fill: true, file: file, line: line, column: column)
    }
}

extension El {
    /// Attaches a RuneKit overlay scrollbar container around a scrollable viewport element (`El::scroll_bar`).
    public func scrollBar(
        _ kit: Kit,
        viewportKey: String = "scroll",
        file: String = #fileID,
        line: UInt = #line,
        column: UInt = #column
    ) -> El<State> {
        scrollBarStyled(.fromKit(kit), viewportKey: viewportKey, file: file, line: line, column: column)
    }

    /// Attaches a styled scrollbar track/thumb pair overlaid along the scrollable viewport edge
    /// (`El::scroll_bar_styled`), path-scoped via `El.bindPath` (`#1799`) so two panes sharing a
    /// local viewport key stay completely independent.
    public func scrollBarStyled(
        _ style: KitScrollBarStyle,
        viewportKey: String = "scroll",
        file: String = #fileID,
        line: UInt = #line,
        column: UInt = #column
    ) -> El<State> {
        attachScrollBar(style, fill: false, file: file, line: line, column: column)
    }

    /// Swift retains a unique track key for pointer routing. The portable
    /// popup path gives its area that name and scopes the track below it.
    internal func popupScrollBar(_ kit: Kit, area: String) -> El<State> {
        attachScrollBar(.fromKit(kit).key(area), fill: false, file: #fileID, line: #line,
                        column: #column, popup: true).traceKey(area)
    }

    fileprivate func attachScrollBar(
        _ style: KitScrollBarStyle, fill: Bool, file: String, line: UInt, column: UInt, popup: Bool = false
    ) -> El<State> {
        let overlay = style.resolvedOverlay()
        let jumps = Rune.systemScrollerJumps()
        var effectiveStyle = style
        effectiveStyle.overlay = overlay

        let savedSticky = self.layout.sticky
        let savedSelf = self
        var (area, resolvedKey, outer, inner) = self.wrapScrollArea(file: file, line: line, column: column)
        let legacyAlias = "\(effectiveStyle.key)::\(area)::\(effectiveStyle.horizontal ? "x" : "y")"
        let scopeObj = MemoScope.activeCacheObject
        let targetBox = ScrollTargetBox("\(area)/\(resolvedKey)")

        outer.layout.sticky = savedSticky
        inner.layout.sticky = nil
        outer.layout.minWidth = (savedSelf.layout.scrollAxes.contains(.horizontal) && savedSelf.layout.minWidth == .auto)
            ? .points(0)
            : savedSelf.layout.minWidth
        outer.layout.minHeight = (savedSelf.layout.scrollAxes.contains(.vertical) && savedSelf.layout.minHeight == .auto)
            ? .points(0)
            : savedSelf.layout.minHeight
        if fill && !style.gutter {
            inner = inner.pin(top: 0, right: 0, bottom: 0, left: 0)
        } else {
            inner.layout.width = .fraction(1.0)
        }

        let nativeChrome = effectiveStyle.isCertifiedVerticalNative
        let observed = nativeChrome ? inner : inner.chainScrollOffset { _ in }
        let boundInner = observed
            .bindPath { [weak scopeObj] viewportPath, bind in
                let runtimeId = currentRuntimeId() ?? 0
                let areaPath: String
                if let slash = viewportPath.lastIndex(of: "/") {
                    areaPath = String(viewportPath[..<slash])
                } else {
                    areaPath = ""
                }
                targetBox.path = viewportPath
                let slot = ScrollBarLiveStore.shared.slotByPath(
                    runtimeId: runtimeId,
                    areaPath: areaPath,
                    style: effectiveStyle,
                    corner: 0.0,
                    legacyAliasKey: legacyAlias,
                    viewportKey: resolvedKey,
                    scope: scopeObj,
                    syncStyleNow: false
                )
                if nativeChrome {
                    bind.nativeScrollChrome(NativeBarChromeDriver(slot: slot, style: effectiveStyle, overlay: overlay))
                } else {
                    bind.onScrollOffset { pos in
                        slot.updateFromScrollPos(pos, style: effectiveStyle, corner: 0.0, resolvedOverlay: overlay)
                    }
                }
            }

        return outer
            .bindPath { [weak scopeObj] areaPath, bind in
                let runtimeId = currentRuntimeId() ?? 0
                let slot = ScrollBarLiveStore.shared.slotByPath(
                    runtimeId: runtimeId,
                    areaPath: areaPath,
                    style: effectiveStyle,
                    corner: 0.0,
                    legacyAliasKey: legacyAlias,
                    viewportKey: resolvedKey,
                    scope: scopeObj,
                    syncStyleNow: true
                )
                targetBox.path = "\(areaPath)/@\(resolvedKey)"
                let track: El<State> = buildScrollBarTrack(
                    slot: slot,
                    style: effectiveStyle,
                    trackKey: effectiveStyle.key,
                    targetBox: targetBox,
                    jumps: jumps
                )
                bind.onPointerMoveAny { p, tx in
                    tx.liveOnly()
                    slot.noteNow(tx.clock)
                    slot.pointer(localPoint: Vec2(p.x, p.y), windowPoint: Vec2(p.windowX, p.windowY), style: effectiveStyle, now: tx.clock)
                }
                bind.onHoverChangeAny { inside, tx in
                    tx.liveOnly()
                    slot.noteNow(tx.clock)
                    slot.areaHover(inside, style: effectiveStyle, now: tx.clock)
                }
                bind.child(popup ? track.traceKey("scroll-bar") : track)
            }
            .child(boundInner)
    }

    /// Attaches both a vertical scroll bar (end edge) and a horizontal scroll bar (bottom edge)
    /// to an `El.scrollXY` viewport using `KitScrollBarStyle.fromKit(kit)` (`El::scroll_bars_xy`, `#1971`).
    public func scrollBarsXY(
        _ kit: Kit,
        viewportKey: String = "scroll",
        file: String = #fileID,
        line: UInt = #line,
        column: UInt = #column
    ) -> El<State> {
        let style = KitScrollBarStyle.fromKit(kit)
        return scrollBarsXYStyled(vertical: style, horizontal: style.horizontal(), viewportKey: viewportKey, file: file, line: line, column: column)
    }

    /// Attaches vertical and horizontal scroll bars with explicit styles and automatic bottom-end
    /// corner clearance when both axes overflow simultaneously (`El::scroll_bars_xy_styled`, `#1971`).
    public func scrollBarsXYStyled(
        vertical: KitScrollBarStyle,
        horizontal: KitScrollBarStyle,
        viewportKey: String = "scroll",
        file: String = #fileID,
        line: UInt = #line,
        column: UInt = #column
    ) -> El<State> {
        var vStyle = vertical
        var hStyle = horizontal
        vStyle.horizontal = false
        hStyle.horizontal = true
        let vOverlay = vStyle.resolvedOverlay()
        let hOverlay = hStyle.resolvedOverlay()
        vStyle.overlay = vOverlay
        hStyle.overlay = hOverlay
        let jumps = Rune.systemScrollerJumps()

        let savedSticky = self.layout.sticky
        let savedSelf = self
        var (area, resolvedKey, outer, inner) = self.wrapScrollArea(file: file, line: line, column: column)
        let vLegacyAlias = "\(vStyle.key)::\(area)::y"
        let hTrackKey = hStyle.key == "scroll-bar" ? "scroll-bar-x" : hStyle.key
        let hLegacyAlias = "\(hTrackKey)::\(area)::x"
        let scopeObj = MemoScope.activeCacheObject
        let targetBox = ScrollTargetBox("\(area)/\(resolvedKey)")

        outer.layout.sticky = savedSticky
        inner.layout.sticky = nil
        outer.layout.minWidth = (savedSelf.layout.scrollAxes.contains(.horizontal) && savedSelf.layout.minWidth == .auto)
            ? .points(0)
            : savedSelf.layout.minWidth
        outer.layout.minHeight = (savedSelf.layout.scrollAxes.contains(.vertical) && savedSelf.layout.minHeight == .auto)
            ? .points(0)
            : savedSelf.layout.minHeight
        inner.layout.width = .fraction(1.0)

        let boundInner = inner
            .chainScrollOffset { _ in }
            .bindPath { [weak scopeObj] viewportPath, bind in
                let runtimeId = currentRuntimeId() ?? 0
                let areaPath: String
                if let slash = viewportPath.lastIndex(of: "/") {
                    areaPath = String(viewportPath[..<slash])
                } else {
                    areaPath = ""
                }
                targetBox.path = viewportPath
                let vSlot = ScrollBarLiveStore.shared.slotByPath(
                    runtimeId: runtimeId,
                    areaPath: areaPath,
                    style: vStyle,
                    legacyAliasKey: vLegacyAlias,
                    viewportKey: resolvedKey,
                    scope: scopeObj,
                    syncStyleNow: false
                )
                let hSlot = ScrollBarLiveStore.shared.slotByPath(
                    runtimeId: runtimeId,
                    areaPath: "\(areaPath)#x",
                    style: hStyle,
                    legacyAliasKey: hLegacyAlias,
                    viewportKey: resolvedKey,
                    scope: scopeObj,
                    syncStyleNow: false
                )
                bind.onScrollOffset { pos in
                    let (cv, ch) = ScrollBarMath.resolveCorners(
                        pos: pos,
                        vertical: vSlot.currentStyle,
                        horizontal: hSlot.currentStyle
                    )
                    vSlot.updateFromScrollPos(pos, style: vStyle, corner: cv, resolvedOverlay: vOverlay)
                    hSlot.updateFromScrollPos(pos, style: hStyle, corner: ch, resolvedOverlay: hOverlay)
                }
            }

        return outer
            .bindPath { [weak scopeObj] areaPath, bind in
                let runtimeId = currentRuntimeId() ?? 0
                let vSlot = ScrollBarLiveStore.shared.slotByPath(
                    runtimeId: runtimeId,
                    areaPath: areaPath,
                    style: vStyle,
                    legacyAliasKey: vLegacyAlias,
                    viewportKey: resolvedKey,
                    scope: scopeObj,
                    syncStyleNow: false
                )
                let hSlot = ScrollBarLiveStore.shared.slotByPath(
                    runtimeId: runtimeId,
                    areaPath: "\(areaPath)#x",
                    style: hStyle,
                    legacyAliasKey: hLegacyAlias,
                    viewportKey: resolvedKey,
                    scope: scopeObj,
                    syncStyleNow: false
                )
                let (cv, ch) = ScrollBarMath.resolveCorners(pos: vSlot.currentScrollPos, vertical: vStyle, horizontal: hStyle)
                vSlot.syncStyle(vStyle, corner: cv)
                hSlot.syncStyle(hStyle, corner: ch)
                targetBox.path = "\(areaPath)/@\(resolvedKey)"
                let vTrack: El<State> = buildScrollBarTrack(
                    slot: vSlot,
                    style: vStyle,
                    trackKey: vStyle.key,
                    targetBox: targetBox,
                    jumps: jumps
                )
                let hTrack: El<State> = buildScrollBarTrack(
                    slot: hSlot,
                    style: hStyle,
                    trackKey: hTrackKey,
                    targetBox: targetBox,
                    jumps: jumps
                )
                bind.onPointerMoveAny { p, tx in
                    tx.liveOnly()
                    let now = tx.clock
                    let localPt = Vec2(p.x, p.y)
                    let windowPt = Vec2(p.windowX, p.windowY)
                    vSlot.noteNow(now)
                    hSlot.noteNow(now)
                    vSlot.pointer(localPoint: localPt, windowPoint: windowPt, style: vStyle, now: now)
                    hSlot.pointer(localPoint: localPt, windowPoint: windowPt, style: hStyle, now: now)
                }
                bind.onHoverChangeAny { inside, tx in
                    tx.liveOnly()
                    let now = tx.clock
                    vSlot.noteNow(now)
                    hSlot.noteNow(now)
                    vSlot.areaHover(inside, style: vStyle, now: now)
                    hSlot.areaHover(inside, style: hStyle, now: now)
                }
                bind.child(vTrack)
                bind.child(hTrack)
            }
            .child(boundInner)
    }

    /// Marks an element as an edge hover target for an overlay scrollbar (`El::scroll_bar_hover`),
    /// path-scoped to the nearest matching scrollbar in this subtree or ancestors (`#1799`).
    public func scrollBarHover(_ viewportKey: String) -> El<State> {
        let keyedAreaSeg = "@\(viewportKey)-scroll-area"
        let plainAreaSeg = "\(viewportKey)-scroll-area"
        let scopeObj = MemoScope.activeCacheObject
        return self.bindPath { [weak scopeObj] scopePath, bind in
            let runtimeId = currentRuntimeId() ?? 0
            bind.onHoverChangeAny { inside, tx in
                tx.liveOnly()
                let now = tx.clock
                let targets = ScrollBarLiveStore.shared.slotsForHover(
                    runtimeId: runtimeId,
                    scopePath: scopePath,
                    areaSegments: (keyedAreaSeg, plainAreaSeg),
                    viewportKey: viewportKey,
                    fallbackScope: scopeObj
                )
                for slot in targets {
                    slot.noteNow(now)
                    slot.hoverTarget(inside, style: nil, now: now)
                }
            }
        }
    }
}
