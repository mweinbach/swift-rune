// crates/rune/src/window/surface/damage/scroll.rs
import Foundation

extension ScrollDamage {
    typealias KeyIndex = (key: UInt64, index: Int)
    typealias Vote = (bounds: Rect, count: Int)
    struct Winner {
        var delta: Delta
        var bounds: Rect
    }

    enum Kind: Sendable { case stationary, shifted, resized }
    struct Pair: Sendable {
        var old, new: Int
        var kind: Kind
    }
    struct Tag: Sendable {
        var partner: Int
        var kind: Kind
    }

    /// All storage belongs to a single FrameDamage tracker. Discard a large
    /// scroll working set after the host returns to ordinary presentation.
    struct Scratch: Sendable {
        var byKey: [KeyIndex] = []
        var byExact: [KeyIndex] = []
        var byFlat: [KeyIndex] = []
        var votes: [Delta: Vote] = [:]
        var claimed: [Bool] = []
        var pairs: [Pair] = []
        var tails: [Int] = []
        var previous: [Int] = []
        var keep: [Bool] = []
        var oldTags: [Tag?] = [], newTags: [Tag?] = []
        var oldLayerEnd: [Int] = [], newLayerEnd: [Int] = []
        var open: [Int] = [], oldStack: [Int] = [], newStack: [Int] = []
        var clips: [Rect] = [], dirty: [Rect] = [], holes: [Rect] = []
        var idleFrames = 0

        mutating func noteUnused() {
            guard byKey.capacity > 0 || oldTags.capacity > 0 else { idleFrames = 0; return }
            idleFrames += 1
            if idleFrames >= 64 { self = Scratch() }
        }

        var storageBytes: Int {
            var bytes = (byKey.capacity + byExact.capacity + byFlat.capacity) * MemoryLayout<KeyIndex>.stride
            bytes += votes.capacity * MemoryLayout<(Delta, Vote)>.stride
            bytes += claimed.capacity + keep.capacity
            bytes += pairs.capacity * MemoryLayout<Pair>.stride
            bytes += (oldTags.capacity + newTags.capacity) * MemoryLayout<Tag?>.stride
            let indices = tails.capacity + previous.capacity + oldLayerEnd.capacity + newLayerEnd.capacity
            bytes += (indices + open.capacity + oldStack.capacity + newStack.capacity) * MemoryLayout<Int>.stride
            bytes += (clips.capacity + dirty.capacity + holes.capacity) * MemoryLayout<Rect>.stride
            return bytes
        }
    }

    @inline(__always)
    static func keyOrder(_ a: KeyIndex, _ b: KeyIndex) -> Bool {
        a.key < b.key || (a.key == b.key && a.index < b.index)
    }

    @inline(__always)
    static func firstKey(_ sorted: [KeyIndex], _ key: UInt64) -> Int {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let m = (lo + hi) / 2
            if sorted[m].key < key { lo = m + 1 } else { hi = m }
        }
        return lo
    }

    /// The closest bit-exact match wins per voter. Stationary content
    /// votes zero and is excluded from the histogram, including duplicates.
    static func vote(_ old: [RenderInstance], _ new: [RenderInstance], _ size: Size, _ axis: Axis,
                     _ s: inout Scratch) -> Winner? {
        func voter(_ q: RenderInstance) -> Bool {
            q.params.y == KIND_GLYPH || q.params.y == KIND_RECT || q.params.y == KIND_IMAGE
        }
        s.byKey.removeAll(keepingCapacity: true)
        s.byKey.reserveCapacity(old.count)
        for i in old.indices where voter(old[i]) { s.byKey.append((voteKey(old[i], axis), i)) }
        s.byKey.sort(by: keyOrder)
        // Remove ambiguous buckets, bounding work on repeated glyph runs.
        let maximum = axis == .both ? 32 : 64
        var read = 0, write = 0
        while read < s.byKey.count {
            let key = s.byKey[read].key
            var end = read + 1
            while end < s.byKey.count && s.byKey[end].key == key { end += 1 }
            if end - read <= maximum {
                if read != write {
                    for i in read..<end { s.byKey[write + i - read] = s.byKey[i] }
                }
                write += end - read
            }
            read = end
        }
        s.byKey.removeLast(s.byKey.count - write)
        s.votes.removeAll(keepingCapacity: true)
        let mx = Float(min(size.0, UInt32(Int32.max))), my = Float(min(size.1, UInt32(Int32.max)))
        for q in new where voter(q) {
            guard let b = FrameDamage.instanceBounds(q, size: size) else { continue }
            let key = voteKey(q, axis)
            var i = firstKey(s.byKey, key)
            var best: (index: Int, delta: Delta, distance: UInt32)?
            while i < s.byKey.count && s.byKey[i].key == key {
                let index = s.byKey[i].index, other = old[index]
                i += 1
                let x = axis == .vertical ? 0 : q.rect.x - other.rect.x
                let y = axis == .horizontal ? 0 : q.rect.y - other.rect.y
                guard abs(x) < mx, abs(y) < my,
                      let dx = Int32(exactly: x), let dy = Int32(exactly: y) else { continue }
                let d = Delta(dx, dy), distance = dx.magnitude + dy.magnitude
                if let best, distance >= best.distance { continue }
                guard compatible(other.clip, q.clip, d), moved(other, q, by: d) else { continue }
                best = (index, d, distance)
                if distance == 0 { break }
            }
            guard let best, best.distance > 0,
                  let safe = safeClip(old[best.index], q, best.delta, size),
                  let clipped = FrameDamage.intersectRect(b, safe),
                  let r = clampDestination(clipped, best.delta, size) else { continue }
            if let v = s.votes[best.delta] { s.votes[best.delta] = (FrameDamage.joinRect(v.bounds, r), v.count + 1) }
            else { s.votes[best.delta] = (r, 1) }
        }
        func rank(_ item: (key: Delta, value: Vote)) -> (Int, Int64, Int32, Int32) {
            let d = item.key
            return (item.value.count, -Int64(d.x.magnitude + d.y.magnitude), d.x, d.y)
        }
        guard let winner = s.votes.max(by: { rank($0) < rank($1) }), winner.value.count >= 8 else { return nil }
        return Winner(delta: winner.key, bounds: winner.value.bounds)
    }
}
