import Foundation

/// The dictionaries used by system word iterators. Han and both Japanese
/// syllabaries share a dictionary, including supplementary-plane characters.
enum DictionaryLanguage: Int, CaseIterable, Sendable {
    case thai, lao, khmer, myanmar, japanese

    var locale: String {
        switch self {
        case .thai: return "th"
        case .lao: return "lo"
        case .khmer: return "km"
        case .myanmar: return "my"
        case .japanese: return "ja"
        }
    }

    var sample: String {
        switch self {
        case .thai: return "ภาษาไทย"
        case .lao: return "ພາສາ"
        case .khmer: return "ភាសា"
        case .myanmar: return "ဘာသာ"
        case .japanese: return "日本語"
        }
    }

    var bit: UInt8 { 1 << rawValue }

    static func script(_ tag: ScriptTag) -> Self? {
        switch tag.rawValue {
        case "Thai": return .thai
        case "Laoo": return .lao
        case "Khmr": return .khmer
        case "Mymr": return .myanmar
        case "Hani", "Hira", "Kana": return .japanese
        default: return nil
        }
    }
}

extension TextSegmenter {
    struct ScriptRun: Equatable {
        let range: Range<Int>
        let language: DictionaryLanguage
    }

    /// Ignore duplicate UTF-16 offsets, the second unit of a surrogate pair,
    /// and offsets beyond the end. Advancing both streams keeps this linear.
    static func utf16ToUTF8Offsets(_ text: String, units: [Int]) -> [Int] {
        var result = [Int]()
        result.reserveCapacity(units.count)
        var index = 0, unit = 0, byte = 0
        func visit() {
            while index < units.count && units[index] <= unit {
                if units[index] == unit, result.last != byte { result.append(byte) }
                index += 1
            }
        }
        for scalar in text.unicodeScalars {
            visit()
            if index == units.count { return result }
            unit += scalar.utf16.count
            byte += scalar.utf8.count
        }
        visit()
        return result
    }

    private static func mark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// UAX #14 LB9 and LB21. The dictionary can return a word boundary
    /// before a combining mark, a joiner, or a nonstarter such as Khmer ៖.
    static func isValidDictionaryBoundary(_ text: String, _ byte: Int) -> Bool {
        let bytes = text.utf8
        guard byte > 0, byte < bytes.count else { return false }
        let offset = bytes.index(bytes.startIndex, offsetBy: byte)
        guard bytes[offset] & 0xc0 != 0x80 else { return false }
        let scalar = text.unicodeScalars[offset]
        if mark(scalar) { return false }
        switch scalar.value {
        case 0x200d, 0x17d6, 0x203c...0x203d, 0x2047...0x2049, 0x3005, 0x301c, 0x303b...0x303c,
             0x309b...0x309e, 0x30a0, 0x30fb, 0x30fd...0x30fe, 0xa015, 0xfe13...0xfe14,
             0xfe54...0xfe55, 0xff1a...0xff1b, 0xff65, 0xff9e...0xff9f, 0x16fe0...0x16fe3,
             0x1f679...0x1f67b:
            return false
        default:
            return !text.unicodeScalars[..<offset].allSatisfy(mark)
        }
    }

    /// Keep inherited marks with the preceding script. Digits in Thai,
    /// Khmer, Lao and Myanmar remain in the ordinary numeric UAX #29 run.
    static func complexScriptRuns(_ text: String) -> [ScriptRun] {
        guard text.utf8.contains(where: { $0 >= 0xe0 }) else { return [] }
        var runs = [ScriptRun]()
        var current: DictionaryLanguage?
        var start = 0, byte = 0
        for scalar in text.unicodeScalars {
            defer { byte += scalar.utf8.count }
            if current == nil && scalar.value < 0xe00 { continue }
            let script = UnicodeScripts.script(of: scalar)
            if current != nil && (script == .inherited || mark(scalar)
                || scalar.value == 0x200c || scalar.value == 0x200d || scalar.value == 0x30fc) { continue }
            var next: DictionaryLanguage?
            if case .script(let tag) = script, let language = DictionaryLanguage.script(tag) {
                switch ImeWordBreak.properties(of: scalar).kind {
                case .number, .format, .extend, .zwj: break
                default: next = language
                }
            }
            if current != next {
                if let current { runs.append(ScriptRun(range: start..<byte, language: current)) }
                current = next
                start = byte
            }
        }
        if let current { runs.append(ScriptRun(range: start..<byte, language: current)) }
        return runs
    }

    private static func katakanaEdgeJoins(_ run: String, _ neighbor: Unicode.Scalar?, fromEnd: Bool) -> Bool {
        guard let neighbor, ImeWordBreak.properties(of: neighbor).kind == .extendNumLet else { return false }
        if !fromEnd {
            guard let first = run.unicodeScalars.first else { return false }
            return ImeWordBreak.properties(of: first).kind == .katakana
        }
        for scalar in run.unicodeScalars.reversed() {
            switch ImeWordBreak.properties(of: scalar).kind {
            case .extend, .format, .zwj: continue
            case .katakana: return true
            default: return false
            }
        }
        return false
    }

    /// Delegate only multi-scalar dictionary runs. The fallback keeps an
    /// unresolved run intact and never uses its guessed boundaries for layout.
    static func wordsWithComplexSegmenter(
        _ text: String, segment: (String, DictionaryLanguage) -> [Int]?
    ) -> [Int] {
        guard !text.isEmpty else { return [] }
        let runs = complexScriptRuns(text)
        let bytes = text.utf8, count = bytes.count
        var result = [Int]()
        func push(_ byte: Int) {
            if byte > (result.last ?? 0) { result.append(byte) }
        }
        func slice(_ range: Range<Int>) -> String {
            let lower = bytes.index(bytes.startIndex, offsetBy: range.lowerBound)
            let upper = bytes.index(lower, offsetBy: range.count)
            return String(decoding: bytes[lower..<upper], as: UTF8.self)
        }
        var cursor = 0
        for run in runs {
            let start = run.range.lowerBound, end = run.range.upperBound
            let part = slice(run.range)
            if cursor < start {
                let gap = slice(cursor..<start)
                let joined = katakanaEdgeJoins(part, gap.unicodeScalars.last, fromEnd: false)
                ImeWordBreak.visitSegments(gap) { word in
                    if !joined || cursor + word.upperBound != start { push(cursor + word.upperBound) }
                    return true
                }
            }
            if part.unicodeScalars.dropFirst().first != nil, let bounds = segment(part, run.language) {
                for relative in bounds where relative > 0 && relative < run.range.count {
                    let index = bytes.index(bytes.startIndex, offsetBy: start + relative)
                    if bytes[index] & 0xc0 != 0x80 { push(start + relative) }
                }
            }
            let following = end == count ? nil : text.unicodeScalars[bytes.index(bytes.startIndex, offsetBy: end)]
            if !katakanaEdgeJoins(part, following, fromEnd: true) { push(end) }
            cursor = end
        }
        if cursor < count {
            ImeWordBreak.visitSegments(cursor == 0 ? text : slice(cursor..<count)) { word in
                push(cursor + word.upperBound)
                return true
            }
        }
        push(count)
        return result
    }

    /// Paint and caret geometry inherit ordinary Unicode flags. A dictionary
    /// refines only strictly interior breaks of complete complex runs.
    static func refineDictionaryWords(
        _ standard: Set<Int>, in text: String, segment: (String, DictionaryLanguage) -> [Int]?
    ) -> Set<Int> {
        let runs = complexScriptRuns(text)
        guard !runs.isEmpty else { return standard }
        let bytes = text.utf8
        var result = standard
        for run in runs {
            let begin = bytes.index(bytes.startIndex, offsetBy: run.range.lowerBound)
            let end = bytes.index(begin, offsetBy: run.range.count)
            let slice = String(decoding: bytes[begin..<end], as: UTF8.self)
            guard slice.unicodeScalars.dropFirst().first != nil, let bounds = segment(slice, run.language) else { continue }
            for byte in (run.range.lowerBound + 1)..<run.range.upperBound { result.remove(byte) }
            for byte in bounds where isValidDictionaryBoundary(slice, byte) {
                result.insert(run.range.lowerBound + byte)
            }
        }
        return result
    }

    /// Word starts for waiting ASCII reader runs, expressed as byte offsets.
    public static func nonComplexWordStarts(_ text: String, maxByte: Int) -> [UInt8] {
        var result = [UInt8]()
        let limit = min(maxByte, 256)
        ImeWordBreak.visitSegments(text) { word in
            if word.lowerBound >= limit { return false }
            if word.lowerBound > 0 { result.append(UInt8(word.lowerBound)) }
            return true
        }
        return result
    }
}
