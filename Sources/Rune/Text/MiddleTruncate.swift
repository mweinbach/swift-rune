/// Middle truncation normally shares the available width between both ends.
/// A fixed tail keeps a filename suffix, extension or final identifier intact.
public struct MiddleTruncate: Sendable, Hashable {
    public static let defaultEllipsis = TextElision.ellipsis
    public static let `default` = MiddleTruncate()

    /// A count in extended grapheme clusters. Zero requests end truncation.
    public var tailGraphemes: Int?
    public var ellipsis: String

    public init(tailGraphemes: Int? = nil, ellipsis: String = defaultEllipsis) {
        self.tailGraphemes = tailGraphemes.map { max(0, $0) }
        self.ellipsis = ellipsis
    }

    public static func new() -> Self { .default }
    public static func tail(_ count: Int) -> Self { Self(tailGraphemes: count) }
    public func tailGraphemes(_ count: Int) -> Self { Self(tailGraphemes: count, ellipsis: ellipsis) }
    public func even() -> Self { Self(ellipsis: ellipsis) }
    public func ellipsis(_ marker: String) -> Self { Self(tailGraphemes: tailGraphemes, ellipsis: marker) }
    public func ellipsisStr() -> String { ellipsis }
    public var isDefault: Bool { self == .default }

    // Canonically equivalent strings can map to different byte offsets.
    public static func == (a: Self, b: Self) -> Bool {
        a.tailGraphemes == b.tailGraphemes && a.ellipsis.utf8.elementsEqual(b.ellipsis.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(tailGraphemes)
        hasher.combine(TextUTF8Key(ellipsis))
    }
}

/// A measured cut in the original text's UTF-8 byte coordinates. An uncut
/// string has both offsets at its end and preserves its original storage.
public struct MiddleFit: Sendable, Equatable {
    public let head: Int
    public let tail: Int
    public let truncated: Bool
    public let width: Float

    public init(head: Int, tail: Int, truncated: Bool, width: Float) {
        self.head = max(0, head)
        self.tail = max(self.head, tail)
        self.truncated = truncated
        self.width = width
    }

    public func prefix(_ text: String) -> Substring {
        let stop = text.utf8.index(text.startIndex, offsetBy: head, limitedBy: text.endIndex) ?? text.endIndex
        return text[..<stop]
    }

    public func suffix(_ text: String) -> Substring {
        let start = text.utf8.index(text.startIndex, offsetBy: tail, limitedBy: text.endIndex) ?? text.endIndex
        return text[start...]
    }

    public func format(_ text: String, ellipsis: String = MiddleTruncate.defaultEllipsis) -> String {
        guard truncated else { return text }
        return TextElision(head: head, tail: tail, ellipsis: ellipsis).drawnString(from: text)
    }
}

extension TextMeasure {
    /// Fit text at scale one. Each candidate is shaped as a whole, preserving
    /// kerning and ligatures across the marker and both visible ends.
    public static func fitMiddle(_ text: String, style: TextStyle, maxWidth: Float,
                                 options: MiddleTruncate = .default) -> MiddleFit {
        guard !text.isEmpty else { return MiddleFit(head: 0, tail: 0, truncated: false, width: 0) }
        var plain = style
        plain.wrap = .noWrap
        plain.maxLines = 0
        plain.middleTruncate = nil
        return ThreadTextMeasurer.current.withSystem { system in
            fitMiddleBy(text, maxWidth: maxWidth, options: options) { candidate in
                system.shape(text: candidate, spans: nil, style: plain, maxWidth: nil, pixelScale: 1,
                             emitGlyphs: false).size.x
            }
        }
    }

    static func fitMiddleBy(_ text: String, maxWidth: Float, options: MiddleTruncate,
                            measure: (String) -> Float) -> MiddleFit {
        let limit = maxWidth.isNaN ? 0 : max(0, maxWidth)
        let width = measure(text)
        let length = text.utf8.count
        guard width > limit, length > 0 else {
            return MiddleFit(head: length, tail: length, truncated: false, width: width)
        }
        let bounds = TextElision.graphemeByteBounds(in: text)
        let count = bounds.count - 1
        func blank(_ index: Int) -> Bool {
            TextElision.isBlankSlice(in: text, byteRange: bounds[index]..<bounds[index + 1])
        }
        var scratch = String()
        scratch.reserveCapacity(length + options.ellipsis.utf8.count)
        func test(_ head: Int, _ tail: Int) -> MiddleFit {
            let a = text.utf8.index(text.startIndex, offsetBy: bounds[head])
            let b = text.utf8.index(text.startIndex, offsetBy: bounds[tail])
            scratch.removeAll(keepingCapacity: true)
            scratch.append(contentsOf: text[..<a])
            scratch.append(options.ellipsis)
            scratch.append(contentsOf: text[b...])
            return MiddleFit(head: bounds[head], tail: bounds[tail], truncated: true, width: measure(scratch))
        }
        let keep = options.tailGraphemes.map { min(count, max(0, $0)) }
        var fixed = count
        var best: MiddleFit?
        if let keep, keep > 0, keep < count {
            let candidate = test(0, count - keep)
            if candidate.width <= limit {
                fixed = count - keep
                best = candidate
            }
        }
        var low = 0
        var high = fixed - 1
        while low < high {
            let k = low + (high - low + 1) / 2
            let suffix = keep == nil ? k / 2 : 0
            var head = k - suffix
            var tail = fixed - suffix
            while head > 0 && blank(head - 1) { head -= 1 }
            if keep == nil {
                while tail < count && blank(tail) { tail += 1 }
            }
            let candidate = test(head, tail)
            if candidate.width <= limit {
                low = k
                best = candidate
            } else {
                high = k - 1
            }
        }
        // The marker alone is the final fallback even when it is wider than
        // the available space, or when the marker is explicitly empty.
        return best ?? test(0, count)
    }
}

public func fitMiddle(_ text: String, style: TextStyle, maxWidth: Float,
                      options: MiddleTruncate = .default) -> MiddleFit {
    TextMeasure.fitMiddle(text, style: style, maxWidth: maxWidth, options: options)
}

extension TextStyle {
    public var middleTruncate: MiddleTruncate? {
        get { _ext.value.middleTruncate }
        set {
            let mode = newValue?.isDefault == true ? nil : newValue
            if mode != _ext.value.middleTruncate { _ext.modify { $0.middleTruncate = mode } }
        }
    }
}
