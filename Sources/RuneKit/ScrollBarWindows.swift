import Foundation
import Rune
import RuneMotion

// MARK: - Windows 11 scroll bar (`scroll_bar/style.rs`, upstream 5aeff50b6)

extension ScrollBarMetrics {
    /// Windows 11 (`SysListView32`) scroll bar metrics at 100% scale: a 17 pt strip with 17 pt
    /// arrow buttons at each end, a centred 6 pt thumb at least 17 pt long with 2 pt rounded
    /// corners (`WINDOWS_STRIP`, `WINDOWS_ARROW`, `WINDOWS_THUMB`, `WINDOWS_MIN_THUMB`,
    /// `WINDOWS_RADIUS`).
    public static let windowsStrip: Float = 17.0
    public static let windowsArrow: Float = 17.0
    public static let windowsThumb: Float = 6.0
    public static let windowsMinThumb: Float = 17.0
    public static let windowsRadius: Float = 2.0
    /// 40 pt line steps on arrow presses, matching Chromium's `kPixelsPerLineStep` (`ARROW_STEP`).
    public static let arrowStep: Float = 40.0
}

/// Colours for end arrow buttons when a style draws them, such as `KitScrollBarStyle.windows`
/// (`scroll_bar/style.rs::ArrowColors`).
public struct ScrollBarArrowColors: Sendable, Equatable {
    public var ink: Color
    public var inkHover: Color
    public var inkPress: Color?
    public var hover: Color
    public var press: Color

    public init(ink: Color, inkHover: Color, inkPress: Color? = nil, hover: Color, press: Color) {
        self.ink = ink
        self.inkHover = inkHover
        self.inkPress = inkPress
        self.hover = hover
        self.press = press
    }
}

/// Which end arrow button (if any) the pointer currently hovers (`scroll_bar/bar.rs::ArrowHit`).
public enum ScrollBarArrowHit: Sendable, Equatable {
    case none
    case start
    case end
}

/// The end arrow glyphs a `KitScrollBarStyle.windows` bar draws (`ARROW_UP`, `ARROW_DOWN`,
/// `ARROW_LEFT`, `ARROW_RIGHT`; `kit-scroll-arrow-*`), in a 17 point view box.
public enum ScrollBarArrowIcons {
    public static let up = SVGIcon(viewBox: 17.0, body: #"<path d="M8.5 6.25L12 10.25H5L8.5 6.25Z" fill="currentColor"/>"#)
    public static let down = SVGIcon(viewBox: 17.0, body: #"<path d="M5 6.75H12L8.5 10.75L5 6.75Z" fill="currentColor"/>"#)
    public static let left = SVGIcon(viewBox: 17.0, body: #"<path d="M6.25 8.5L10.25 5V12L6.25 8.5Z" fill="currentColor"/>"#)
    public static let right = SVGIcon(viewBox: 17.0, body: #"<path d="M6.75 5L10.75 8.5L6.75 12V5Z" fill="currentColor"/>"#)
}

extension KitScrollBarStyle {
    /// Windows 11's scroll bar (`SysListView32`): an always-shown 17 point strip with a 17 point
    /// arrow button at each end, a centred 6 point thumb at least 17 points long with 2 point
    /// rounded corners, repeating track paging, 40 point arrow line steps, and Shift+click jump.
    /// Pair with `horizontal()` or `El.scrollBarsXYStyled(vertical:horizontal:)` for sideways bars
    /// (`ScrollBarStyle::windows`, `WINDOWS_TRACK`).
    public static func windows(_ kit: Kit) -> KitScrollBarStyle {
        var s = KitScrollBarStyle(
            thumbColor: kit.c.iconMuted,
            thumbHoverColor: kit.c.iconBase,
            trackColor: kit.c.layer02
        )
        s.arrows = ScrollBarArrowColors(
            ink: kit.c.iconMuted,
            inkHover: kit.c.iconBase,
            hover: kit.c.hover,
            press: kit.c.pressed
        )
        s.stripWidth = ScrollBarMetrics.windowsStrip
        s.edgeInset = 0.0
        s.trackStartInset = 0.0
        s.trackEndInset = 0.0
        s.minThumb = ScrollBarMetrics.windowsMinThumb
        s.border = 0.0
        s.arrow = ScrollBarMetrics.windowsArrow
        s.centered = true
        s.thumbRadius = ScrollBarMetrics.windowsRadius
        s.shiftJumps = true
        s.showMode = .always
        s.overlay = false
        s.gutter = false
        s.inside = false
        s.thumbOnly = false
        s.areaReveals = false
        s.targeted = false
        s.scrollOnly = false
        s.topOffset = 0.0
        s.endOffset = 0.0
        s.holdDuration = ScrollBarMetrics.fadeDelay
        s.enterSpring = .none
        s.leaveSpring = .none
        s.enterAnim = .instant
        s.leaveAnim = .instant
        s.tintSpring = ScrollBarMetrics.widenSpring
        s.trackRadius = 0.0
        s.width = ScrollBarMetrics.windowsThumb
        s.hoverWidth = ScrollBarMetrics.windowsThumb
        guard let highlight = kit.forced else { return s }
        return s.systemContrast(SystemContrast(
            window: kit.c.bgBase, text: kit.c.textBase, highlight: highlight, highlightText: kit.c.textContrast,
            disabled: kit.c.textFaint, button: kit.c.bgBase, buttonText: kit.c.textBase, link: highlight
        ))
    }

    /// Corner radius for the thumb element: the style's explicit radius capped at a full pill
    /// (`widestThumb / 2`) (`ScrollBarStyle::thumb_radius`).
    public var resolvedThumbRadius: Float {
        let half = widestThumb / 2.0
        return min(thumbRadius, half)
    }

    /// Length of the whole strip (thumb track plus both end arrow buttons) for a thumb track of
    /// `trackLength`.
    public func stripLength(trackLength: Float) -> Float {
        trackLength + 2.0 * arrow
    }

    /// Whether a track press jumps with Shift (Windows, `KitScrollBarStyle.windows`) rather than
    /// Option/Alt elsewhere.
    public var jumpsWithShift: Bool {
        #if os(Windows)
        return true
        #else
        return shiftJumps
        #endif
    }
}

public extension KitScrollBarStyle {
    private func mapArrows(_ configure: (inout ScrollBarArrowColors) -> Void) -> Self {
        guard var colors = arrows else { return self }
        configure(&colors)
        var copy = self
        copy.arrows = colors
        return copy
    }

    func arrowInk(_ color: Color) -> Self { mapArrows { $0.ink = color } }
    func arrowInkHover(_ color: Color) -> Self { mapArrows { $0.inkHover = color } }
    func arrowInkPress(_ color: Color) -> Self { mapArrows { $0.inkPress = color } }
    func arrowHover(_ color: Color) -> Self { mapArrows { $0.hover = color } }
    func arrowPress(_ color: Color) -> Self { mapArrows { $0.press = color } }

    /// Apply the platform palette to every visible part. Following overrides
    /// can customize individual slots. Arrowless styles remain arrowless.
    func systemContrast(_ palette: SystemContrast?) -> Self {
        guard let palette else { return self }
        var result = thumb(palette.buttonText).thumbHover(palette.highlight)
            .thumbPress(palette.highlight).track(palette.window).trackBorder(1, palette.buttonText)
        result.trackHoverColor = nil
        return result.mapArrows {
            $0.ink = palette.buttonText
            $0.inkHover = palette.highlightText
            $0.inkPress = palette.button
            $0.hover = palette.highlight
            $0.press = palette.buttonText
        }
    }
}
