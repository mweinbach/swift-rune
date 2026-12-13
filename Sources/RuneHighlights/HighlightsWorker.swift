import Foundation

// Worker packets and the bounded one-shot result cache shared by browser
// highlighters. Live, mutable sessions use their own isolated guest.
enum HighlightsWorkerWire {
    static let maxInput = 4 << 20
    static let maxReply = 4 << 20
    static let headerSize = 16

    enum Operation: UInt8 { case highlight = 1, highlightLines = 2 }

    static func request(
        id: UInt32, language: Language, source: String, operation: Operation = .highlight
    ) -> [UInt8]? {
        let n = source.utf8.count
        guard id != 0, language != .plain, language != .auto, n <= maxInput else { return nil }
        var bytes: [UInt8] = [82, 87, 48, 49, 1, 1, 0, 0]
        bytes.reserveCapacity(headerSize + 8 + n)
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        append(id)
        append(UInt32(8 + n))
        bytes.append(contentsOf: [operation.rawValue, language.rawValue, 0, 0])
        append(UInt32(n))
        bytes.append(contentsOf: source.utf8)
        return bytes
    }

    static func records(_ bytes: [UInt8], expected id: UInt32) -> ArraySlice<UInt8>? {
        guard id != 0, bytes.count >= headerSize, bytes.count - headerSize <= maxReply,
              bytes.starts(with: [82, 87, 48, 49, 1, 2, 0, 0]),
              readU32LE(bytes, 8) == id, readU32LE(bytes, 12) == UInt32(bytes.count - headerSize),
              (bytes.count - headerSize).isMultiple(of: 8) else { return nil }
        return bytes.dropFirst(headerSize)
    }
}

final class HighlightsWorker {
    typealias Send = (UInt32, [UInt8]) -> Bool
    enum Result: Equatable {
        case settled([HighlightSpan])
        case pending
        case synchronous
    }

    static let maxJobs = 32
    static let maxEntries = 64
    static let maxCacheBytes = 1 << 20

    // Use the actual UTF-8 bytes, including when Swift would consider two
    // canonically equivalent spellings of a literal equal.
    private struct Key: Hashable {
        let language: Language
        let length: Int
        let digest: Int

        init(_ language: Language, _ source: String) {
            self.language = language
            length = source.utf8.count
            var hasher = Hasher(), text = source
            text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
            digest = hasher.finalize()
        }
    }

    private struct Job {
        let key: Key
        let source: String
    }

    private struct Entry {
        let source: String
        let tokens: [HighlightSpan]
        var bytes: Int { source.utf8.count + tokens.capacity * MemoryLayout<HighlightSpan>.stride }
    }

    private(set) var url = "highlights.wasm"
    private var nextID: UInt32 = 0
    private var activeID: UInt32?
    private var queue: [Job] = []
    private var values: [Key: Entry] = [:]
    private var order: [Key] = []
    private var failed: Set<Key> = []
    private(set) var cacheBytes = 0
    var queuedCount: Int { queue.count }
    var count: Int { values.count }

    /// Mirror the browser loader's trim and no-op checks. Otherwise a
    /// duplicate URL could discard pending requests without replacing the guest.
    func setURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.elementsEqual(url.utf8),
              Int32(exactly: trimmed.utf8.count) != nil else { return false }
        url = trimmed
        reset()
        return true
    }

    func reset() {
        // Keep the monotone id across URL resets. Replies from the old
        // module must never match a request made to the replacement.
        activeID = nil
        queue = []
        values = [:]
        order = []
        failed = []
        cacheBytes = 0
    }

    private func fallback(_ key: Key) {
        if failed.count >= Self.maxEntries { failed.removeAll(keepingCapacity: true) }
        failed.insert(key)
    }

    private func dispatch(_ send: Send) {
        while activeID == nil, let first = queue.first {
            nextID = max(1, nextID &+ 1)
            if let packet = HighlightsWorkerWire.request(
                id: nextID, language: first.key.language, source: first.source
            ), send(nextID, packet) {
                activeID = nextID
                return
            }
            fallback(first.key)
            queue.removeFirst()
        }
    }

    func request(_ language: Language, _ source: String, send: Send) -> Result {
        guard language != .auto, language != .plain,
              source.utf8.count <= HighlightsWorkerWire.maxInput else { return .synchronous }
        let key = Key(language, source)
        if let entry = values[key], entry.source.utf8.elementsEqual(source.utf8) { return .settled(entry.tokens) }
        if failed.contains(key) { return .synchronous }
        if queue.count == Self.maxJobs ||
            queue.contains(where: { $0.key == key && $0.source.utf8.elementsEqual(source.utf8) }) {
            return .pending
        }
        queue.append(Job(key: key, source: source))
        dispatch(send)
        return failed.contains(key) ? .synchronous : .pending
    }

    /// A timeout or worker disposal releases the queue. The host re-probes
    /// its transport on the next read, after notifying all provisional users.
    func interrupted(_ id: UInt32) -> Bool {
        guard !queue.isEmpty, id == 0 || id == activeID else { return false }
        queue.removeAll(keepingCapacity: true)
        activeID = nil
        return true
    }

    func receive(_ id: UInt32, bytes: [UInt8], send: Send) -> Bool {
        guard activeID == id, !queue.isEmpty else { return false }
        let job = queue.removeFirst()
        activeID = nil
        defer { dispatch(send) }
        guard let records = HighlightsWorkerWire.records(bytes, expected: id) else {
            fallback(job.key)
            return true
        }
        var spans: [HighlightSpan] = []
        pushSpans(into: &spans, source: job.source, records: records, offset: 0)
        // Lexer record count includes uncoloured tokens. Charge retained
        // spans after shedding the corresponding spare allocation.
        if spans.capacity > spans.count { spans = spans.map { $0 } }
        let entry = Entry(source: job.source, tokens: spans)
        guard entry.bytes <= Self.maxCacheBytes else {
            fallback(job.key)
            return true
        }
        if let previous = values.removeValue(forKey: job.key) {
            cacheBytes -= previous.bytes
            order.removeAll { $0 == job.key }
        }
        while !order.isEmpty && (order.count >= Self.maxEntries || cacheBytes > Self.maxCacheBytes - entry.bytes) {
            if let victim = values.removeValue(forKey: order.removeFirst()) { cacheBytes -= victim.bytes }
        }
        order.append(job.key)
        cacheBytes += entry.bytes
        values[job.key] = entry
        return true
    }
}
