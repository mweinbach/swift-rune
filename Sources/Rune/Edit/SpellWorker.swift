import Foundation
#if os(Linux) || os(Windows)
import Dispatch
#endif

/// Spelling uses the platform's word parser after the cheap, Unicode-aware
/// filter. In particular two letters in separate tokens do not start a check.
enum SpellWords {
    static func hasCheckableWord(_ text: String) -> Bool {
        var foundLetter = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.value == 0 {
                foundLetter = false
            } else if scalar.properties.isAlphabetic {
                if foundLetter { return true }
                foundLetter = true
            }
        }
        return false
    }

    static func blank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.properties.isWhitespace }
    }
}

/// A result that adds underlines needs another paint even in a window with
/// no other live bindings. Capturing a weak wake keeps requests independent
/// of the lifetime of a document and its window.
final class SpellArrival: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private weak var wake: LiveWake?

    func install(_ value: LiveWake) { lock.withLock { wake = value } }
    var pending: Bool { lock.withLock { ready } }
    func beginFrame() { lock.withLock { ready = false } }

    func publish() {
        let receiver = lock.withLock {
            ready = true
            return wake
        }
        receiver?.notify()
    }
}

#if os(Linux) || os(Windows)
/// Cache answers by their exact UTF-8 bytes. Swift String dictionary keys
/// equate composed and decomposed characters, whose offsets differ. Paint
/// only examines uncached lines and never waits for a desktop dictionary.
final class SpellWorker: @unchecked Sendable {
    typealias Parts = [Range<Int>]
    typealias Check = @Sendable (String) -> Parts
    private struct Waiter {
        weak var receiver: SpellArrival?
        var words = Set<Data>()
    }

    private static let limit = 8_192
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "rune-spell", qos: .utility)
    private var known = SpellRangeCache<Data>()
    private var lines = SpellRangeCache<Data>()
    private let memory = SpellCacheMemory()
    private var askedBytes = 0
    private var waiterBytes = 0
    private var inFlightBytes = 0
    private var asked = Set<Data>()
    private var waiting = [ObjectIdentifier: Waiter]()
    private var queued = Set<Data>()
    private var running = false
    private var generation: UInt64 = 0
    private var markedBatches: UInt64 = 0

    var gaugeBytes: Int { memory.bytes }
    var cacheCapacities: (known: Int, lines: Int, asked: Int) {
        lock.withLock { (known.capacity, lines.capacity, asked.capacity) }
    }

    private func syncMemory() {
        // queued, in-flight and waiting words share the Data stored by asked.
        let pending = SpellCacheMemory.tableBytes(asked) + askedBytes
            + SpellCacheMemory.tableBytes(queued) + inFlightBytes
        let waiters = TextLayoutLease.mapBytes(waiting) + waiterBytes
        memory.sync(known.bytes + lines.bytes + pending + waiters)
    }

    private func shrinkAsked() {
        let floor = SpellCacheMemory.resetCapacity
        if asked.isEmpty && asked.capacity > floor * 2 {
            asked = []
        } else if asked.capacity > max(floor, asked.count * 2) * 2 {
            var trimmed = Set<Data>(minimumCapacity: max(floor, asked.count * 2))
            trimmed.formUnion(asked)
            asked = trimmed
        }
    }

    var arrivals: UInt64 { lock.withLock { markedBatches } }
    var idle: Bool { lock.withLock { !running } }

    func invalidate() {
        lock.withLock {
            generation &+= 1
            known.reset()
            lines.reset()
            asked = []
            queued = []
            waiting = [:]
            askedBytes = 0
            waiterBytes = 0
            syncMemory()
        }
    }

    /// Collect unresolved words from this visible slice and replay the parts
    /// already known. Pending words appear unmarked until their reply arrives.
    func request(_ text: String, wake: SpellArrival?, check: @escaping Check) -> Parts {
        guard SpellWords.hasCheckableWord(text) else { return [] }
        var result = Parts()
        let bytes = text.utf8
        let launch = lock.withLock {
            var needed = Set<Data>()
            for line in bytes.split(whereSeparator: { $0 == 10 || $0 == 0 }) {
                let base = bytes.distance(from: bytes.startIndex, to: line.startIndex)
                let key = Data(line)
                let parts: Parts
                if let cached = lines[key] {
                    parts = cached
                } else {
                    let raw = String(decoding: key, as: UTF8.self)
                    let scalars = raw.unicodeScalars
                    var local = Parts()
                    var complete = true
                    for word in scalars.split(whereSeparator: { $0.properties.isWhitespace }) {
                        guard word.lazy.filter({ $0.properties.isAlphabetic }).prefix(2).count == 2 else { continue }
                        let start = raw.utf8.distance(from: raw.startIndex, to: word.startIndex)
                        let token = Data(raw.utf8[word.startIndex..<word.endIndex])
                        if let found = known[token] {
                            local.append(contentsOf: found.map { ($0.lowerBound + start)..<($0.upperBound + start) })
                        } else {
                            if asked.insert(token).inserted {
                                askedBytes += SpellCacheMemory.dataBytes(token)
                                queued.insert(token)
                            }
                            if wake != nil { needed.insert(token) }
                            complete = false
                        }
                    }
                    if complete, key.count <= 4_096 {
                        lines.insert(local, for: key, keyBytes: SpellCacheMemory.dataBytes(key))
                    }
                    parts = local
                }
                result.append(contentsOf: parts.map { ($0.lowerBound + base)..<($0.upperBound + base) })
            }
            if let wake, !needed.isEmpty {
                let id = ObjectIdentifier(wake)
                if let previous = waiting[id] { waiterBytes -= SpellCacheMemory.tableBytes(previous.words) }
                if waiting[id]?.receiver == nil { waiting[id] = Waiter(receiver: wake) }
                waiting[id]?.words.formUnion(needed)
                if let current = waiting[id] { waiterBytes += SpellCacheMemory.tableBytes(current.words) }
            }
            // Allow an oversized worker reply to satisfy its requesting paint
            // before releasing its temporary table.
            lines.clearOverflow(limit: Self.limit)
            known.clearOverflow(limit: Self.limit)
            syncMemory()
            if running || queued.isEmpty { return false }
            running = true
            return true
        }
        if launch { queue.async { [self] in drain(check) } }
        return result
    }

    private func drain(_ check: Check) {
        while let (epoch, batch) = next() {
            // Cross-process dictionary calls are expensive even for one word.
            // Check a whole burst together without the cache or window locked.
            let words = batch.sorted { $0.lexicographicallyPrecedes($1) }
            var bytes = Data(capacity: words.reduce(max(0, words.count - 1)) { $0 + $1.count })
            for word in words {
                if !bytes.isEmpty { bytes.append(10) }
                bytes.append(word)
            }
            let text = String(decoding: bytes, as: UTF8.self)
            let ranges = check(text).sorted { $0.lowerBound < $1.lowerBound }
            var offset = 0, index = 0
            var results = [Data: Parts]()
            var marks = Set<Data>()
            for word in words {
                let end = offset + word.count
                var local = Parts()
                while index < ranges.count, ranges[index].lowerBound < end {
                    let range = ranges[index]
                    if range.lowerBound >= offset, !range.isEmpty, range.upperBound <= end {
                        local.append((range.lowerBound - offset)..<(range.upperBound - offset))
                    }
                    index += 1
                }
                results[word] = local
                if !local.isEmpty { marks.insert(word) }
                offset = end + 1
            }
            var receivers = [SpellArrival]()
            lock.withLock {
                inFlightBytes = 0
                defer { syncMemory() }
                guard epoch == generation else { return }
                known.clearOverflow(limit: Self.limit, incoming: results.count)
                for (word, parts) in results {
                    let keyBytes = SpellCacheMemory.dataBytes(word)
                    if asked.remove(word) != nil { askedBytes -= keyBytes }
                    known.insert(parts, for: word, keyBytes: keyBytes)
                }
                shrinkAsked()
                if !marks.isEmpty { markedBatches &+= 1 }
                for id in Array(waiting.keys) {
                    guard var waiter = waiting.removeValue(forKey: id) else { continue }
                    waiterBytes -= SpellCacheMemory.tableBytes(waiter.words)
                    guard let receiver = waiter.receiver else { continue }
                    if !waiter.words.isDisjoint(with: marks) { receivers.append(receiver) }
                    waiter.words.subtract(batch)
                    if !waiter.words.isEmpty {
                        waiterBytes += SpellCacheMemory.tableBytes(waiter.words)
                        waiting[id] = waiter
                    }
                }
            }
            if !receivers.isEmpty { Spell.noteChange() }
            for receiver in receivers { receiver.publish() }
        }
    }

    private func next() -> (UInt64, Set<Data>)? {
        lock.withLock {
            guard !queued.isEmpty else {
                running = false
                return nil
            }
            let batch = queued
            inFlightBytes = SpellCacheMemory.tableBytes(batch)
            queued = []
            return (generation, batch)
        }
    }
}
#endif
