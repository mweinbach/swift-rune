import Foundation

/// The rarely-set `TextStyle` fields (no-wrap ranges, per-span font styles, byte order, hanging
/// indent, code-block style). `TextStyle` keeps them behind one pointer (`TextStyleExtRef`) so the
/// struct, stored inline in every `El`, stays at its pre-sync size.
internal struct TextStyleExt: Sendable, Hashable {
    var noWrapRanges: [Range<Int>] = []
    var spanStyles: [SpanStyle] = []
    var isByteOrder: Bool = false
    var hangingIndent: HangingIndent = .none
    var codeBlockStyle: CodeBlockStyle = .default

    static let `default` = TextStyleExt()
}

/// Copy-on-write, value-semantic reference to a `TextStyleExt`. All-default contents are stored
/// as `nil`, so equality and hashing treat "never set" and "set back to the default" alike.
internal struct TextStyleExtRef: Sendable, Hashable {
    private final class Box: Sendable {
        let value: TextStyleExt
        init(_ value: TextStyleExt) { self.value = value }
    }

    private var box: Box? = nil

    init() {}

    @inline(__always)
    var value: TextStyleExt { box?.value ?? .default }

    /// Applies `body` to a copy of the contents and stores the result (never mutates a shared box).
    mutating func modify(_ body: (inout TextStyleExt) -> Void) {
        var next = value
        body(&next)
        box = next == .default ? nil : Box(next)
    }

    static func == (lhs: TextStyleExtRef, rhs: TextStyleExtRef) -> Bool {
        if lhs.box === rhs.box { return true }
        return lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        if let box { box.value.hash(into: &hasher) } else { hasher.combine(0 as UInt8) }
    }
}
