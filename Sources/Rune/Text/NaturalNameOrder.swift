import Foundation

/// Case- and width-insensitive collation for hosts without linguistic
/// sorting. Iterate in place rather than normalizing and copying every
/// filename in the list. Numeric runs need no fixed-width integer.
extension LatinCollation {
    static func compare(_ a: String, _ b: String, language: Language) -> ComparisonResult {
        for pass in [Pass.primary, Pass.secondary] {
            var lhs = Weights(a), rhs = Weights(b)
            while true {
                let x = lhs.next(language, pass), y = rhs.next(language, pass)
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
                if x == .zero { break }
                if x == Weights.number {
                    let res = compareDigits(lhs.digits(), rhs.digits())
                    if res != .orderedSame { return res }
                }
            }
        }
        return .orderedSame
    }

    static func compareDigits(_ a: Substring.UnicodeScalarView, _ b: Substring.UnicodeScalarView) -> ComparisonResult {
        let x = a.drop(while: { $0 == "0" }), y = b.drop(while: { $0 == "0" })
        let n = x.count, m = y.count
        if n != m { return n < m ? .orderedAscending : .orderedDescending }
        if x.elementsEqual(y) { return .orderedSame }
        return x.lexicographicallyPrecedes(y) ? .orderedAscending : .orderedDescending
    }

    private enum Pass { case primary, secondary }

    private struct Weights {
        // The first token in each group sorts after every token in the
        // preceding group. Zero terminates a stream, including empty text.
        private static let control: UInt32 = 1
        private static let punctuation: UInt32 = 1 << 21
        static let number: UInt32 = 2 << 21
        private static let latin: UInt32 = 3 << 21
        private static let other: UInt32 = 4 << 21
        private static let anchor: UInt32 = 1

        var rest: Substring.UnicodeScalarView
        var pending: UInt32 = 0
        var following: UInt32 = 0

        init(_ name: String) { rest = name.unicodeScalars[...] }

        mutating func digits() -> Substring.UnicodeScalarView {
            let end = rest.firstIndex(where: { !($0 >= "0" && $0 <= "9") }) ?? rest.endIndex
            defer { rest = rest[end...] }
            return rest[..<end]
        }

        mutating func composed(_ raw: Unicode.Scalar) -> Unicode.Scalar {
            let scalar: Unicode.Scalar
            switch raw.value {
            case 0x3000: scalar = " "
            case 0xff01...0xff5e: scalar = Unicode.Scalar(raw.value - 0xfee0)!
            default: scalar = raw
            }
            rest = rest.dropFirst()
            if (97...122).contains(scalar.value | 0x20), let mark = rest.first,
               (0x300...0x36f).contains(mark.value), let result = compose(scalar, mark: mark) {
                rest = rest.dropFirst()
                return result
            }
            return scalar
        }

        mutating func next(_ lang: Language, _ pass: Pass) -> UInt32 {
            if pending != 0 {
                let first = pending
                pending = following
                following = 0
                return first
            }
            while let raw = rest.first {
                if raw >= "0" && raw <= "9" {
                    // Compare digit runs in place only once their ranks tie.
                    if pass == .primary { return Self.number }
                    _ = digits()
                    return Self.anchor
                }
                let c = composed(raw)
                if (0x300...0x36f).contains(c.value) {
                    if pass == .primary { continue }
                    return markRank(c) + Self.anchor
                }
                switch weight(c, language: lang) {
                case let .single(base, accent):
                    if pass == .primary { return Self.latin + base }
                    if accent != 0 { pending = Self.anchor + accent }
                    return Self.anchor
                case let .pair(first, second, accent):
                    if pass == .primary {
                        pending = Self.latin + second
                        return Self.latin + first
                    }
                    pending = Self.anchor
                    if accent != 0 { following = Self.anchor + accent }
                    return Self.anchor
                case nil:
                    if c.properties.generalCategory == .control {
                        return pass == .primary ? Self.control + c.value : Self.anchor
                    }
                    if c.isASCII || c.properties.isWhitespace {
                        return pass == .primary ? Self.punctuation + c.value : Self.anchor
                    }
                    let lowercase = c.properties.lowercaseMapping.unicodeScalars
                    var result: UInt32 = 0
                    for scalar in lowercase {
                        let value = pass == .primary ? Self.other + scalar.value : Self.anchor
                        if result == 0 { result = value }
                        else if pending == 0 { pending = value }
                        else { following = value }
                    }
                    if result != 0 { return result }
                }
            }
            return 0
        }
    }
}
