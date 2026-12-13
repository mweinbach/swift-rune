/// One source offset per UTF-16 code unit, plus the source byte count at the end.
/// A split surrogate or XML entity reports the whole original scalar.
struct SpeechOffsets: Sendable {
    private var units: [UInt32]
    var utf16Count: Int { units.count - 1 }
    var utf8Count: Int { Int(units[utf16Count]) }

    init(_ text: String) {
        var table = [UInt32]()
        table.reserveCapacity(text.utf8.count + 1)
        var byte: UInt32 = 0
        for scalar in text.unicodeScalars {
            table.append(byte)
            if scalar.value > 0xffff { table.append(byte) }
            byte += UInt32(scalar.utf8.count)
        }
        table.append(byte)
        units = table
    }

    private init(_ table: [UInt32]) { units = table }

    func offset(_ start: Int) -> Int {
        Int(units[min(utf16Count, max(0, start))])
    }

    func range(_ start: Int, _ length: Int) -> Range<Int> {
        let s = min(utf16Count, max(0, start))
        var e = s + min(utf16Count - s, max(0, length))
        if e > s {
            while e < utf16Count && units[e] == units[e - 1] { e += 1 }
        }
        return Int(units[s])..<Int(units[e])
    }

    func checkedRange(_ start: Int, _ length: Int) -> Range<Int>? {
        (0..<utf16Count).contains(start) ? range(start, length) : nil
    }

    /// Web Speech can omit charLength. Recover the word beginning at charIndex.
    func wordRange(in text: String, _ start: Int, _ length: Int) -> Range<Int> {
        if length > 0 { return range(start, length) }
        let byte = offset(start)
        guard let word = Self.nextWord(in: text, after: byte), word.lowerBound == byte else {
            return byte..<byte
        }
        return word
    }

    static func nextWord(in text: String, after cursor: Int) -> Range<Int>? {
        func core(_ scalar: Unicode.Scalar) -> Bool {
            scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "_"
        }
        guard cursor >= 0, cursor < text.utf8.count else { return nil }
        let scalars = text.unicodeScalars
        let index = text.utf8.index(text.utf8.startIndex, offsetBy: cursor)
        guard var i = index.samePosition(in: scalars) else { return nil }
        while i < scalars.endIndex && scalars[i].properties.isWhitespace { scalars.formIndex(after: &i) }
        guard i < scalars.endIndex else { return nil }
        let first = scalars[i]
        let start = text.utf8.distance(from: text.utf8.startIndex, to: i)
        scalars.formIndex(after: &i)
        if core(first) {
            while i < scalars.endIndex {
                let c = scalars[i]
                if !core(c) {
                    guard c == "'" || c == "’" || c == "-" else { break }
                    let next = scalars.index(after: i)
                    guard next < scalars.endIndex && core(scalars[next]) else { break }
                }
                scalars.formIndex(after: &i)
            }
        }
        return start..<text.utf8.distance(from: text.utf8.startIndex, to: i)
    }

    static func sapiXML(_ text: String, pitch: Int) -> (text: String, offsets: Self) {
        var xml = "<pitch absmiddle=\"\(min(10, max(-10, pitch)))\">"
        var table = [UInt32](repeating: 0, count: xml.utf8.count)
        var byte: UInt32 = 0
        for scalar in text.unicodeScalars {
            let escaped: String? = switch scalar {
            case "&": "&amp;"
            case "<": "&lt;"
            case ">": "&gt;"
            case "\"": "&quot;"
            case "'": "&apos;"
            default: nil
            }
            if let escaped {
                xml += escaped
                table.append(contentsOf: repeatElement(byte, count: escaped.utf8.count))
            } else {
                xml.unicodeScalars.append(scalar)
                table.append(byte)
                if scalar.value > 0xffff { table.append(byte) }
            }
            byte += UInt32(scalar.utf8.count)
        }
        let suffix = "</pitch>"
        xml += suffix
        table.append(contentsOf: repeatElement(byte, count: suffix.utf8.count + 1))
        return (xml, Self(table))
    }
}
