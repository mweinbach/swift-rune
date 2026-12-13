/// Parsing options shared by drawing, streaming, source lookup and search.
public struct MarkdownDialect: Sendable, Hashable {
    public var autolink: Bool
    /// Detect HTTP(S) URLs inside inline code, independently of bare prose links.
    public var autolinkCode: Bool
    public var hardBreaks: Bool
    public var htmlAsText: Bool
    public var mathAllowSuffix: Bool

    public init(autolink: Bool = true, hardBreaks: Bool = false, htmlAsText: Bool = false, mathAllowSuffix: Bool = false, autolinkCode: Bool = false) {
        self.autolink = autolink
        self.autolinkCode = autolinkCode
        self.hardBreaks = hardBreaks
        self.htmlAsText = htmlAsText
        self.mathAllowSuffix = mathAllowSuffix
    }

    public func autolink(_ on: Bool) -> Self { var d = self; d.autolink = on; return d }
    public func autolinkCode(_ on: Bool = true) -> Self { var d = self; d.autolinkCode = on; return d }
    public func hardBreaks(_ on: Bool = true) -> Self { var d = self; d.hardBreaks = on; return d }
    /// Show raw HTML tags literally. No HTML is executed.
    public func htmlAsText(_ on: Bool = true) -> Self { var d = self; d.htmlAsText = on; return d }
    /// Accept a non-digit suffix directly after closing inline dollar math.
    public func mathAllowSuffix(_ on: Bool = true) -> Self { var d = self; d.mathAllowSuffix = on; return d }
}

extension Markdown {
    public typealias Dialect = MarkdownDialect

    public func dialect(_ value: MarkdownDialect) -> Self {
        var copy = self
        copy.dialect = value
        return copy
    }

    /// Make literal HTTP(S) URLs in inline commands clickable while retaining
    /// their code style. Fences, placeholders and existing links stay intact.
    public func autolinkCode(_ on: Bool = true) -> Self { dialect(dialect.autolinkCode(on)) }
    public func htmlAsText(_ on: Bool = true) -> Self { dialect(dialect.htmlAsText(on)) }
    public func mathAllowSuffix(_ on: Bool = true) -> Self { dialect(dialect.mathAllowSuffix(on)) }

    public static func find(_ source: String, _ query: String, _ sensitivity: MarkdownCase = .insensitive,
                            dialect: MarkdownDialect = .init(), transform: MarkdownInputTransform? = nil) -> [[Range<Int>]] {
        MarkdownFind.find(source, query, sensitivity, dialect: dialect, transform: transform)
    }
}

extension MarkdownView {
    public func dialect(_ value: MarkdownDialect) -> Self { var c = self; c.config.dialect = value; return c }
    public func autolinkCode(_ on: Bool = true) -> Self { dialect(config.dialect.autolinkCode(on)) }
    public func htmlAsText(_ on: Bool = true) -> Self { dialect(config.dialect.htmlAsText(on)) }
    public func mathAllowSuffix(_ on: Bool = true) -> Self { dialect(config.dialect.mathAllowSuffix(on)) }
}
