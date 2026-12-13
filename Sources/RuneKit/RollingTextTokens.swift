import Foundation

// MARK: - RollingText tokens (`containers/rolling_text/tokens.rs`)
//
// A label split into the tokens rolling-number animates: each number's digits by place around
// its decimal point, its grouping separators, decimal point, sign and currency, and the
// graphemes of the prose around the numbers.
//
// A digit's key is its place (`n0d0` the ones of the label's first number, `n0d-1` its
// tenths), so "5" → "15" keeps the ones wheel and "$9.9" → "$10.9" keeps the tenths. A symbol's
// key carries its text, so "+" → "-" is a new token in the same role (`identity`), which
// crossfades instead of rolling. Prose graphemes get their keys from `RollingTextMemory`, which
// matches them to the previous label.

public enum RollingTextTokens {
    /// What a token is.
    public enum Kind: Sendable, Equatable, Hashable {
        /// A digit, rolling on a 0–9 wheel.
        case digit(UInt8)
        /// A grouping separator ("," in "1,000"): fades in once the digit beside it rises.
        case group
        /// A sign, currency or decimal point: crossfades when its role changes glyph.
        case symbol
        /// A grapheme of the prose around the numbers, in literal segment `seg`.
        case literal(seg: Int)

        public var digit: UInt8? {
            if case .digit(let d) = self { return d }
            return nil
        }

        public var isLiteral: Bool {
            if case .literal = self { return true }
            return false
        }
    }

    /// One token of the label, in reading order.
    public struct Token: Sendable, Equatable {
        /// Stable within the label: numeric tokens by role and place, literals filled in by
        /// `RollingTextMemory`.
        public var key: String
        /// The role a replacement shares ("n0s" for the first number's sign).
        public var identity: String
        public var text: String
        public var kind: Kind
        /// Byte (UTF-8) offset of the grapheme in the label.
        public var at: Int
    }

    /// A number's displayed magnitude: its integer digits without leading zeros, and its fraction.
    public struct Magnitude: Sendable, Equatable, Hashable {
        public var int: String = ""
        public var frac: String = ""

        public init(int: String = "", frac: String = "") {
            self.int = int
            self.frac = frac
        }

        /// Which way the displayed number moved, ignoring its sign (rolling-number's `direction`):
        /// a negative number growing in magnitude rolls up, as its digits do.
        public func trend(_ next: Magnitude) -> Int {
            if int.utf8.count != next.int.utf8.count {
                return next.int.utf8.count > int.utf8.count ? 1 : -1
            }
            if int != next.int {
                return next.int > int ? 1 : -1
            }
            var left = frac.utf8.makeIterator()
            var right = next.frac.utf8.makeIterator()
            for _ in 0..<max(frac.utf8.count, next.frac.utf8.count) {
                let a = left.next() ?? 48
                let b = right.next() ?? 48
                if a != b { return b > a ? 1 : -1 }
            }
            return 0
        }
    }

    /// The label as tokens, each number's magnitude, and the literal segments: the prose before
    /// the first number, between numbers and after the last, as (byte, grapheme).
    public struct Split: Sendable {
        public var tokens: [Token]
        public var numbers: [Magnitude]
        public var segments: [[(at: Int, text: String)]]
    }

    static let currency: Set<String> = ["$", "€", "£", "¥", "₹", "₩", "₽", "₺", "₪", "฿"]
    static let signs: Set<String> = ["+", "-", "−"]

    static func isDigit(_ g: String) -> Bool {
        let u = g.utf8
        guard u.count == 1, let b = u.first else { return false }
        return b >= 48 && b <= 57
    }

    /// Rust `char::is_alphanumeric`: Unicode Alphabetic or Numeric.
    static func isAlphanumeric(_ g: String) -> Bool {
        if g.utf8.count == 1, let byte = g.utf8.first {
            return (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        return g.unicodeScalars.allSatisfy { $0.properties.isAlphabetic || $0.properties.numericType != nil }
    }

    /// Whether the label holds right-to-left or bidi-control text. Its glyphs can't be set one cell
    /// at a time without changing their visual order, so it shows as one text, as rolling-number
    /// leaves such a value unanimated.
    public static func bidi(_ text: String) -> Bool {
        guard text.utf8.contains(where: { $0 >= 128 }) else { return false }
        return text.unicodeScalars.contains { s in
            switch s.value {
            case 0x0590...0x08FF, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFB1D...0xFEFF:
                return true
            default:
                return false
            }
        }
    }

    public static func split(_ text: String) -> Split {
        var g: [(at: Int, text: String)] = []
        g.reserveCapacity(text.utf8.count)
        var offset = 0
        for ch in text {
            let s = String(ch)
            g.append((offset, s))
            offset += s.utf8.count
        }
        func digitAt(_ k: Int) -> Bool { k >= 0 && k < g.count && isDigit(g[k].text) }
        func wordAt(_ k: Int) -> Bool { k >= 0 && k < g.count && isAlphanumeric(g[k].text) }
        func textAt(_ k: Int) -> String? { k >= 0 && k < g.count ? g[k].text : nil }

        var tokens: [Token] = []
        tokens.reserveCapacity(g.count)
        var numbers: [Magnitude] = []
        var segments: [[(at: Int, text: String)]] = [[]]
        var i = 0
        while i < g.count {
            // A number: [sign] [currency] digits (,ddd)* [.digits]. A sign follows no word ("x-1").
            let sign = signs.contains(g[i].text) && (i == 0 || !wordAt(i - 1))
            var j = i + (sign ? 1 : 0)
            let isCurrency = textAt(j).map { currency.contains($0) } ?? false
            j += isCurrency ? 1 : 0
            if !digitAt(j) {
                let seg = segments.count - 1
                segments[seg].append((g[i].at, g[i].text))
                tokens.append(Token(key: "", identity: "", text: g[i].text, kind: .literal(seg: seg), at: g[i].at))
                i += 1
                continue
            }
            let start = j
            var intEnd = j
            while digitAt(intEnd) { intEnd += 1 }
            // Grouping separators sit before exactly three digits.
            while textAt(intEnd) == "," && (1...3).allSatisfy({ digitAt(intEnd + $0) }) && !digitAt(intEnd + 4) {
                intEnd += 4
            }
            let decimal = textAt(intEnd) == "." && digitAt(intEnd + 1)
            var end = intEnd
            if decimal {
                end += 1
                while digitAt(end) { end += 1 }
            }
            let n = numbers.count
            var mag = Magnitude()
            func token(_ key: String, _ identity: String, _ k: Int, _ kind: Kind) -> Token {
                Token(key: key, identity: identity, text: g[k].text, kind: kind, at: g[k].at)
            }
            func digitValue(_ k: Int) -> UInt8 { g[k].text.utf8.first! - 48 }
            if sign {
                tokens.append(token("n\(n)s\(g[i].text)", "n\(n)s", i, .symbol))
            }
            if isCurrency {
                let k = start - 1
                tokens.append(token("n\(n)c\(g[k].text)", "n\(n)c", k, .symbol))
            }
            var place = 0
            for k in start..<intEnd where digitAt(k) { place += 1 }
            mag.int.reserveCapacity(place)
            if decimal { mag.frac.reserveCapacity(end - intEnd - 1) }
            for k in start..<intEnd {
                if digitAt(k) {
                    place -= 1
                    mag.int += g[k].text
                    let key = "n\(n)d\(place)"
                    tokens.append(token(key, key, k, .digit(digitValue(k))))
                } else {
                    let key = "n\(n)g\(place)"
                    tokens.append(token(key, key, k, .group))
                }
            }
            if decimal {
                tokens.append(token("n\(n)p", "n\(n)p", intEnd, .symbol))
                for (f, k) in ((intEnd + 1)..<end).enumerated() {
                    let place = -f - 1
                    mag.frac += g[k].text
                    let key = "n\(n)d\(place)"
                    tokens.append(token(key, key, k, .digit(digitValue(k))))
                }
            }
            if mag.int.utf8.first == 48 {
                let trimmed = mag.int.drop { $0 == "0" }
                mag.int = trimmed.isEmpty ? "0" : String(trimmed)
            }
            numbers.append(mag)
            segments.append([])
            i = end
        }
        return Split(tokens: tokens, numbers: numbers, segments: segments)
    }
}
