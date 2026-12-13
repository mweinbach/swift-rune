// crates/rune/src/runtime/layout_read.rs and layout_read/resolve.rs
import RuneMotion

/// Cold entries are first-pass hints only. Only the last settled view's reads
/// take part in layout feedback, seed export and invalidation.
struct LayoutSeenState {
    typealias Placement = (side: Side, align: Align)
    static let coldRectLimit = 256
    static let coldPlacementLimit = 64

    var rects: [String: [Float]?] = [:]
    var placements: [String: Placement?] = [:]
    var reads: [LayoutReadEntry] = []
    var isEmpty: Bool { reads.isEmpty }

    private struct Environment: Equatable {
        let viewport: Vec2
        let scale: Float
    }
    private var settled: Environment?
    private var sequence: UInt64 = 0
    private var rectHistory = History()
    private var placementHistory = History()

    var coldRectCount: Int { rectHistory.coldCount }
    var coldPlacementCount: Int { placementHistory.coldCount }
    func isRectInLastReads(_ key: String) -> Bool { rectHistory.live(key) }
    func isPlacementInLastReads(_ key: String) -> Bool { placementHistory.live(key) }
    func coldRect(_ key: String) -> [Float]? { rectHistory.cold(key) ? rects[key] ?? nil : nil }
    func coldPlacement(_ key: String) -> Placement? {
        placementHistory.cold(key) ? placements[key] ?? nil : nil
    }

    /// Called before picking a resize-only relayout or running the view. A
    /// second pass can start reading keys the original view never queried.
    mutating func flushColdIfChanged(viewport: Vec2, scale: Float) {
        guard let settled, settled != Environment(viewport: viewport, scale: scale) else { return }
        flushCold()
    }

    mutating func finishSettle(viewport: Vec2, scale: Float) {
        let env = Environment(viewport: viewport, scale: scale)
        let changed = settled != nil && settled != env
        settled = env
        guard !rects.isEmpty || !placements.isEmpty || !rectHistory.keys.isEmpty || !placementHistory.keys.isEmpty else { return }
        sequence &+= 1
        for read in reads {
            let key = read.key
            if key.hasPrefix(LayoutReadConstants.anchorPrefix) {
                let name = String(key.dropFirst(LayoutReadConstants.anchorPrefix.count))
                if placements.index(forKey: name) != nil {
                    placementHistory.mark(name, at: sequence)
                }
            } else if rects.index(forKey: key) != nil {
                rectHistory.mark(key, at: sequence)
            }
        }
        rectHistory.settle(&rects, sequence: sequence, changed: changed, limit: Self.coldRectLimit)
        placementHistory.settle(&placements, sequence: sequence, changed: changed, limit: Self.coldPlacementLimit)
    }

    mutating func stampPendingCold(at now: Double) {
        rectHistory.stamp(at: now)
        placementHistory.stamp(at: now)
    }

    mutating func trimUnused(now: Double) {
        guard now.isFinite else { return }
        stampPendingCold(at: now)
        rectHistory.trim(&rects, now: now)
        placementHistory.trim(&placements, now: now)
    }

    mutating func flushCold() {
        rectHistory.flush(&rects)
        placementHistory.flush(&placements)
    }

    mutating func rest() {
        flushCold()
        rectHistory.shrink(&rects)
        placementHistory.shrink(&placements)
        // Copy the elements explicitly. Converting a full-range slice back
        // to Array can reuse the same oversized backing allocation.
        if reads.capacity > max(32, reads.count * 2) { reads = reads.map { $0 } }
    }

    var estimatedBytes: Int {
        var result = reads.capacity * MemoryLayout<LayoutReadEntry>.stride
        result += rectHistory.estimatedBytes(rects)
        result += placementHistory.estimatedBytes(placements)
        for case let value? in rects.values { result += value.capacity * MemoryLayout<Float>.stride }
        return result
    }

    private struct History {
        enum Phase {
            case live
            case pending
            case cold(Double)
        }
        struct Entry {
            var lastRead: UInt64
            var phase: Phase
            var live: Bool { if case .live = phase { return true }; return false }
        }
        var keys: [String: Entry] = [:]
        var coldCount = 0
        var pending = false
        func live(_ key: String) -> Bool { keys[key]?.live == true }
        func cold(_ key: String) -> Bool { coldCount > 0 && keys[key]?.live == false }
        mutating func mark(_ key: String, at sequence: UInt64) {
            keys[key] = Entry(lastRead: sequence, phase: .live)
        }

        mutating func settle<Value>(_ values: inout [String: Value], sequence: UInt64, changed: Bool, limit: Int) {
            if keys.isEmpty && values.isEmpty { return }
            // Values without an entry were launch hints or speculative reads
            // dropped during settling. Neither should become a parked value.
            var remove: [String] = []
            coldCount = 0
            for k in values.keys {
                guard let slot = keys.index(forKey: k) else { remove.append(k); continue }
                if keys.values[slot].lastRead == sequence { continue }
                if changed { remove.append(k); continue }
                if keys.values[slot].live {
                    keys.values[slot].phase = .pending
                    pending = true
                }
                coldCount += 1
            }
            if keys.count > values.count || !remove.isEmpty {
                for key in keys.keys where values.index(forKey: key) == nil { remove.append(key) }
            }
            for key in remove {
                values.removeValue(forKey: key)
                keys.removeValue(forKey: key)
            }
            guard coldCount > limit else { return }
            let ranked = keys.lazy.filter { !$0.value.live }.sorted { a, b in
                if a.value.lastRead != b.value.lastRead { return a.value.lastRead < b.value.lastRead }
                return a.key.utf8.lexicographicallyPrecedes(b.key.utf8)
            }
            for victim in ranked.prefix(coldCount - limit) {
                values.removeValue(forKey: victim.key)
                keys.removeValue(forKey: victim.key)
            }
            coldCount = limit
        }

        mutating func stamp(at now: Double) {
            guard pending else { return }
            pending = false
            var i = keys.startIndex
            while i != keys.endIndex {
                if case .pending = keys.values[i].phase {
                    // Zero is a real timestamp. A non-finite clock reading
                    // disables age expiry only, leaving capacity limits intact.
                    keys.values[i].phase = .cold(now.isFinite ? now : .nan)
                }
                keys.formIndex(after: &i)
            }
        }

        mutating func trim<Value>(_ values: inout [String: Value], now: Double) {
            guard coldCount > 0 else { return }
            let expired = keys.compactMap { key, record -> String? in
                guard case let .cold(at) = record.phase else { return nil }
                let age = now - at
                return age.isFinite && age >= MemoRetention.ageLimit ? key : nil
            }
            for k in expired {
                keys.removeValue(forKey: k)
                values.removeValue(forKey: k)
            }
            coldCount -= expired.count
        }

        mutating func flush<Value>(_ values: inout [String: Value]) {
            guard coldCount > 0 else { return }
            for k in keys.compactMap({ $0.value.live ? nil : $0.key }) {
                keys.removeValue(forKey: k)
                values.removeValue(forKey: k)
            }
            coldCount = 0
            pending = false
        }

        mutating func shrink<Value>(_ values: inout [String: Value]) {
            if values.capacity > max(values.count * 2, 32) {
                values = Dictionary(uniqueKeysWithValues: values.map { ($0.key, $0.value) })
            }
            if keys.capacity > max(keys.count * 2, 32) {
                keys = Dictionary(uniqueKeysWithValues: keys.map { ($0.key, $0.value) })
            }
        }

        func estimatedBytes<Value>(_ values: [String: Value]) -> Int {
            var bytes = values.capacity * (MemoryLayout<(String, Value)>.stride + 1)
            bytes += keys.capacity * (MemoryLayout<(String, Entry)>.stride + 1)
            for key in values.keys { bytes += key.utf8.count }
            return bytes
        }
    }
}
