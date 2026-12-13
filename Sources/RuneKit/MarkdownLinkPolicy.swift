import Foundation
import Rune

extension Markdown {
    /// Keep the visible label of a rejected target with normal prose styling.
    /// The predicate applies to authored, automatic, code and generated links.
    public func linkTargets(_ allow: @escaping @Sendable (String) -> Bool) -> Self {
        var copy = self
        copy.linkPolicy.allow = allow
        return copy
    }

    /// Draw matching links as a single capsule, optionally with a mutable image.
    /// The capsule replaces link icons and link styles. Help, selection, menus
    /// and activation continue to use the link's usual target and label.
    public func linkPill(
        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ resolve: @escaping @Sendable (String) -> (PillStyle, Pixels?)?
    ) -> Self {
        var copy = self
        copy.linkPolicy.pill = resolve
        copy.linkPolicy.site = Self.frameKeyDigest("\(file):\(line):\(column)")
        return copy
    }

    public func linkPill(
        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ resolve: @escaping @Sendable (String) -> PillStyle?
    ) -> Self {
        linkPill(file: file, line: line, column: column) { url in
            resolve(url).map { ($0, nil) }
        }
    }

    /// Pass a new key whenever the captured pill policy changes. A stable
    /// key lets settled streaming blocks skip callbacks for unchanged links.
    public func linkPillKey<Key: Hashable>(_ key: Key) -> Self {
        var copy = self
        copy.linkPolicy.key = Self.frameKeyDigest(key)
        return copy
    }

    public func onLink<State>(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ action: @escaping @Sendable (inout State, String) -> Void) -> MarkdownView<State> {
        onLink(file: file, line: line, column: column) { state, url, _ in action(&state, url) }
    }

    public func onLinkTx<State>(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ action: @escaping @Sendable (inout State, String, inout Tx) -> Void) -> MarkdownView<State> {
        onLink(file: file, line: line, column: column, action)
    }

    public func codeLink(_ color: Color, _ match: @escaping @Sendable (String) -> String?) -> Self {
        codeLink(match: match, color: color)
    }
}

extension MarkdownView {
    public func linkTargets(_ allow: @escaping @Sendable (String) -> Bool) -> Self {
        var copy = self
        copy.config = config.linkTargets(allow)
        return copy
    }

    public func linkPill(
        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ resolve: @escaping @Sendable (String) -> (PillStyle, Pixels?)?
    ) -> Self {
        var copy = self
        copy.config = config.linkPill(file: file, line: line, column: column, resolve)
        return copy
    }

    public func linkPill(
        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ resolve: @escaping @Sendable (String) -> PillStyle?
    ) -> Self {
        var copy = self
        copy.config = config.linkPill(file: file, line: line, column: column, resolve)
        return copy
    }

    public func linkPillKey<Key: Hashable>(_ key: Key) -> Self {
        var copy = self
        copy.config = config.linkPillKey(key)
        return copy
    }

    public func onLink(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ action: @escaping @Sendable (inout State, String) -> Void) -> Self {
        onLink(file: file, line: line, column: column) { state, url, _ in action(&state, url) }
    }

    public func onLinkTx(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ action: @escaping @Sendable (inout State, String, inout Tx) -> Void) -> Self {
        onLink(file: file, line: line, column: column, action)
    }

    public func codeLink(_ color: Color, _ match: @escaping @Sendable (String) -> String?) -> Self {
        codeLink(match: match, color: color)
    }
}

internal struct MarkdownLinkPolicy: Sendable {
    var allow: (@Sendable (String) -> Bool)?
    var pill: (@Sendable (String) -> (PillStyle, Pixels?)?)?
    var site: UInt64 = 0
    var key: UInt64?

    func hashPillKey(into hash: inout MarkdownPairHasher) {
        hash.writeBool(pill != nil)
        guard pill != nil else { return }
        hash.writeUInt64(site)
        hash.writeBool(key != nil)
        if let key { hash.writeUInt64(key) }
    }

    /// Widths depend on whether a leading image exists. The actual image
    /// handle also contributes to paint keys, so changing it updates the row.
    func hashPill(_ url: String, measuring: Bool, into hash: inout MarkdownPairHasher) -> Bool {
        guard key == nil, let pill else { return false }
        guard let (style, pixels) = pill(url) else { hash.writeByte(0); return false }
        hash.writeByte(1)
        hash.writeUInt64(Markdown.frameKeyDigest(style))
        hash.writeBool(pixels != nil)
        if !measuring, let pixels { hash.writeUInt64(pixels.id) }
        return true
    }

    func chips(_ value: MarkdownInline) -> MarkdownLinkPills {
        guard let pill, !value.links.isEmpty else { return MarkdownLinkPills() }
        var string = value.text
        return string.withUTF8 { bytes in
            func boundary(_ offset: Int) -> Bool {
                offset >= 0 && offset <= bytes.count && (offset == bytes.count || bytes[offset] & 0xc0 != 0x80)
            }
            var result = MarkdownLinkPills()
            for link in value.links where link.start < link.end && boundary(link.start) && boundary(link.end) {
                guard let (style, pixels) = pill(link.url) else { continue }
                result.chips.append(PillChip(link.start..<link.end, style: style, pillPixels: pixels))
            }
            if !result.chips.isEmpty {
                result.chips.sort { $0.range.lowerBound < $1.range.lowerBound }
            }
            return result
        }
    }
}

internal struct MarkdownLinkPills: Sendable {
    var chips: [PillChip] = []

    func contains(_ link: MarkdownLinkSpan) -> Bool {
        var lo = 0
        var hi = chips.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if chips[mid].range.lowerBound < link.start { lo = mid + 1 }
            else { hi = mid }
        }
        return lo < chips.count && chips[lo].range == link.start..<link.end
    }

    /// A pill is an indivisible word for table column fitting. Retain the
    /// styles inside each label when measuring the widest such word.
    func contentWidths(
        _ widths: (Float, Float), spans: [TextSpan], font: TextStyle
    ) -> (Float, Float) {
        guard !chips.isEmpty else { return widths }
        var widest: Float = 0
        var natural = widths.1
        var reader = MarkdownSpanReader(spans)
        for chip in chips {
            let extra = chip.style.extraWidth(font.size, hasImage: chip.pillPixels != nil)
            if extra.isFinite && extra > 0 { natural += extra }
            let label = reader.slice(chip.range)
            let text = label.map(\.text).joined()
            let measured = TextMeasure.contentWidths(text, spans: label, style: font).max
            let width = (measured.isFinite ? max(0, measured) : 0) + (extra.isFinite ? max(0, extra) : 0)
            widest = max(widest, width)
        }
        natural = max(natural, widest)
        return (max(min(widths.0, natural), widest), natural)
    }
}

/// Swift closures with the same signature share a type, unlike Rust's
/// closure-specific type IDs. Use the declaration site for keyed handlers.
/// A direct assignment has no such identity and must bypass settled caches.
struct MarkdownLinkSites: Sendable {
    enum Identity: Sendable {
        case untracked
        case site(UInt64)
        case function(UInt64)

        func allows(_ key: UInt64?) -> Bool {
            switch self {
            case .untracked: false
            case .site: key != nil
            case .function: true
            }
        }

        func write(to h: inout MarkdownPairHasher, key: UInt64?) {
            switch self {
            case .untracked: h.writeByte(0); return
            case .site(let id): h.writeByte(1); h.writeUInt64(id)
            case .function(let id): h.writeByte(2); h.writeUInt64(id)
            }
            h.writeBool(key != nil)
            if let key { h.writeUInt64(key) }
        }
    }

    var press = Identity.untracked
    var secondary = Identity.untracked
    var hover = Identity.untracked

    static func digest(_ file: String, _ line: Int, _ column: Int) -> UInt64 {
        var h = Hasher()
        h.combine(file)
        h.combine(line)
        h.combine(column)
        return UInt64(truncatingIfNeeded: h.finalize())
    }

    // Only called with @convention(thin) functions. No captures are inspected.
    static func address<F>(_ function: F) -> UInt64 {
        var h = Hasher()
        withUnsafeBytes(of: function) { h.combine(bytes: $0) }
        return UInt64(truncatingIfNeeded: h.finalize())
    }
}
