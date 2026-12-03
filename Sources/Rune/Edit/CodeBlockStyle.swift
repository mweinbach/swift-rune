import Foundation

/// Visual and layout configuration for `Block.code` runs in a rich `textInput`
/// (`rune_edit::CodeBlockStyle`, `crates/rune-edit/src/model.rs`, upstream `19d4ccfee` / #3209).
///
/// Built with chaining methods so fields can grow without breaking callers. Defaults preserve
/// legacy code-block geometry (no line-number gutter, default horizontal indent, 2 pt painted
/// vertical overhang, and zero outer margin).
public struct CodeBlockStyle: Sendable, Hashable {
    /// Layout half: padding, spacing and gutter (`CodeBlockStyle::layout`).
    public private(set) var layout: CodeBlockLayout = .default
    private var lineNumberInk: Color? = nil
    private var gutterDividerInk: Color? = nil

    /// `CodeBlockStyle::DEFAULT`.
    public static let `default` = CodeBlockStyle()

    /// Default code-block configuration (no line numbers, default padding, zero outer margin)
    /// (`CodeBlockStyle::new`).
    public init() {}

    @inline(__always)
    private static func nonnegPt(_ v: Float) -> Float { v.isFinite && v > 0 ? v : 0 }

    /// Show 1-based right-aligned monospace line numbers in a left gutter inside every contiguous
    /// `Block.code` run, shifting code text, carets, selection and hit-testing past the gutter
    /// (`CodeBlockStyle::line_numbers`).
    public func lineNumbers(_ on: Bool) -> CodeBlockStyle {
        var c = self
        c.layout.lineNumbers = on
        return c
    }

    /// Inner horizontal (`padX`) and vertical (`padY`) padding in points inside each `Block.code`
    /// background rectangle. Negative or non-finite values clamp to `0` (`CodeBlockStyle::padding`).
    public func padding(_ padX: Float, _ padY: Float) -> CodeBlockStyle {
        var c = self
        c.layout.padX = Self.nonnegPt(padX)
        c.layout.padY = Self.nonnegPt(padY)
        return c
    }

    /// Outer vertical spacing (margin) in points above and below each contiguous `Block.code`
    /// block. Negative or non-finite values clamp to `0` (`CodeBlockStyle::spacing`).
    public func spacing(_ marginY: Float) -> CodeBlockStyle {
        var c = self
        c.layout.marginY = Self.nonnegPt(marginY)
        return c
    }

    /// Colour for gutter line numbers when `lineNumbers(_:)` is on. Defaults to `RichStyle.marker`
    /// or a muted text colour (`CodeBlockStyle::line_number_color`).
    public func lineNumberColor(_ color: Color) -> CodeBlockStyle {
        var c = self
        c.lineNumberInk = color
        return c
    }

    /// Colour for the 1 pt vertical gutter divider. Pass `Color.transparent` to hide it. Defaults
    /// to a muted tint of `RichStyle.quoteBar` (`CodeBlockStyle::gutter_divider`).
    public func gutterDivider(_ color: Color) -> CodeBlockStyle {
        var c = self
        c.gutterDividerInk = color
        return c
    }

    /// Whether code-block line numbers are enabled (`has_line_numbers`).
    public var hasLineNumbers: Bool { layout.lineNumbers }
    /// Configured inner horizontal padding in points; `nil` uses the default indent (`pad_x`).
    public var padX: Float? { layout.padX }
    /// Configured inner vertical padding in points; `nil` uses the legacy 2 pt overhang (`pad_y`).
    public var padY: Float? { layout.padY }
    /// Configured outer vertical spacing (margin) in points (`spacing_y`).
    public var spacingY: Float { layout.marginY }
    /// Configured line-number ink, if set explicitly (`line_number_color_value`).
    public var lineNumberColorValue: Color? { lineNumberInk }
    /// Configured gutter divider ink, if set explicitly (`gutter_divider_value`).
    public var gutterDividerValue: Color? { gutterDividerInk }
}
