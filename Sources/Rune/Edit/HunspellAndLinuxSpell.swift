import Foundation
#if os(Linux)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// MARK: - Language Tag Matching & Shared Hunspell Engine (crates/rune-spell/src/{lib,hunspell}.rs)

/// Shared BCP 47 tag matching and pure-Swift Hunspell dictionary engine used by both
/// Linux system dictionaries (`LinuxSpellBackend`) and Web dictionary store (`WebSpellDictStore`).
public enum Hunspell: Sendable {
    public enum Encoding: Sendable, Equatable {
        case utf8
        case iso8859_1
        case iso8859_15
        case other
    }

    /// Case-insensitive BCP 47 tag match treating `-` and `_` identically (`rune_spell::tags_match`).
    public static func tagsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        return a == b
    }

    /// Filters `(tag, value)` pairs to those matching `active` tags in `active` order.
    public static func activeDicts<T>(_ dicts: [(String, T)], active: [String]) -> [T] {
        var out: [T] = []
        for wanted in active {
            if let hit = dicts.first(where: { tagsMatch($0.0, wanted) }) {
                out.append(hit.1)
            }
        }
        return out
    }

    /// Whether `word` is prose worth spellchecking: letters (optional internal apostrophe),
    /// at least 2 letters, no digits, and no uppercase letter after its first character
    /// (`hunspell::checked`).
    public static func isCheckedWord(_ word: String) -> Bool {
        let scalars = word.unicodeScalars
        var letterCount = 0
        for (idx, sc) in scalars.enumerated() {
            let isAlpha = sc.properties.isAlphabetic
            if isAlpha {
                letterCount += 1
            } else if sc != "'" && sc != "\u{2019}" {
                return false
            }
            if idx > 0 && sc.properties.isUppercase {
                return false
            }
        }
        return letterCount >= 2
    }

    /// Escapes a plain word for Hunspell `.dic` line parsing (`/` starts flags, `\` escapes)
    /// (`hunspell::escape_dic_word`).
    public static func escapeDicWord(_ word: String) -> String {
        let count = word.utf8.reduce(into: 0) { if $1 == 47 || $1 == 92 { $0 += 1 } }
        guard count > 0 else { return word }
        var out = ""
        out.reserveCapacity(word.utf8.count + count)
        for scalar in word.unicodeScalars {
            if scalar == "/" || scalar == "\\" { out.unicodeScalars.append("\\") }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    /// Detects the `.aff` `SET` encoding directive (`hunspell::detect_encoding`).
    public static func detectEncoding(_ affBytes: Data) -> Encoding {
        let raw = [UInt8](affBytes)
        let bytes: ArraySlice<UInt8> = raw.starts(with: [0xEF, 0xBB, 0xBF]) ? raw.dropFirst(3) : raw[...]
        for lineSlice in bytes.split(separator: 0x0A, omittingEmptySubsequences: false) {
            var line = Array(lineSlice)
            if line.last == 0x0D { line.removeLast() }
            let trimmed = line.drop(while: { $0 == 0x20 || $0 == 0x09 })
            guard let first = trimmed.first, first != 0x23 else { continue } // '#'
            let parts = trimmed.split(whereSeparator: { $0 == 0x20 || $0 == 0x09 }).filter { !$0.isEmpty }
            guard let kw = parts.first else { continue }
            let kwStr = String(decoding: kw, as: UTF8.self)
            if kwStr.caseInsensitiveCompare("SET") == .orderedSame {
                guard parts.count >= 2 else { return .utf8 }
                let enc = String(decoding: parts[1], as: UTF8.self).uppercased()
                if enc == "UTF-8" || enc == "UTF8" { return .utf8 }
                if enc == "ISO8859-1" || enc == "ISO-8859-1" || enc == "ISO_8859-1" || enc == "LATIN1" {
                    return .iso8859_1
                }
                if enc == "ISO8859-15" || enc == "ISO-8859-15" || enc == "ISO_8859-15" || enc == "LATIN9" {
                    return .iso8859_15
                }
                return .other
            }
        }
        return .utf8
    }

    /// Decodes raw bytes according to `encoding` (`hunspell::decode_bytes`).
    public static func decodeBytes(_ data: Data, encoding: Encoding) -> String? {
        let raw = [UInt8](data)
        switch encoding {
        case .utf8, .other:
            let slice: ArraySlice<UInt8> = raw.starts(with: [0xEF, 0xBB, 0xBF]) ? raw.dropFirst(3) : raw[...]
            return String(bytes: slice, encoding: .utf8)
        case .iso8859_1, .iso8859_15:
            func scalar(_ byte: UInt8) -> UnicodeScalar {
                if encoding == .iso8859_15 {
                    switch byte {
                    case 0xA4: return "€"
                    case 0xA6: return "Š"
                    case 0xA8: return "š"
                    case 0xB4: return "Ž"
                    case 0xB8: return "ž"
                    case 0xBC: return "Œ"
                    case 0xBD: return "œ"
                    case 0xBE: return "Ÿ"
                    default: break
                    }
                }
                return UnicodeScalar(byte)
            }
            var result = ""
            result.reserveCapacity(raw.reduce(0) { $0 + scalar($1).utf8.count })
            for byte in raw { result.unicodeScalars.append(scalar(byte)) }
            return result
        }
    }

    /// Decodes a Hunspell `.aff` / `.dic` byte pair honoring `.aff` `SET` (`hunspell::decode_pair`).
    public static func decodePair(aff: Data, dic: Data) -> (aff: String, dic: String)? {
        let enc = detectEncoding(aff)
        guard let affStr = decodeBytes(aff, encoding: enc),
              let dicStr = decodeBytes(dic, encoding: enc) else {
            return nil
        }
        return (affStr, dicStr)
    }

    /// Parses a Hunspell `.aff` / `.dic` byte pair into a `HunspellDictionary` (`hunspell::parse`).
    public static func parse(aff: Data, dic: Data) -> HunspellDictionary? {
        guard let (affStr, dicStr) = decodePair(aff: aff, dic: dic) else { return nil }
        return HunspellDictionary(aff: affStr, dic: dicStr)
    }

    /// Misspelled UTF-8 byte ranges in `text` across `dicts`: a word is misspelled only when
    /// EVERY active dictionary rejects it (`hunspell::misspelled`).
    public static func misspelled(dicts: [HunspellDictionary], text: String) -> [Range<Int>] {
        guard !dicts.isEmpty, !text.isEmpty else { return [] }
        var out: [Range<Int>] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            while idx < text.endIndex && text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            guard idx < text.endIndex else { break }
            let chunkStart = idx
            while idx < text.endIndex && !text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            let chunk = text[chunkStart..<idx]
            if chunk.contains(where: { "/@`_\\=<> {}".contains($0) && $0 != " " }) || chunk.contains("::") {
                continue
            }
            let chunkByteOffset = text.utf8.distance(from: text.startIndex, to: chunkStart)
            let chunkStr = String(chunk)
            let ends = TextSegmenter.words(chunkStr)
            var segStart = 0
            for segEnd in ends {
                let sIdx = chunkStr.utf8.index(chunkStr.startIndex, offsetBy: segStart)
                let eIdx = chunkStr.utf8.index(chunkStr.startIndex, offsetBy: segEnd)
                let word = String(chunkStr[sIdx..<eIdx])
                if isCheckedWord(word) && dicts.allSatisfy({ !$0.check(word) }) {
                    out.append((chunkByteOffset + segStart)..<(chunkByteOffset + segEnd))
                }
                segStart = segEnd
            }
        }
        return out
    }

    /// Deduplicated spelling suggestions across `dicts` in dictionary order (`hunspell::suggest`).
    public static func suggest(dicts: [HunspellDictionary], word: String, limit: Int = 5) -> [String] {
        var out: [String] = []
        for d in dicts {
            for s in d.suggest(word) {
                if !out.contains(s) {
                    out.append(s)
                    if out.count >= limit { return out }
                }
            }
        }
        return out
    }
}

/// Pure-Swift Hunspell `.aff`/`.dic` dictionary with affix expansion, `REP` replacements, and
/// edit-distance suggestions (`spellbook::Dictionary` equivalent).
public struct HunspellDictionary: Sendable {
    public struct AffixRule: Sendable, Hashable {
        public var strip: String
        public var add: String
        public var condition: String
    }

    public struct AffixGroup: Sendable, Hashable {
        public var flag: String
        public var isPrefix: Bool
        public var crossProduct: Bool
        public var rules: [AffixRule]
    }

    private var words: [String: Set<String>] = [:]
    private var lowerIndex: [String: [String]] = [:]
    private var prefixes: [String: AffixGroup] = [:]
    private var suffixes: [String: AffixGroup] = [:]
    private var replacements: [(from: String, to: String)] = []
    private var tryChars: String = "esianrtolcdugmphbyfvkwz"
    private var flagMode: FlagMode = .singleChar

    private enum FlagMode: Sendable {
        case singleChar
        case longTwoChar
        case numeric
        case utf8
    }

    public init?(aff: String, dic: String) {
        parseAff(aff)
        guard parseDic(dic) else { return nil }
    }

    private mutating func parseAff(_ aff: String) {
        let lines = aff.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let cmd = parts.first?.uppercased() else { continue }
            switch cmd {
            case "FLAG":
                if parts.count >= 2 {
                    switch parts[1].lowercased() {
                    case "long": flagMode = .longTwoChar
                    case "num": flagMode = .numeric
                    case "utf-8": flagMode = .utf8
                    default: flagMode = .singleChar
                    }
                }
            case "TRY":
                if parts.count >= 2 { tryChars = parts[1] }
            case "REP":
                if parts.count >= 3 {
                    replacements.append((parts[1], parts[2]))
                }
            case "PFX", "SFX":
                let isPrefix = (cmd == "PFX")
                guard parts.count >= 4 else { continue }
                let flag = parts[1]
                if parts.count == 4 && (parts[2] == "Y" || parts[2] == "N") && Int(parts[3]) != nil {
                    let group = AffixGroup(flag: flag, isPrefix: isPrefix, crossProduct: parts[2] == "Y", rules: [])
                    if isPrefix { prefixes[flag] = group } else { suffixes[flag] = group }
                } else if parts.count >= 5 {
                    let strip = parts[2] == "0" ? "" : parts[2]
                    let addRaw = parts[3] == "0" ? "" : parts[3]
                    let add = addRaw.split(separator: "/", maxSplits: 1).first.map(String.init) ?? addRaw
                    let cond = parts[4]
                    let rule = AffixRule(strip: strip, add: add, condition: cond)
                    if isPrefix {
                        prefixes[flag, default: AffixGroup(flag: flag, isPrefix: true, crossProduct: false, rules: [])].rules.append(rule)
                    } else {
                        suffixes[flag, default: AffixGroup(flag: flag, isPrefix: false, crossProduct: false, rules: [])].rules.append(rule)
                    }
                }
            default:
                break
            }
        }
    }

    private mutating func parseDic(_ dic: String) -> Bool {
        let lines = dic.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        var sawCount = false
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if !sawCount {
                sawCount = true
                // First non-empty line in a valid .dic is typically the entry count.
                let firstTok = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
                if Int(firstTok) != nil {
                    continue
                }
            }
            add(line)
        }
        return sawCount
    }

    /// Adds a `.dic` line (or escaped plain word via `Hunspell.escapeDicWord`) to this dictionary.
    public mutating func add(_ dicLine: String) {
        let trimmed = dicLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Strip morphological fields after unescaped whitespace/tab.
        let token = trimmed.split(maxSplits: 1, whereSeparator: { $0 == "\t" || $0 == " " }).first.map(String.init) ?? trimmed
        var stem = ""
        var flagPart: String? = nil
        var escaped = false
        var idx = token.startIndex
        while idx < token.endIndex {
            let ch = token[idx]
            if escaped {
                stem.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "/" {
                flagPart = String(token[token.index(after: idx)...])
                break
            } else {
                stem.append(ch)
            }
            idx = token.index(after: idx)
        }
        guard !stem.isEmpty else { return }
        let flags = parseFlags(flagPart)
        var existing = words[stem] ?? []
        existing.formUnion(flags)
        words[stem] = existing
        let low = stem.lowercased()
        if !(lowerIndex[low]?.contains(stem) ?? false) {
            lowerIndex[low, default: []].append(stem)
        }
    }

    private func parseFlags(_ raw: String?) -> Set<String> {
        guard let raw, !raw.isEmpty else { return [] }
        switch flagMode {
        case .singleChar, .utf8:
            return Set(raw.map { String($0) })
        case .longTwoChar:
            var out = Set<String>()
            var it = raw.startIndex
            while it < raw.endIndex {
                let next = raw.index(it, offsetBy: 2, limitedBy: raw.endIndex) ?? raw.endIndex
                out.insert(String(raw[it..<next]))
                it = next
            }
            return out
        case .numeric:
            return Set(raw.split(separator: ",").map(String.init))
        }
    }

    /// Returns `true` if `word` is accepted by the dictionary (exact, case-folded, or via affixes).
    public func check(_ word: String) -> Bool {
        guard !word.isEmpty else { return true }
        let normalized = word.replacingOccurrences(of: "\u{2019}", with: "'")
        if checkExact(normalized) { return true }
        // Capitalized sentence-initial form (e.g. "Hello" matching "hello") or ALL-CAPS.
        let lower = normalized.lowercased()
        if lower != normalized {
            if checkExact(lower) { return true }
            // Title-case check for ALL-CAPS words matching proper nouns ("PARIS" -> "Paris").
            if let first = lower.first {
                let titled = String(first).uppercased() + lower.dropFirst()
                if titled != normalized && checkExact(titled) { return true }
            }
        }
        return false
    }

    private func checkExact(_ word: String) -> Bool {
        if words[word] != nil { return true }
        // Check suffixes directly.
        for (flag, group) in suffixes {
            for rule in group.rules {
                if let stem = reverseSuffix(word, rule: rule) {
                    if let flags = words[stem], flags.contains(flag) {
                        return true
                    }
                    if group.crossProduct {
                        for (pFlag, pGroup) in prefixes where pGroup.crossProduct {
                            for pRule in pGroup.rules {
                                if let root = reversePrefix(stem, rule: pRule),
                                   let flags = words[root], flags.contains(flag), flags.contains(pFlag) {
                                    return true
                                }
                            }
                        }
                    }
                }
            }
        }
        // Check prefixes directly.
        for (flag, group) in prefixes {
            for rule in group.rules {
                if let stem = reversePrefix(word, rule: rule),
                   let flags = words[stem], flags.contains(flag) {
                    return true
                }
            }
        }
        return false
    }

    private func reverseSuffix(_ word: String, rule: AffixRule) -> String? {
        guard rule.add.isEmpty || word.hasSuffix(rule.add) else { return nil }
        let base = rule.add.isEmpty ? word : String(word.dropLast(rule.add.count))
        let stem = base + rule.strip
        guard matchesCondition(stem, condition: rule.condition, atEnd: true) else { return nil }
        return stem
    }

    private func reversePrefix(_ word: String, rule: AffixRule) -> String? {
        guard rule.add.isEmpty || word.hasPrefix(rule.add) else { return nil }
        let base = rule.add.isEmpty ? word : String(word.dropFirst(rule.add.count))
        let stem = rule.strip + base
        guard matchesCondition(stem, condition: rule.condition, atEnd: false) else { return nil }
        return stem
    }

    private func matchesCondition(_ word: String, condition: String, atEnd: Bool) -> Bool {
        if condition == "." || condition.isEmpty { return true }
        // Parse Hunspell character-class condition tokens (`.`, `c`, `[abc]`, `[^abc]`).
        enum CondAtom {
            case any
            case exact(Character)
            case set(Set<Character>, negated: Bool)
        }
        var atoms: [CondAtom] = []
        var i = condition.startIndex
        while i < condition.endIndex {
            let ch = condition[i]
            if ch == "." {
                atoms.append(.any)
                i = condition.index(after: i)
            } else if ch == "[" {
                var j = condition.index(after: i)
                var negated = false
                if j < condition.endIndex && condition[j] == "^" {
                    negated = true
                    j = condition.index(after: j)
                }
                var chars = Set<Character>()
                while j < condition.endIndex && condition[j] != "]" {
                    chars.insert(condition[j])
                    j = condition.index(after: j)
                }
                atoms.append(.set(chars, negated: negated))
                i = (j < condition.endIndex) ? condition.index(after: j) : j
            } else {
                atoms.append(.exact(ch))
                i = condition.index(after: i)
            }
        }
        let chars = Array(word)
        guard chars.count >= atoms.count else { return false }
        let start = atEnd ? (chars.count - atoms.count) : 0
        for (offset, atom) in atoms.enumerated() {
            let c = chars[start + offset]
            switch atom {
            case .any: continue
            case .exact(let e): if c != e { return false }
            case .set(let s, let neg): if s.contains(c) == neg { return false }
            }
        }
        return true
    }

    /// Generates spelling suggestions for `word` via `REP` rules and 1–2 edit distance search.
    public func suggest(_ word: String, limit: Int = 5) -> [String] {
        guard !word.isEmpty else { return [] }
        let normalized = word.replacingOccurrences(of: "\u{2019}", with: "'")
        let capitalized = normalized.first.map(\.isUppercase) ?? false
        var candidates: [String] = []

        func consider(_ candidate: String) {
            guard !candidates.contains(candidate), check(candidate) else { return }
            candidates.append(candidate)
        }

        // 1. Apply explicit `REP` substitution pairs from `.aff`.
        for (from, to) in replacements where !from.isEmpty {
            var searchStart = normalized.startIndex
            while let r = normalized.range(of: from, range: searchStart..<normalized.endIndex) {
                var mutated = normalized
                mutated.replaceSubrange(r, with: to)
                consider(mutated)
                searchStart = r.upperBound
            }
        }

        // 2. Single-edit candidates (deletion, transposition, substitution, insertion).
        let lower = normalized.lowercased()
        let chars = Array(lower)
        let tryList = Array(tryChars)

        // Deletions
        for i in 0..<chars.count {
            var c = chars; c.remove(at: i)
            consider(String(c))
        }
        // Adjacent transpositions
        if chars.count >= 2 {
            for i in 0..<(chars.count - 1) {
                var c = chars; c.swapAt(i, i + 1)
                consider(String(c))
            }
        }
        // Substitutions
        for i in 0..<chars.count {
            for sub in tryList where sub != chars[i] {
                var c = chars; c[i] = sub
                consider(String(c))
                if candidates.count >= limit * 2 { break }
            }
        }
        // Insertions
        for i in 0...chars.count {
            for ins in tryList {
                var c = chars; c.insert(ins, at: i)
                consider(String(c))
                if candidates.count >= limit * 2 { break }
            }
        }

        // 3. Fallback scan of known dictionary stems within Levenshtein distance <= 2.
        if candidates.count < limit {
            var scored: [(String, Int)] = []
            for stem in words.keys {
                if abs(stem.count - lower.count) > 2 { continue }
                let d = editDistance(lower, stem.lowercased(), maxDist: 2)
                if d <= 2 {
                    scored.append((stem, d))
                }
            }
            scored.sort { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                return lhs.0 < rhs.0
            }
            for (stem, _) in scored {
                if !candidates.contains(stem) {
                    candidates.append(stem)
                    if candidates.count >= limit { break }
                }
            }
        }

        if capitalized {
            candidates = candidates.map { cand in
                guard let first = cand.first else { return cand }
                return String(first).uppercased() + cand.dropFirst()
            }
        }
        return Array(candidates.prefix(limit))
    }

    private func editDistance(_ a: String, _ b: String, maxDist: Int) -> Int {
        let sa = Array(a), sb = Array(b)
        if abs(sa.count - sb.count) > maxDist { return maxDist + 1 }
        if sa.isEmpty { return sb.count }
        if sb.isEmpty { return sa.count }
        var prev = Array(0...sb.count)
        var cur = Array(repeating: 0, count: sb.count + 1)
        for i in 1...sa.count {
            cur[0] = i
            var rowMin = i
            for j in 1...sb.count {
                let cost = sa[i - 1] == sb[j - 1] ? 0 : 1
                var best = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                if i > 1 && j > 1 && sa[i - 1] == sb[j - 2] && sa[i - 2] == sb[j - 1] {
                    best = min(best, (i == 2 ? j - 2 : prev[j - 1]) + 1)
                }
                cur[j] = best
                if best < rowMin { rowMin = best }
            }
            if rowMin > maxDist { return maxDist + 1 }
            swap(&prev, &cur)
        }
        return prev[sb.count]
    }
}

// MARK: - Linux Hunspell Backend (crates/rune-spell/src/linux.rs)

/// A discovered Hunspell dictionary pair on disk (`rune_spell::linux::DictEntry`).
public struct SpellDictEntry: Sendable, Equatable, Hashable {
    public var tag: String
    public var aff: URL
    public var dic: URL

    public init(tag: String, aff: URL, dic: URL) {
        self.tag = tag
        self.aff = aff
        self.dic = dic
    }
}

/// Process-shared Linux Hunspell spellcheck backend (`rune_spell::linux::LinuxBackend`).
/// Cross-platform and directly testable on macOS against temporary dictionary directories.
public final class LinuxSpellBackend: @unchecked Sendable {
    public static let offThread: Bool = true
    public static let maxDiscoveredDicts: Int = 256
    public static let maxDictFileBytes: UInt64 = 32 * 1024 * 1024
    public static let maxLoadedDicts: Int = 8
    public static let maxLoadedBytes: Int = 64 * 1024 * 1024
    public static let maxLearnedWords: Int = 4096
    public static let maxLearnedWordBytes: Int = 256

    public static let systemDirs: [String] = [
        "/usr/local/share/hunspell",
        "/usr/share/hunspell",
        "/usr/share/myspell/dicts",
        "/usr/share/myspell",
    ]

    private struct LoadedDict {
        var tag: String
        var bytes: Int
        var dict: HunspellDictionary
    }

    private struct LoadedState {
        var generation: UInt64 = .max
        var dicts: [LoadedDict] = []
        var learned: [String] = []
    }

    private let dirsProvider: @Sendable () -> [URL]
    private let preferredProvider: @Sendable () -> [String]
    private let lock = NSLock()
    private var cachedCatalog: [SpellDictEntry]? = nil
    private var state = LoadedState()

    public init(dirs: [URL], preferred: [String] = []) {
        self.dirsProvider = { dirs }
        self.preferredProvider = { preferred }
    }

    public static func system() -> LinuxSpellBackend {
        LinuxSpellBackend(
            dirsProvider: {
                Self.searchDirs { key in ProcessInfo.processInfo.environment[key] }
            },
            preferredProvider: {
                Self.preferredLanguages { key in ProcessInfo.processInfo.environment[key] }
            }
        )
    }

    private init(
        dirsProvider: @escaping @Sendable () -> [URL],
        preferredProvider: @escaping @Sendable () -> [String]
    ) {
        self.dirsProvider = dirsProvider
        self.preferredProvider = preferredProvider
    }

    public func catalog() -> [SpellDictEntry] {
        lock.lock()
        if let cached = cachedCatalog {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let discovered = Self.discover(in: dirsProvider())
        lock.lock()
        if let cached = cachedCatalog {
            lock.unlock()
            return cached
        }
        cachedCatalog = discovered
        lock.unlock()
        return discovered
    }

    public func available() -> [String] {
        catalog().map(\.tag)
    }

    public func preferred() -> [String] {
        preferredProvider()
    }

    public func loadedTags() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return state.dicts.map(\.tag)
    }

    private func ensureLoaded(
        generation: UInt64,
        active: [String],
        currentGeneration: () -> UInt64
    ) -> [HunspellDictionary] {
        let (existing, learned): ([LoadedDict], [String]) = {
            lock.lock()
            defer { lock.unlock() }
            if state.generation == generation {
                return (state.dicts, [])
            }
            return (state.dicts, state.learned)
        }()

        lock.lock()
        if state.generation == generation {
            let ready = state.dicts.map(\.dict)
            lock.unlock()
            return ready
        }
        lock.unlock()

        let entries = catalog()
        var next: [LoadedDict] = []
        var totalBytes = 0

        for wanted in active.prefix(Self.maxLoadedDicts) {
            if next.contains(where: { Hunspell.tagsMatch($0.tag, wanted) }) {
                continue
            }
            if let reused = existing.first(where: { Hunspell.tagsMatch($0.tag, wanted) }) {
                if !next.isEmpty && totalBytes + reused.bytes > Self.maxLoadedBytes {
                    continue
                }
                totalBytes += reused.bytes
                next.append(reused)
                continue
            }
            guard let entry = entries.first(where: { Hunspell.tagsMatch($0.tag, wanted) }),
                  let (aff, dic) = Self.readPair(aff: entry.aff, dic: entry.dic) else {
                continue
            }
            let fileBytes = aff.count + dic.count
            if !next.isEmpty && totalBytes + fileBytes > Self.maxLoadedBytes {
                continue
            }
            guard var dict = Hunspell.parse(aff: aff, dic: dic) else {
                continue
            }
            for word in learned {
                dict.add(Hunspell.escapeDicWord(word))
            }
            totalBytes += fileBytes
            next.append(LoadedDict(tag: entry.tag, bytes: fileBytes, dict: dict))
        }

        lock.lock()
        defer { lock.unlock() }
        let extraLearned = state.learned.count > learned.count ? Array(state.learned[learned.count...]) : []
        if !extraLearned.isEmpty {
            for i in next.indices {
                for word in extraLearned {
                    next[i].dict.add(Hunspell.escapeDicWord(word))
                }
            }
        }
        if state.generation == generation {
            return state.dicts.map(\.dict)
        }
        if currentGeneration() == generation {
            state.generation = generation
            state.dicts = next
            return state.dicts.map(\.dict)
        }
        return next.map(\.dict)
    }

    public func misspelled(
        generation: UInt64,
        active: [String],
        text: String,
        currentGeneration: () -> UInt64 = { 0 }
    ) -> [Range<Int>] {
        let dicts = ensureLoaded(generation: generation, active: active, currentGeneration: currentGeneration)
        return Hunspell.misspelled(dicts: dicts, text: text)
    }

    public func suggest(
        generation: UInt64,
        active: [String],
        word: String,
        currentGeneration: () -> UInt64 = { 0 }
    ) -> [String] {
        let dicts = ensureLoaded(generation: generation, active: active, currentGeneration: currentGeneration)
        return Hunspell.suggest(dicts: dicts, word: word)
    }

    public func learn(_ rawWord: String) {
        let word = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, word.utf8.count <= Self.maxLearnedWordBytes else { return }
        let escaped = Hunspell.escapeDicWord(word)
        lock.lock()
        defer { lock.unlock() }
        if state.learned.count < Self.maxLearnedWords && !state.learned.contains(word) {
            state.learned.append(word)
        }
        for i in state.dicts.indices {
            state.dicts[i].dict.add(escaped)
        }
    }

    // MARK: - Tag Normalization & Discovery

    /// Normalizes a Hunspell filename stem or POSIX locale tag into canonical BCP 47
    /// (`en_US` -> `en-US`, `zh_hans` -> `zh-Hans`, `de_at` -> `de-AT`) (`linux::normalize_tag`).
    public static func normalizeTag(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "_" })
        var out = ""
        out.reserveCapacity(trimmed.count)
        for (idx, partSub) in parts.enumerated() {
            let part = String(partSub)
            let bytes = Array(part.utf8)
            guard !bytes.isEmpty, bytes.allSatisfy(isASCIIAlnum) else { return nil }
            if idx == 0 {
                guard (2...8).contains(bytes.count), bytes.allSatisfy(isASCIIAlpha) else { return nil }
                out.append(part.lowercased())
            } else {
                out.append("-")
                if idx == 1 && bytes.count == 4 && bytes.allSatisfy(isASCIIAlpha) {
                    let lower = part.lowercased()
                    if let first = lower.first {
                        out.append(String(first).uppercased())
                        out.append(contentsOf: lower.dropFirst())
                    }
                } else if (idx == 1 || idx == 2) && bytes.count == 2 && bytes.allSatisfy(isASCIIAlpha) {
                    out.append(part.uppercased())
                } else {
                    out.append(part)
                }
            }
        }
        return out
    }

    /// Resolves Linux Hunspell search directories in priority order (`linux::search_dirs_from`).
    public static func searchDirs(from env: (String) -> String?) -> [URL] {
        var dirs: [URL] = []
        func pushUnique(_ url: URL) {
            let std = url.standardizedFileURL
            if !std.path.isEmpty && !dirs.contains(std) {
                dirs.append(std)
            }
        }

        if let dicpath = env("DICPATH"), !dicpath.isEmpty {
            for part in dicpath.split(separator: ":") where !part.isEmpty {
                pushUnique(URL(fileURLWithPath: String(part)))
            }
        }

        if let xdgHome = env("XDG_DATA_HOME"), !xdgHome.isEmpty, xdgHome.hasPrefix("/") {
            pushUnique(URL(fileURLWithPath: xdgHome).appendingPathComponent("hunspell"))
        } else if let home = env("HOME"), !home.isEmpty {
            pushUnique(
                URL(fileURLWithPath: home)
                    .appendingPathComponent(".local")
                    .appendingPathComponent("share")
                    .appendingPathComponent("hunspell")
            )
        }

        if let xdgDirs = env("XDG_DATA_DIRS"), !xdgDirs.isEmpty {
            for part in xdgDirs.split(separator: ":") {
                let s = String(part)
                if s.hasPrefix("/") {
                    pushUnique(URL(fileURLWithPath: s).appendingPathComponent("hunspell"))
                }
            }
        }

        for sys in systemDirs {
            pushUnique(URL(fileURLWithPath: sys))
        }
        return dirs
    }

    /// Parses POSIX preferred languages from `LANGUAGE`, `LC_ALL`, `LC_MESSAGES`, and `LANG`
    /// (`linux::preferred_from`).
    public static func preferredLanguages(from env: (String) -> String?) -> [String] {
        var out: [String] = []
        var rawCandidates: [String] = []
        if let language = env("LANGUAGE"), !language.isEmpty {
            rawCandidates.append(contentsOf: language.split(separator: ":").map(String.init))
        }
        for key in ["LC_ALL", "LC_MESSAGES", "LANG"] {
            if let v = env(key), !v.isEmpty {
                rawCandidates.append(v)
            }
        }
        for raw in rawCandidates {
            let base = raw.split(maxSplits: 1, whereSeparator: { $0 == "." || $0 == "@" })
                .first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if base.isEmpty || base.caseInsensitiveCompare("C") == .orderedSame || base.caseInsensitiveCompare("POSIX") == .orderedSame {
                continue
            }
            guard let tag = normalizeTag(base) else { continue }
            if !out.contains(where: { Hunspell.tagsMatch($0, tag) }) {
                out.append(tag)
            }
        }
        return out
    }

    /// Scans `dirs` in priority order for `<stem>.aff` + `<stem>.dic` pairs (`linux::discover_in`).
    public static func discover(in dirs: [URL]) -> [SpellDictEntry] {
        let fm = FileManager.default
        var found: [SpellDictEntry] = []
        for dir in dirs {
            if found.count >= maxDiscoveredDicts { break }
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) else {
                continue
            }
            var pairs: [String: (aff: URL?, dic: URL?)] = [:]
            for url in items {
                let ext = url.pathExtension.lowercased()
                let isAff = ext == "aff"
                let isDic = ext == "dic"
                guard isAff || isDic else { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                guard !stem.isEmpty else { continue }
                #if os(Linux)
                // Distro dictionaries commonly use symlinked pairs. Check
                // their targets and skip sockets and FIFOs during discovery.
                var info = stat()
                guard fstatat(AT_FDCWD, url.path, &info, 0) == 0,
                      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { continue }
                #else
                let resolved = url.resolvingSymlinksInPath()
                guard let attrs = try? fm.attributesOfItem(atPath: resolved.path),
                      attrs[.type] as? FileAttributeType == .typeRegular else { continue }
                #endif
                var slot = pairs[stem] ?? (nil, nil)
                if isAff { slot.aff = url } else { slot.dic = url }
                pairs[stem] = slot
            }
            for stem in pairs.keys.sorted() {
                if found.count >= maxDiscoveredDicts { break }
                guard let pair = pairs[stem], let aff = pair.aff, let dic = pair.dic else { continue }
                guard let tag = normalizeTag(stem) else { continue }
                if found.contains(where: { Hunspell.tagsMatch($0.tag, tag) }) { continue }
                found.append(SpellDictEntry(tag: tag, aff: aff, dic: dic))
            }
        }
        return found
    }

    static func readBounded(_ url: URL) -> Data? {
        #if os(Linux) || canImport(Darwin)
        // Inspect the opened file, not an earlier resolution of the path.
        // Even if the dictionary changes while reading, stop at the byte
        // after the limit. Nonblocking open also handles a replaced FIFO.
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY)
        guard descriptor >= 0 else { return nil }
        defer { _ = close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size >= 0, UInt64(info.st_size) <= maxDictFileBytes else { return nil }
        let limit = Int(maxDictFileBytes)
        var data = Data(capacity: Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                read(descriptor, $0.baseAddress, min($0.count, limit + 1 - data.count))
            }
            if count == 0 { return data }
            if count < 0 && errno == EINTR { continue }
            guard count > 0, count <= limit - data.count else { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        #else
        let resolved = url.resolvingSymlinksInPath()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.path),
              let type = attrs[.type] as? FileAttributeType,
              type == .typeRegular,
              let size = attrs[.size] as? NSNumber,
              size.uint64Value <= maxDictFileBytes else {
            return nil
        }
        guard let data = try? Data(contentsOf: resolved), data.count <= maxDictFileBytes else { return nil }
        return data
        #endif
    }

    private static func readPair(aff: URL, dic: URL) -> (Data, Data)? {
        guard let a = readBounded(aff), let d = readBounded(dic) else { return nil }
        return (a, d)
    }

    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    private static func isASCIIAlnum(_ b: UInt8) -> Bool {
        isASCIIAlpha(b) || (b >= 0x30 && b <= 0x39)
    }
}

// MARK: - Web Multi-Tag Dictionary Store (crates/rune-spell/src/web.rs)

/// Weakly-referenced wake handle for `WebSpellDictStore` (`Arc<rune_core::live::Wake>`).
public final class SpellWakeHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var _count: Int = 0
    private let onNotify: (@Sendable () -> Void)?

    public init(onNotify: (@Sendable () -> Void)? = nil) {
        self.onNotify = onNotify
    }

    public var notifyCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }

    public func notify() {
        lock.lock()
        _count += 1
        lock.unlock()
        onNotify?()
    }
}

private struct WeakSpellWake: @unchecked Sendable {
    weak var value: SpellWakeHandle?
}

/// Multi-tag dictionary fetch state & per-dictionary waiter store (`rune_spell::web::DictStore<T>`).
public struct WebSpellDictStore<T: Sendable>: @unchecked Sendable {
    private enum Entry {
        case loading([WeakSpellWake])
        case ready(T)
        case failed
    }

    private var dicts: [(tag: String, state: Entry)] = []

    public init() {}

    /// Ensures every tag in `tags` is tracked, registering `wake` on each dictionary still loading.
    /// Returns `(allReady, newlyStartedTags)` (`DictStore::prepare`).
    public mutating func prepare(
        tags: [String],
        wake: SpellWakeHandle? = nil
    ) -> (allReady: Bool, newlyStarted: [String]) {
        var ready = true
        var toLoad: [String] = []
        for tag in tags {
            if let idx = dicts.firstIndex(where: { Hunspell.tagsMatch($0.tag, tag) }) {
                if case var .loading(waiters) = dicts[idx].state {
                    if let wake {
                        Self.pushWaiter(&waiters, wake)
                    }
                    dicts[idx].state = .loading(waiters)
                    ready = false
                }
            } else {
                var waiters: [WeakSpellWake] = []
                if let wake {
                    waiters.append(WeakSpellWake(value: wake))
                }
                dicts.append((tag, .loading(waiters)))
                toLoad.append(tag)
                ready = false
            }
        }
        return (ready, toLoad)
    }

    /// Completes `tag` with `result` (`.ready` if non-nil, `.failed` if nil), returning ONLY the
    /// live waiters registered for `tag` while leaving every other loading dictionary's waiters intact
    /// (`DictStore::finish`).
    public mutating func finish(tag: String, result: T?) -> [SpellWakeHandle] {
        guard let idx = dicts.firstIndex(where: { Hunspell.tagsMatch($0.tag, tag) }) else {
            return []
        }
        let next: Entry = result.map { .ready($0) } ?? .failed
        let previous = dicts[idx].state
        dicts[idx].state = next
        if case let .loading(waiters) = previous {
            return waiters.compactMap(\.value)
        }
        return []
    }

    /// Ready dictionaries matching `active` (`DictStore::active_ready`).
    public func activeReady(active: [String]) -> [T] {
        var out: [T] = []
        for wanted in active {
            if let entry = dicts.first(where: { Hunspell.tagsMatch($0.tag, wanted) }),
               case let .ready(val) = entry.state {
                out.append(val)
            }
        }
        return out
    }

    /// Applies `body` to every ready dictionary matching `active` (`DictStore::for_each_active_ready_mut`).
    public mutating func forEachActiveReadyMut(active: [String], _ body: (inout T) -> Void) {
        for idx in dicts.indices {
            if active.contains(where: { Hunspell.tagsMatch(dicts[idx].tag, $0) }),
               case var .ready(val) = dicts[idx].state {
                body(&val)
                dicts[idx].state = .ready(val)
            }
        }
    }

    private static func pushWaiter(_ waiters: inout [WeakSpellWake], _ wake: SpellWakeHandle) {
        var seen = false
        waiters = waiters.filter { w in
            guard let existing = w.value else { return false }
            if existing === wake { seen = true }
            return true
        }
        if !seen {
            waiters.append(WeakSpellWake(value: wake))
        }
    }
}
