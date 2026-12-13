/// The first relation in the nearest enclosing scope wins. Build this index
/// only for snapshots with references. Ordinary keys do not need a path table.
/// The candidate lists use preorder ranks even for an ElementInfo array in
/// which siblings precede their descendants (`a11y/key_index.rs`).
internal final class AccessibilityKeyIndex {
    enum Relation { case label, target, activeDescendant }

    private struct Entry {
        var parent: Int?
        var key: String?
        var path: String
        var rank = 0
        var end = 0
    }

    private var entries: [Entry]
    private var order: [Int] = []
    private var keys: [TextUTF8Key: [Int]] = [:]
    private var paths: [TextUTF8Key: [Int]]?

    init(count: Int, roots: [Int], children: (Int) -> ArraySlice<Int>,
         name: (Int) -> (parent: Int?, key: String?, path: String)) {
        entries = (0..<count).map {
            let (parent, key, path) = name($0)
            return Entry(parent: parent, key: key, path: path)
        }
        order.reserveCapacity(count)
        var stack = Array(roots.reversed())
        while let top = stack.popLast() {
            if top < 0 {
                entries[~top].end = order.count
                continue
            }
            let rank = order.count
            entries[top].rank = rank
            order.append(top)
            if let key = entries[top].key {
                keys[TextUTF8Key(key), default: []].append(rank)
            }
            stack.append(~top)
            stack.append(contentsOf: children(top).reversed())
        }
    }

    /// Entries borrow key and path strings from the mounted tree. Count
    /// the rank lists once when a retained projection uses this index.
    private(set) lazy var estimatedBytes: Int = {
        var bytes = PaintKeep.bytes(entries) + PaintKeep.bytes(order) + PaintKeep.bytes(keys)
        for ranks in keys.values { bytes += PaintKeep.bytes(ranks) }
        return bytes
    }()

    /// Preserve the public authored ID for a unique key. The mounted path
    /// disambiguates a relation between repeated keyed rows.
    func targetID(_ index: Int) -> String {
        let entry = entries[index]
        if let key = entry.key, keys[TextUTF8Key(key)]?.count == 1 { return key }
        return entry.path
    }

    private func first(_ selector: String, in range: Range<Int>, skipping skip: Range<Int>?,
                       usable: (Int) -> Bool) -> Int? {
        guard !range.isEmpty else { return nil }
        var end = range.upperBound
        func scan(_ ranks: [Int]?, matchingPath: Bool) {
            guard let ranks, !ranks.isEmpty else { return }
            var lo = 0, hi = ranks.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if ranks[mid] < range.lowerBound { lo = mid + 1 } else { hi = mid }
            }
            while lo < ranks.count && ranks[lo] < end {
                let rank = ranks[lo]
                if let skip, skip.contains(rank) {
                    // The previous scope may contain thousands of namesakes.
                    var upper = ranks.count
                    while lo < upper {
                        let mid = (lo + upper) / 2
                        if ranks[mid] < skip.upperBound { lo = mid + 1 } else { upper = mid }
                    }
                    continue
                }
                let index = order[rank]
                if (!matchingPath || selectsElementSelector(selector, path: entries[index].path,
                                                             key: entries[index].key)) && usable(index) {
                    end = rank
                    return
                }
                lo += 1
            }
        }
        let exact = TextUTF8Key(selector)
        scan(keys[exact], matchingPath: false)
        if selector.utf8.contains(47) || selector.utf8.first == 35 {
            // A literal authored key may itself contain slashes.
            for slash in selector.utf8.indices where selector.utf8[slash] == 47 {
                let tail = String(decoding: selector.utf8[selector.utf8.index(after: slash)...], as: UTF8.self)
                scan(keys[TextUTF8Key(tail)], matchingPath: true)
            }
            if paths == nil {
                var table: [TextUTF8Key: [Int]] = [:]
                table.reserveCapacity(order.count)
                for (rank, index) in order.enumerated() {
                    table[TextUTF8Key(entries[index].path), default: []].append(rank)
                }
                paths = table
                estimatedBytes += PaintKeep.bytes(table)
                for ranks in table.values { estimatedBytes += PaintKeep.bytes(ranks) }
            }
            scan(paths?[exact], matchingPath: false)
        }
        return end < range.upperBound ? order[end] : nil
    }

    func resolve(_ selector: String, from owner: Int, as kind: Relation,
                 usable: (Int) -> Bool) -> Int? {
        guard !selector.isEmpty, entries.indices.contains(owner) else { return nil }
        var scope = kind == .label ? entries[owner].parent : owner
        var skip: Range<Int>?
        // A malformed external parent chain must not cause an infinite walk.
        for _ in entries.indices {
            guard let i = scope, entries.indices.contains(i) else { break }
            let entry = entries[i]
            guard entry.rank < entry.end else { break }
            let inside = (entry.rank + 1)..<entry.end
            if let index = first(selector, in: inside, skipping: skip, usable: { $0 != owner && usable($0) }) {
                return index
            }
            skip = inside
            if kind == .activeDescendant { break }
            scope = entry.parent
        }
        guard kind != .label else { return nil }
        return first(selector, in: order.indices, skipping: skip, usable: { $0 != owner && usable($0) })
    }
}
