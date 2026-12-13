#if os(Windows)
import CRuneDesktopText
import Dispatch
internal import _FoundationICU

enum WindowsWordSegmenter {
    private static let dictionaries = DictionaryLoadTable()

    // The hooks remain in the host, but ASCII windows need no DLL or worker.
    static func start() {}

    static func firstFramePresented() {
        let pending = dictionaries.firstFramePresented()
        for language in DictionaryLanguage.allCases where pending & language.bit != 0 {
            _ = ready(language)
        }
    }

    private static func ready(_ language: DictionaryLanguage) -> Bool {
        switch dictionaries.encounter(language) {
        case .useICU: return true
        case .fallback: return false
        case .warmAndFallback:
            DispatchQueue.global(qos: .utility).async {
                // Use one temporary iterator during startup. Only the actual
                // editor thread should retain the per-language iterator.
                let success = bounds(language.sample, language, reuse: false) != nil
                dictionaries.transition(language, success ? .warmSucceeded : .warmFailed)
            }
            return false
        }
    }

    private static func bounds(_ text: String, _ language: DictionaryLanguage, reuse: Bool = true) -> [Int]? {
        DictionaryScratch.withOffsets(text) { pointer, units, ends in
            rune_windows_dictionary_word_ends(Int32(language.rawValue), pointer, units, ends, reuse ? 1 : 0)
        }
    }

    static func wordBounds(_ text: String, _ language: DictionaryLanguage) -> [Int]? {
        guard ready(language) else { return nil }
        return bounds(text, language)
    }

    /// Before System32's dictionaries are ready ICU4X uses the rule-based
    /// word breaks, grouping contiguous complex-script text by language.
    static func ruleBasedBoundaries(in text: String) -> [Int] {
        var ends = Set(text.ranges(of: #/\b/#.wordBoundaryKind(.default)).map {
            text.utf8.distance(from: text.startIndex, to: $0.lowerBound)
        })
        if text.utf8.contains(where: { $0 >= 0xe0 }) {
            func dictionaryScript(_ c: Unicode.Scalar) -> Int32? {
                guard c.value >= 0xe00 else { return nil }
                let code = Int32(c.value)
                let script = swift_u_getIntPropertyValue(code, UCHAR_SCRIPT)
                switch script {
                case Int32(USCRIPT_THAI.rawValue), Int32(USCRIPT_LAO.rawValue),
                     Int32(USCRIPT_KHMER.rawValue), Int32(USCRIPT_MYANMAR.rawValue):
                    return swift_u_getIntPropertyValue(code, UCHAR_LINE_BREAK) == Int32(U_LB_COMPLEX_CONTEXT.rawValue) ? script : nil
                case Int32(USCRIPT_HAN.rawValue), Int32(USCRIPT_HIRAGANA.rawValue):
                    return Int32(USCRIPT_HAN.rawValue)
                default:
                    return nil
                }
            }
            var last: Int32?, byte = 0
            for scalar in text.unicodeScalars {
                let script = dictionaryScript(scalar)
                if script != last { ends.insert(byte) }
                else if script != nil { ends.remove(byte) }
                last = script
                byte += scalar.utf8.count
            }
        }
        ends.remove(0)
        return ends.sorted()
    }

    /// Replace only the interior word flags of ready dictionary runs,
    /// leaving the caller's supplied UAX word flags untouched elsewhere.
    static func visualWordBreaks(_ standard: Set<Int>, in text: String) -> Set<Int> {
        TextSegmenter.refineDictionaryWords(standard, in: text, segment: wordBounds)
    }

    /// The optional query exposes dictionary readiness to desktop hosts.
    /// Selection itself uses all ready languages and keeps cold runs intact.
    static func boundaries(in text: String) -> [Int]? {
        var complete = true
        let ends = TextSegmenter.wordsWithComplexSegmenter(text) { run, language in
            let found = wordBounds(run, language)
            if found == nil { complete = false }
            return found
        }
        return complete ? ends : nil
    }
}
#endif
