// Process-shared file cache and face selection for installed system fonts.
import Foundation

/// A negative lookup is cached separately from an unqueried name.
enum FontLookup<Value: Sendable>: Sendable {
    case missing
    case found(Value)

    init(_ value: Value?) {
        if let value { self = .found(value) } else { self = .missing }
    }

    var value: Value? {
        if case .found(let value) = self { return value }
        return nil
    }
}

struct FontFileReference: Hashable, Sendable {
    var path: String
    var face: Int
}

/// Read outside the directory lock. Concurrent requests for one file share the
/// same immutable Data. Eviction only drops the cache's own reference, so
/// actively shaped runs and retained snapshots stay valid across idle trimming.
final class SystemFontFiles: @unchecked Sendable {
    static let shared = SystemFontFiles()
    private let lock = NSLock()
    private var entries: [String: FontLookup<Data>] = [:]
    private var order: [String] = []
    private var cost = 0
    private var mapped = 0
    private let lease = TextMemory.fonts.track(0)
    var heapBytes: Int { Int(lease.bytes) }

    private func syncGauge() {
        // Path strings share their backing between the dictionary and FIFO.
        // Subtract every live mapping, including decompressed font blobs.
        let tables = TextLayoutLease.mapBytes(entries) + TextMemory.arrayBytes(order)
        lease.set(Int64(tables + (cost - mapped)))
    }
    private let maxEntries: Int
    private let maxBytes: Int

    init(maxEntries: Int = 256, maxBytes: Int = 512 * 1024 * 1024) {
        self.maxEntries = max(0, maxEntries)
        self.maxBytes = max(0, maxBytes)
    }

    var count: Int { lock.withLock { entries.count } }
    var mappedFileBytes: Int { lock.withLock { mapped } }

    func cached(_ path: String) -> FontLookup<Data>? {
        lock.withLock { entries[path] }
    }

    func load(_ path: String) -> Data? {
        guard !path.isEmpty else { return nil }
        if let hit = cached(path) { return hit.value }
        #if os(WASI)
        return nil
        #else
        let file = URL(fileURLWithPath: path)
        let loaded = try? Data(contentsOf: file, options: .mappedIfSafe)
        // A native font directory can also contain compressed web fonts.
        // Store the decoded blob once for all TTC and cmap readers.
        let sfnt = loaded.flatMap { data in
            data.starts(with: [0x77, 0x4f, 0x46, 0x32]) ? decodeIfWOFF2(data) : data
        }
        return insert(path, sfnt)
        #endif
    }

    @discardableResult
    func insert(_ path: String, _ data: Data?) -> Data? {
        let amount = path.utf8.count + (data?.count ?? 0)
        guard maxEntries > 0, amount <= maxBytes else { return data }
        var retired: [FontLookup<Data>] = []
        let result = lock.withLock {
            if let entry = entries[path] { return entry.value }
            trim(to: maxEntries - 1, bytes: maxBytes - amount, retired: &retired)
            entries[path] = FontLookup(data)
            order.append(path)
            cost += amount
            mapped += data?.count ?? 0
            syncGauge()
            return data
        }
        withExtendedLifetime(retired) {}
        return result
    }

    func trimIdle(maxEntries: Int = 8, maxBytes: Int = 4 * 1024 * 1024) {
        var retired: [FontLookup<Data>] = []
        lock.withLock {
            trim(to: max(0, maxEntries), bytes: max(0, maxBytes), retired: &retired)
            let target = max(8, entries.count * 2)
            if entries.capacity > target {
                var next = [String: FontLookup<Data>](minimumCapacity: entries.count)
                for (path, file) in entries { next[path] = file }
                entries = next
            }
            if order.capacity > target {
                var next: [String] = []
                next.reserveCapacity(order.count)
                next.append(contentsOf: order)
                order = next
            }
            syncGauge()
        }
        withExtendedLifetime(retired) {}
    }

    private func trim(to count: Int, bytes: Int, retired: inout [FontLookup<Data>]) {
        guard entries.count > count || cost > bytes else { return }
        var taken = 0
        while taken < order.count && (entries.count > count || cost > bytes) {
            let path = order[taken]
            taken += 1
            guard let entry = entries.removeValue(forKey: path) else { continue }
            let size = entry.value?.count ?? 0
            cost -= path.utf8.count + size
            mapped -= size
            retired.append(entry)
        }
        order.removeFirst(taken)
    }

    /// Prefer family names over aliases from unrelated TTC members, then
    /// normal over oblique or italic, normal stretch, and finally weight 400.
    func bestFace(_ name: String, paths: [String]) -> FontFileReference? {
        var best: (score: (Int, Int, Int, Int), file: FontFileReference)?
        for path in paths {
            guard let data = load(path) else { continue }
            for i in 0..<InstalledFontFace.count(data) {
                guard let face = InstalledFontFace(data, index: i) else { continue }
                let attrs = face.attributes
                let score = (face.matches(name) ? 0 : 1, attrs.style,
                             abs(attrs.stretch - 5), abs(attrs.weight - 400))
                let file = FontFileReference(path: path, face: i)
                if score == (0, 0, 0, 0) { return file }
                if let old = best, old.score <= score { continue }
                best = (score, file)
            }
        }
        return best?.file
    }
}

/// Only compact path references and negative answers are kept here. Font
/// bytes remain in SystemFontFiles and obey the idle file budget.
final class DefaultFontFaceCache: @unchecked Sendable {
    static let shared = DefaultFontFaceCache()
    private let lock = NSLock()
    private let maxEntries: Int
    private let maxBytes: Int
    private var entries: [String: FontLookup<FontFileReference>] = [:]
    private var order: [String] = []
    private var cost = 0

    init(maxEntries: Int = 512, maxBytes: Int = 128 * 1024) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    var count: Int { lock.withLock { entries.count } }
    var bytes: Int { lock.withLock { cost } }

    func cached(_ name: String) -> FontLookup<FontFileReference>? {
        let key = name.lowercased()
        return lock.withLock { entries[key] }
    }

    func insert(_ name: String, _ face: FontFileReference?) {
        let key = name.lowercased()
        let amount = key.utf8.count + (face?.path.utf8.count ?? 0)
        guard maxEntries > 0, amount <= maxBytes else { return }
        lock.withLock {
            if entries[key] != nil { return }
            while !order.isEmpty && (order.count >= maxEntries || cost > maxBytes - amount) {
                let first = order.removeFirst()
                let removed = entries.removeValue(forKey: first)
                cost -= first.utf8.count + (removed?.value?.path.utf8.count ?? 0)
            }
            entries[key] = FontLookup(face)
            order.append(key)
            cost += amount
        }
    }

    func resolve(_ name: String) -> FontFileReference? {
        if let previous = cached(name) { return previous.value }
        let answer = InstalledFontDirectory.defaultFace(name)
        insert(name, answer)
        return answer
    }
}
