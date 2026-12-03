import Rune

/// How `Markdown` draws an image (`![alt](src)`) when no ready picture is available
/// (`rune_kit::markdown::MissingImage`, upstream 21eaf61c6). swift-rune's Markdown has no
/// picture loader (`Markdown::images`), so every image is drawn as a missing one.
public enum MissingImage: Sendable, Equatable, Hashable, CaseIterable {
    /// Chromium's 16 pt broken-image glyph followed by the alt text (the default; nothing when
    /// alt text is empty).
    case glyph
    /// The alt text alone with no broken-image glyph and no zoom-in cursor, keeping
    /// `role(.image)`, its accessible label, and the image block's margins (nothing when alt
    /// text is empty).
    case altText
    /// Nothing drawn (`h(0)`), even when the image has alt text.
    case hidden

    /// `MissingImage::default()`.
    public static var `default`: MissingImage { .glyph }

    /// Byte written into Markdown memo digests so toggling the mode invalidates memoised blocks.
    var digestTag: UInt8 {
        switch self {
        case .glyph: 0
        case .altText: 1
        case .hidden: 2
        }
    }
}

/// The 16 pt broken-image glyph (`markdown/image.rs::BROKEN_PIXELS`): one 16x16 element, a
/// rounded picture frame drawn from Rune primitives.
/// TODO(sync): embed upstream's straight-alpha `broken-image.rgba` (16x16) via `Pixels` for a
/// pixel-exact Chromium glyph.
func markdownBrokenImageGlyph<State>(ink: Color) -> El<State> {
    el()
        .size(16, 16)
        .rounded(2)
        .border(1, ink)
        .opacity(0.55)
        .a11yHidden()
}
