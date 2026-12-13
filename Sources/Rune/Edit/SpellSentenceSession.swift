import Foundation

/// Build the maps once per checked string. A malformed span landing in the
/// middle of a surrogate pair expands outwards to cover the entire scalar.
struct SpellUTF16Index {
    private var starts: [Int] = []
    private var ends: [Int] = []
    private let units: Int

    init(_ text: String) {
        if text.utf8.allSatisfy({ $0 < 128 }) {
            units = text.utf8.count
            return
        }
        var offset = 0
        for scalar in text.unicodeScalars {
            starts.append(offset)
            ends.append(offset)
            let next = offset + scalar.utf8.count
            if scalar.value > 0xffff {
                starts.append(offset)
                ends.append(next)
            }
            offset = next
        }
        units = starts.count
        starts.append(offset)
        ends.append(offset)
    }

    func range(_ offset: Int32, _ length: Int32) -> Range<Int>? {
        guard length > 0 else { return nil }
        let a = max(Int64(0), Int64(offset))
        let b = min(Int64(units), Int64(offset) + Int64(length))
        guard a < b else { return nil }
        return starts.isEmpty ? Int(a)..<Int(b) : starts[Int(a)]..<ends[Int(b)]
    }
}

/// Shared sentence-check queue for text services which finish asynchronously.
/// Each request owns its source text and a weak wake receipt until completion.
final class SpellSentenceSession: @unchecked Sendable {
    typealias Dispatch = @Sendable (UInt64, String, Int) -> Bool
    private struct Pending {
        var id: UInt64
        var key: [UInt8]
        var receiver: WeakReceiver
        var previousMarks: Bool
    }
    private struct WeakReceiver {
        weak var value: SpellArrival?
    }
    private let lock = NSLock()
    private var nextId: UInt64 = 1
    private var requests: [Pending] = []
    private var cache = SpellRangeCache<[UInt8]>()
    private let memory = SpellCacheMemory()
    private var pendingBytes = 0
    private var correctionBytes = 0
    private var learnedBytes = 0
    internal var gaugeBytes: Int { memory.bytes }
    private var corrections: [[UInt8]: [String]] = [:]
    private var learned: Set<[UInt8]> = []
    private var lastText: [UInt8] = []
    private var lastMarks: [Range<Int>] = []
    private var dispatch: Dispatch?
    private let latestOnly: Bool
    internal var pendingCount: Int { lock.withLock { requests.count } }

    init(dispatcher: Dispatch? = nil, latestOnly: Bool = false) {
        self.dispatch = dispatcher
        self.latestOnly = latestOnly
    }

    func setDispatcher(_ dispatcher: Dispatch?) {
        lock.withLock {
            self.dispatch = dispatcher
            reset(clearSuggestions: true)
        }
    }

    private func syncMemory() {
        // lastText and lastMarks alias the most recent cache entry.
        let pending = TextMemory.arrayBytes(requests) + pendingBytes
        let suggestions = TextLayoutLease.mapBytes(corrections) + correctionBytes
        memory.sync(cache.bytes + pending + suggestions + SpellCacheMemory.tableBytes(learned) + learnedBytes)
    }

    private func removePending(_ index: Int) -> Pending {
        let request = requests.remove(at: index)
        pendingBytes -= TextMemory.arrayBytes(request.key)
        return request
    }

    private func reset(clearSuggestions: Bool) {
        requests = []
        pendingBytes = 0
        cache.reset()
        lastText = []
        lastMarks = []
        if clearSuggestions {
            corrections = [:]
            correctionBytes = 0
        }
        syncMemory()
        Spell.noteChange()
    }

    func invalidate() { lock.withLock { reset(clearSuggestions: true) } }

    func misspelledUTF8Ranges(in text: String) -> [Range<Int>] {
        let key = Array(text.utf8)
        return lock.withLock { cache[key] ?? [] }
    }

    private func preservedPrefix(_ bytes: [UInt8]) -> [Range<Int>] {
        guard !lastMarks.isEmpty else { return [] }
        var common = 0
        while common < bytes.count && common < lastText.count && bytes[common] == lastText[common] { common += 1 }
        return lastMarks.filter {
            let end = $0.upperBound
            guard end <= common else { return false }
            guard end < bytes.count else { return true }
            switch bytes[end] {
            case 48...57, 65...90, 97...122: return false
            default: return true
            }
        }
    }

    func request(_ text: String, wake: SpellArrival) -> [Range<Int>] {
        guard SpellWords.hasCheckableWord(text) else { return [] }
        let key = Array(text.utf8)
        var work: (UInt64, Dispatch)?
        let found = lock.withLock { () -> [Range<Int>] in
            if let cached = cache[key] { return cached }
            guard let dispatch else { return [] }
            let fallback = preservedPrefix(key)
            if requests.contains(where: { $0.key == key }) { return fallback }
            if requests.count >= 64 { _ = removePending(0) }
            let id = nextId
            guard id <= 0x3fff_ffff_ffff_ffff else { return [] }
            nextId += 1
            requests.append(Pending(id: id, key: key, receiver: .init(value: wake), previousMarks: !lastMarks.isEmpty))
            pendingBytes += TextMemory.arrayBytes(key)
            syncMemory()
            work = (id, dispatch)
            return fallback
        }
        // A checker can deliver synchronously, and wake callbacks may re-enter.
        if let (id, callback) = work, !callback(id, text, SpellChecker.maxSuggestions) {
            lock.withLock {
                if let i = requests.firstIndex(where: { $0.id == id }) { _ = removePending(i) }
                syncMemory()
                lastText = []
                lastMarks = []
            }
            return []
        }
        return found
    }

    static func normalized(_ raw: [String], word: [UInt8], max: Int) -> [String] {
        guard max > 0 else { return [] }
        var result: [String] = []
        for candidate in raw {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.utf8.elementsEqual(word) { continue }
            if result.contains(where: { $0.utf8.elementsEqual(trimmed.utf8) }) { continue }
            result.append(trimmed)
            if result.count == max { break }
        }
        return result
    }

    @discardableResult
    func deliver(_ id: UInt64, spans: [RawAndroidSpan]) -> Bool {
        var wake: SpellArrival?
        let accepted = lock.withLock {
            guard let i = requests.firstIndex(where: { $0.id == id }) else { return false }
            let request = removePending(i)
            let index = SpellUTF16Index(String(decoding: request.key, as: UTF8.self))
            var ranges = Set<Range<Int>>()
            for span in spans {
                guard let range = index.range(span.offsetUTF16, span.lengthUTF16) else { continue }
                let word = Array(request.key[range])
                guard !learned.contains(word) else { continue }
                ranges.insert(range)
                let normalized = Self.normalized(span.suggestions, word: word, max: SpellChecker.maxSuggestions)
                guard !normalized.isEmpty else { continue }
                if corrections.count >= 512 && corrections[word] == nil {
                    corrections = [:]
                    correctionBytes = 0
                }
                if let prior = corrections.updateValue(normalized, forKey: word) {
                    correctionBytes -= TextMemory.stringsBytes(prior)
                } else {
                    correctionBytes += TextMemory.arrayBytes(word)
                }
                correctionBytes += TextMemory.stringsBytes(normalized)
            }
            lastText = request.key
            lastMarks = ranges.sorted { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
            cache.clearOverflow(limit: 256)
            cache.insert(lastMarks, for: request.key, keyBytes: TextMemory.arrayBytes(request.key))
            syncMemory()
            if (!latestOnly || id == nextId - 1) && (request.previousMarks || !lastMarks.isEmpty) {
                Spell.noteChange()
                wake = request.receiver.value
            }
            return true
        }
        wake?.publish()
        return accepted
    }

    func cancel(_ id: UInt64) {
        lock.withLock {
            guard let i = requests.firstIndex(where: { $0.id == id }) else { return }
            _ = removePending(i)
            syncMemory()
        }
    }

    func suggestions(for word: String) -> [String] {
        let key = Array(word.utf8)
        return lock.withLock { corrections[key] ?? [] }
    }

    func learnWord(_ word: String) {
        let key = Array(word.utf8)
        lock.withLock {
            if learned.count >= 4096 {
                learned = []
                learnedBytes = 0
            }
            if learned.insert(key).inserted { learnedBytes += TextMemory.arrayBytes(key) }
            if let prior = corrections.removeValue(forKey: key) {
                correctionBytes -= TextMemory.stringsBytes(prior) + TextMemory.arrayBytes(key)
            }
            reset(clearSuggestions: false)
        }
    }
}
