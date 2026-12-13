#if os(Windows) || os(Linux)
import CRuneDesktopServices
import Foundation

private final class SpellStrings {
    var values: [String] = []
}

private func collectSpellString(_ context: UnsafeMutableRawPointer?, _ value: UnsafePointer<CChar>?) {
    guard let context, let value, let string = String(validatingCString: value) else { return }
    Unmanaged<SpellStrings>.fromOpaque(context).takeUnretainedValue().values.append(string)
}

private final class SpellRanges {
    let size: Int
    var values: [Range<Int>] = []

    init(size: Int) { self.size = size }
}

private func collectSpellRange(_ context: UnsafeMutableRawPointer?, _ start: Int, _ length: Int) {
    guard let context else { return }
    let result = Unmanaged<SpellRanges>.fromOpaque(context).takeUnretainedValue()
    guard start >= 0, length > 0, length <= result.size, start <= result.size - length else { return }
    result.values.append(start..<(start + length))
}

/// Uses the host dictionaries for spelling and retains their original UTF-8 positions.
final class DesktopSpellChecker: DictionarySpellCheckBackend, @unchecked Sendable {
    private var installed: [String]?
    var dictionariesReady: Bool { lock.withLock { installed != nil } }
    private let lock = NSLock()
    private let fallback = CustomDictionarySpellChecker()
    private var languages: [String] = []
    private var ignored: Set<String> = []
    private var generation: UInt64 = 0

    // Canonically equivalent Swift Strings can have different UTF-8 byte ranges.
    private var cache = SpellRangeCache<Data>()
    private let memory = SpellCacheMemory()

    var installedLanguages: [String] {
        if let list = lock.withLock({ installed }) { return list }
        // The Windows COM provider may dispatch nested window callbacks.
        let result = SpellStrings()
        _ = rune_spell_languages(Unmanaged.passUnretained(result).toOpaque(), collectSpellString)
        let named = Set(result.values).map { (SpellChecker.englishName(for: $0), $0) }
        let tags = named.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }.map(\.1)
        return lock.withLock {
            if let installed { return installed }
            installed = tags
            return tags
        }
    }

    /// A worker batch already splits out NUL and deduplicates its words.
    func checkBatch(_ text: String) -> [Range<Int>] {
        let (tags, ignored, generation) = lock.withLock { (self.languages, self.ignored, self.generation) }
        guard !tags.isEmpty else { return fallback.misspelledUTF8Ranges(in: text) }
        return checkLine(Data(text.utf8), languages: tags, ignored: ignored, generation: generation)
    }

    #if os(Windows)
    static func displayName(_ tag: String, locale: String) -> String? {
        guard !tag.utf8.contains(0), !locale.utf8.contains(0) else { return nil }
        let result = SpellStrings()
        guard rune_spell_display_name(tag, locale, Unmanaged.passUnretained(result).toOpaque(), collectSpellString) != 0 else { return nil }
        return result.values.first
    }

    static func localeOrder(_ names: [String], locale: String) -> [Int]? {
        guard !locale.utf8.contains(0), let collator = rune_spell_open_collator(locale) else { return nil }
        defer { rune_spell_close_collator(collator) }
        // Keep each UTF-16 conversion out of the comparator. Indices keep
        // stable ties without copying a menu item's payload on every compare.
        let units = names.map { Array($0.utf16) }
        guard units.allSatisfy({ $0.count <= Int(Int32.max) }) else { return nil }
        return units.indices.sorted { a, b in
            rune_spell_compare(collator, units[a], Int32(units[a].count), units[b], Int32(units[b].count)) < 0
        }
    }
    #endif

    func selectLanguages(_ tags: [String]) {
        lock.lock()
        defer { lock.unlock() }
        if languages != tags {
            languages = tags
            invalidateCache()
        }
    }

    func misspelledUTF8Ranges(in text: String) -> [Range<Int>] {
        guard SpellWords.hasCheckableWord(text) else { return [] }
        // A Windows spell provider can pump messages in the caller's COM apartment.
        // A nested window callback must be able to query or reconfigure the checker.
        let (languages, ignored, generation) = lock.withLock { (self.languages, self.ignored, self.generation) }
        guard !languages.isEmpty else { return fallback.misspelledUTF8Ranges(in: text) }
        let bytes = text.utf8
        var result: [Range<Int>] = []
        // Cache whole lines so an edit only checks the changed line. Splitting at
        // NUL also keeps text following an embedded NUL visible to the C APIs.
        for line in bytes.split(whereSeparator: { $0 == 10 || $0 == 0 }) {
            let offset = bytes.distance(from: bytes.startIndex, to: line.startIndex)
            let ranges = checkLine(Data(line), languages: languages, ignored: ignored, generation: generation)
            result.append(contentsOf: ranges.map { (offset + $0.lowerBound)..<(offset + $0.upperBound) })
        }
        return result
    }

    private func checkLine(_ bytes: Data, languages: [String], ignored: Set<String>, generation: UInt64) -> [Range<Int>] {
        let cacheable = bytes.count <= 4_096
        if cacheable, let cached = lock.withLock({ self.generation == generation ? cache[bytes] : nil }) {
            return cached
        }
        let text = String(decoding: bytes, as: UTF8.self)
        var intersection: Set<Range<Int>>?
        for tag in languages {
            let ranges = SpellRanges(size: bytes.count)
            guard rune_spell_check(tag, text, Unmanaged.passUnretained(ranges).toOpaque(), collectSpellRange) != 0 else { continue }
            if intersection == nil {
                intersection = Set(ranges.values)
            } else {
                intersection?.formIntersection(ranges.values)
            }
            if intersection?.isEmpty == true { break }
        }
        // A service can be absent or temporarily unavailable. Retry on a later call.
        guard let intersection else { return fallback.misspelledUTF8Ranges(in: text) }
        let result = intersection.filter { range in
            ignored.isEmpty || !ignored.contains(String(decoding: bytes[range], as: UTF8.self).lowercased())
        }.sorted { $0.lowerBound < $1.lowerBound }
        if cacheable {
            lock.withLock {
                guard self.generation == generation else { return }
                cache.clearOverflow(limit: 256, incoming: 1)
                cache.insert(result, for: bytes, keyBytes: SpellCacheMemory.dataBytes(bytes))
                memory.sync(cache.bytes)
            }
        }
        return result
    }

    func suggestions(for word: String) -> [String] {
        guard SpellWords.hasCheckableWord(word), !word.utf8.contains(0) else { return [] }
        let (languages, isIgnored) = lock.withLock { (self.languages, ignored.contains(word.lowercased())) }
        if isIgnored { return [] }
        var answered = false
        var unique: [String] = []
        #if os(Windows)
        let wide = Array(word.utf16) + [0]
        #endif
        for tag in languages {
            let strings = SpellStrings()
            #if os(Windows)
            guard rune_spell_suggest_utf16(tag, wide, Unmanaged.passUnretained(strings).toOpaque(), collectSpellString) != 0 else { continue }
            #else
            guard rune_spell_suggest(tag, word, Unmanaged.passUnretained(strings).toOpaque(), collectSpellString) != 0 else { continue }
            #endif
            answered = true
            for suggestion in strings.values where suggestion != word && !unique.contains(suggestion) {
                unique.append(suggestion)
                if unique.count == SpellChecker.maxSuggestions { return unique }
            }
        }
        return answered ? unique : fallback.suggestions(for: word)
    }

    func learnWord(_ word: String) {
        guard !SpellWords.blank(word), !word.utf8.contains(0) else { return }
        let languages = lock.withLock { self.languages }
        fallback.learnWord(word)
        #if os(Windows)
        let wide = Array(word.utf16) + [0]
        for tag in languages { _ = rune_spell_learn_utf16(tag, wide) }
        #else
        for tag in languages { _ = rune_spell_learn(tag, word) }
        #endif
        lock.withLock { invalidateCache() }
    }

    func ignoreWord(_ word: String) {
        lock.lock()
        defer { lock.unlock() }
        ignored.insert(word.lowercased())
        fallback.ignoreWord(word)
        invalidateCache()
    }

    private func invalidateCache() {
        generation &+= 1
        cache.reset()
        memory.sync(0)
    }
}
#endif
