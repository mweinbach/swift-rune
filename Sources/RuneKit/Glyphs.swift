import Foundation
import Rune

/// Additional built-in vector glyphs matching `rune_kit::glyphs`.
extension KitIcons {
    public static let mic = SVGIcon(
        viewBox: 16,
        paths: [
            "M5.5 4A2.5 2.5 0 0 1 10.5 4V7A2.5 2.5 0 0 1 5.5 7Z",
            "M3.5 7V7.5A4.5 4.5 0 0 0 12.5 7.5V7M8 12V14.5M5.5 14.5H10.5",
        ],
        strokeWidth: 1.0
    )

    public static let keyboard = SVGIcon(
        viewBox: 16,
        paths: [
            "M3 3.5H13A1.5 1.5 0 0 1 14.5 5V11A1.5 1.5 0 0 1 13 12.5H3A1.5 1.5 0 0 1 1.5 11V5A1.5 1.5 0 0 1 3 3.5Z",
            "M4.5 6.5H5.5M7.5 6.5H8.5M10.5 6.5H11.5M5.5 9.5H10.5",
        ],
        strokeWidth: 1.0
    )

    public static let cursorText = SVGIcon(
        viewBox: 16,
        paths: [
            "M5.5 2.5H10.5M8 2.5V13.5M5.5 13.5H10.5",
        ],
        strokeWidth: 1.0
    )

    public static let sparkle = SVGIcon(
        viewBox: 16,
        paths: [
            "M8 1.5Q10 6 14.5 8Q10 10 8 14.5Q6 10 1.5 8Q6 6 8 1.5Z",
        ],
        strokeWidth: 1.0
    )

    public static let star = SVGIcon(
        viewBox: 16,
        paths: [
            "M8 2.1L9.7 6.25L14.18 6.59L10.76 9.5L11.82 13.86L8 11.5L4.18 13.86L5.24 9.5L1.82 6.59L6.3 6.25Z",
        ],
        strokeWidth: 1.0
    )

    public static let starFilled = SVGIcon(
        viewBox: 16,
        paths: [
            "M8 2.1L9.7 6.25L14.18 6.59L10.76 9.5L11.82 13.86L8 11.5L4.18 13.86L5.24 9.5L1.82 6.59L6.3 6.25Z",
        ],
        strokeWidth: nil
    )

    public static let folderOpen = SVGIcon(
        viewBox: 16,
        paths: [
            "M1.5 13.5V3.5H6L7.5 5H13.5V7.5",
            "M1.5 13.5L3.5 7.5H15L13 13.5H1.5Z",
        ],
        strokeWidth: 1.0
    )

    public static let fileCode = SVGIcon(
        viewBox: 16,
        paths: [
            "M3.5 1.5H9.5L12.5 4.5V14.5H3.5V1.5Z",
            "M9.5 1.5V4.5H12.5",
            "M7 8L5.5 9.75L7 11.5M9 8L10.5 9.75L9 11.5",
        ],
        strokeWidth: 1.0
    )

    public static let fileText = SVGIcon(
        viewBox: 16,
        paths: [
            "M3.5 1.5H9.5L12.5 4.5V14.5H3.5V1.5Z",
            "M9.5 1.5V4.5H12.5",
            "M5.5 8.5H10.5M5.5 10.5H10.5M5.5 12.5H8.5",
        ],
        strokeWidth: 1.0
    )

    public static let fileImage = SVGIcon(
        viewBox: 16,
        paths: [
            "M3.5 1.5H9.5L12.5 4.5V14.5H3.5V1.5Z",
            "M9.5 1.5V4.5H12.5",
            "M6 7.5A0.5 0.5 0 1 0 7 7.5A0.5 0.5 0 1 0 6 7.5Z",
            "M3.5 12.5L6.5 9.5L8 11L9.5 9.5L12.5 12.5",
        ],
        strokeWidth: 1.0
    )

    /// An eyedropper (`rune_kit::glyphs::EYEDROPPER`).
    public static let eyedropper = SVGIcon(
        viewBox: 16,
        paths: [
            "M9.5 4.5L11.5 6.5M8.5 5.5L10.5 7.5L4.5 13.5H2.5V11.5L8.5 5.5Z",
            "M9.5 4.5L11 3C11.8 2.2 13 2.2 13.6 2.9C14.3 3.5 14.3 4.7 13.5 5.5L12 7",
        ],
        strokeWidth: 1.0,
        body: #"<path d="M9.5 4.5L11.5 6.5M8.5 5.5L10.5 7.5L4.5 13.5H2.5V11.5L8.5 5.5Z" stroke="currentColor" stroke-linejoin="round"/><path d="M9.5 4.5L11 3C11.8 2.2 13 2.2 13.6 2.9C14.3 3.5 14.3 4.7 13.5 5.5L12 7" stroke="currentColor" stroke-linejoin="round"/>"#
    )

    /// A clock face (`rune_kit::glyphs::CLOCK`). Not a `Glyphs` slot.
    public static let clock = SVGIcon(
        viewBox: 16,
        paths: [
            "M2 8A6 6 0 1 0 14 8A6 6 0 1 0 2 8Z",
            "M8 4.5V8L10.5 9.5",
        ],
        strokeWidth: 1.0,
        body: #"<circle cx="8" cy="8" r="6" stroke="currentColor"/><path d="M8 4.5V8L10.5 9.5" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    /// A calendar page (`rune_kit::glyphs::CALENDAR`). Not a `Glyphs` slot.
    public static let calendar = SVGIcon(
        viewBox: 16,
        paths: [
            "M3.5 3.5H12.5A1.5 1.5 0 0 1 14 5V12.5A1.5 1.5 0 0 1 12.5 14H3.5A1.5 1.5 0 0 1 2 12.5V5A1.5 1.5 0 0 1 3.5 3.5Z",
            "M2 6.5H14M5.5 2V4.5M10.5 2V4.5",
        ],
        strokeWidth: 1.0,
        body: #"<rect x="2" y="3.5" width="12" height="10.5" rx="1.5" stroke="currentColor"/><path d="M2 6.5H14M5.5 2V4.5M10.5 2V4.5" stroke="currentColor" stroke-linecap="round"/>"#
    )

    /// A left-pointing chevron (`rune_kit::glyphs::CHEVRON_LEFT`). Not a `Glyphs` slot.
    public static let chevronLeft = SVGIcon(
        viewBox: 16,
        paths: ["M9.5 5L6.5 8L9.5 11"],
        strokeWidth: 1.0,
        body: #"<path d="M9.5 5L6.5 8L9.5 11" stroke="currentColor" stroke-width="1" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    /// A right-pointing chevron (`rune_kit::glyphs::CHEVRON_RIGHT`). Not a `Glyphs` slot.
    /// Named `chevronRightThin` because `KitIcons.chevronRight` is an older Swift-only 1.8-stroke glyph.
    public static let chevronRightThin = SVGIcon(
        viewBox: 16,
        paths: ["M6.5 5L9.5 8L6.5 11"],
        strokeWidth: 1.0,
        body: #"<path d="M6.5 5L9.5 8L6.5 11" stroke="currentColor" stroke-width="1" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    /// Double left-pointing chevrons, previous year (`rune_kit::glyphs::CHEVRONS_LEFT`). Not a `Glyphs` slot.
    public static let chevronsLeft = SVGIcon(
        viewBox: 16,
        paths: ["M8.5 5L5.5 8L8.5 11M11.5 5L8.5 8L11.5 11"],
        strokeWidth: 1.0,
        body: #"<path d="M8.5 5L5.5 8L8.5 11M11.5 5L8.5 8L11.5 11" stroke="currentColor" stroke-width="1" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    /// Double right-pointing chevrons, next year (`rune_kit::glyphs::CHEVRONS_RIGHT`). Not a `Glyphs` slot.
    public static let chevronsRight = SVGIcon(
        viewBox: 16,
        paths: ["M4.5 5L7.5 8L4.5 11M7.5 5L10.5 8L7.5 11"],
        strokeWidth: 1.0,
        body: #"<path d="M4.5 5L7.5 8L4.5 11M7.5 5L10.5 8L7.5 11" stroke="currentColor" stroke-width="1" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    /// Four corners, for fitting a view to its pane (`rune_kit::glyphs::FIT`).
    public static let fit = SVGIcon(
        viewBox: 16,
        paths: [
            "M2.5 6V2.5H6M10 2.5H13.5V6M13.5 10V13.5H10M6 13.5H2.5V10",
        ],
        strokeWidth: 1.0,
        body: #"<path d="M2.5 6V2.5H6M10 2.5H13.5V6M13.5 10V13.5H10M6 13.5H2.5V10" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round"/>"#
    )

    /// Window sidebar toggle icon (`rune_kit::shell::SIDEBAR`).
    public static let sidebar = SVGIcon(
        viewBox: 16,
        paths: [
            "M4 3H12A2 2 0 0 1 14 5V11A2 2 0 0 1 12 13H4A2 2 0 0 1 2 11V5A2 2 0 0 1 4 3Z",
            "M6 3.5V12.5",
        ],
        strokeWidth: 1.0
    )

    /// Window inspector toggle icon (`rune_kit::shell::INSPECTOR`).
    public static let inspector = SVGIcon(
        viewBox: 16,
        paths: [
            "M4 3H12A2 2 0 0 1 14 5V11A2 2 0 0 1 12 13H4A2 2 0 0 1 2 11V5A2 2 0 0 1 4 3Z",
            "M10 3.5V12.5",
        ],
        strokeWidth: 1.0
    )

    /// All 35 built-in glyphs matching `rune_kit::glyphs` (`tests/integration/glyphs.rs`).
    public static let allBuiltIn: [SVGIcon] = [
        check, checkSmall, chevronDown, chevronUp, caretRight, triangleDown, triangleRight,
        close, copy, search, circleX, lock, eye, eyeOff, dash, folder, folderOpen,
        file, fileCode, fileText, fileImage, mic, eyedropper, keyboard, cursorText, arrowRight,
        sparkle, star, starFilled, minus, plus, fit, calloutInfo, warning, circleCheck,
    ]
}

extension KitIcons {
    // Keep the Swift information mark for existing clients and use the circled mark
    // for notices, matching the shape of the other callout icons.
    public static let calloutInfo = SVGIcon(
        viewBox: 16,
        paths: ["M14.5 8A6.5 6.5 0 1 1 1.5 8A6.5 6.5 0 1 1 14.5 8Z", "M8 7.5V11.25M8 4.75V5.25"],
        strokeWidth: 1,
        body: #"<circle cx="8" cy="8" r="6.5" stroke="currentColor"/><path d="M8 7.5V11.25M8 4.75V5.25" stroke="currentColor" stroke-linecap="round"/>"#
    )
    public static let warning = SVGIcon(
        viewBox: 16, paths: ["M8 2.25L14.25 13.5H1.75L8 2.25Z", "M8 6.5V9.5M8 11.25V11.75"], strokeWidth: 1,
        body: #"<path d="M8 2.25L14.25 13.5H1.75L8 2.25Z" stroke="currentColor" stroke-linejoin="round"/><path d="M8 6.5V9.5M8 11.25V11.75" stroke="currentColor" stroke-linecap="round"/>"#
    )
    public static let circleCheck = SVGIcon(
        viewBox: 16,
        paths: ["M14.5 8A6.5 6.5 0 1 1 1.5 8A6.5 6.5 0 1 1 14.5 8Z", "M5.25 8.25L7.25 10.5L11 5.75"],
        strokeWidth: 1,
        body: #"<circle cx="8" cy="8" r="6.5" stroke="currentColor"/><path d="M5.25 8.25L7.25 10.5L11 5.75" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round"/>"#
    )
}
