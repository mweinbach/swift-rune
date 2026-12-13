// rune-psychoscript/src/scroll.rs
import Rune

/// A viewport can trigger many layout callbacks in one tick. Keep the last
/// position per path in first-delivery order, then notify JS at poll time.
struct ScriptScroll {
    static let trackCap = 1_024
    static let targetCap = 64
    struct Snapshot: Equatable {
        let offset: Vec2
        let max: Vec2
    }
    struct Pending {
        let handler: Handler
        let key: String?
        let pos: Snapshot
    }
    struct Target {
        let listKey: String
        let rowKey: String
        let inline: Bool
    }
    var last = [String: (pos: Snapshot, seq: UInt64)]()
    var pending = [String: Pending]()
    var order = [String]()
    var seq: UInt64 = 0
    var lastTarget = [String: Int]()
    var targets = [Target]()

    mutating func trim() {
        last = last.mapValues { $0 }
        pending = pending.mapValues { $0 }
        order = order.map { $0 }
        lastTarget = lastTarget.mapValues { $0 }
        targets = targets.map { $0 }
    }
    var retainedBytes: Int {
        var bytes = last.capacity * MemoryLayout<(String, Snapshot, UInt64)>.stride
        bytes += pending.capacity * MemoryLayout<(String, Pending)>.stride
        bytes += order.capacity * MemoryLayout<String>.stride
        bytes += lastTarget.capacity * MemoryLayout<(String, Int)>.stride
        bytes += targets.capacity * MemoryLayout<Target>.stride
        for key in last.keys { bytes += key.utf8.count }
        for key in order { bytes += 2 * key.utf8.count }
        for key in lastTarget.keys { bytes += key.utf8.count }
        for t in targets { bytes += t.listKey.utf8.count + t.rowKey.utf8.count }
        return bytes
    }

    mutating func queue(_ path: String, _ handler: Handler, _ key: String?, _ pos: ScrollPos) -> Bool {
        let snap = Snapshot(offset: pos.offset, max: pos.max)
        if last[path]?.pos == snap {
            seq &+= 1
            last[path]?.seq = seq
            if pending.removeValue(forKey: path) != nil { order.removeAll { $0 == path } }
            return false
        }
        let item = Pending(handler: handler, key: key, pos: snap)
        if let old = pending[path] {
            pending[path] = item
            return old.pos != snap
        }
        if pending.count >= Self.trackCap { pending.removeValue(forKey: order.removeFirst()) }
        pending[path] = item
        order.append(path)
        return true
    }
    mutating func takePending() -> [(String, Pending)] {
        guard !order.isEmpty else { return [] }
        defer { pending = [:]; order = [] }
        return order.compactMap { path in pending[path].map { (path, $0) } }
    }
    mutating func recordLast(_ path: String, _ snap: Snapshot) {
        seq &+= 1
        if last[path] == nil, last.count >= Self.trackCap,
           let first = last.min(by: { $0.value.seq < $1.value.seq })?.key {
            last[first] = nil
        }
        last[path] = (snap, seq)
    }
    mutating func queueTarget(_ listKey: String, _ rowKey: String, _ index: Int, inline: Bool) {
        if lastTarget[listKey] == nil, lastTarget.count >= Self.targetCap,
           let first = lastTarget.keys.first { lastTarget[first] = nil }
        lastTarget[listKey] = index
        targets.removeAll { $0.listKey == listKey }
        targets.append(Target(listKey: listKey, rowKey: rowKey, inline: inline))
    }
}

extension Script {
    func queueScroll(_ path: String, _ handler: Handler, _ key: String?, _ pos: ScrollPos) {
        guard vmId == handler.function.vmId else { return }
        if scroll.queue(path, handler, key, pos) { shared.wake() }
    }
    func queueScrollTo(_ listKey: String, _ rowKey: String, _ index: Int, inline: Bool) {
        scroll.queueTarget(listKey, rowKey, index, inline: inline)
        shared.mark()
        shared.wake()
    }
    func deliverScroll(_ tx: inout Tx?) -> Bool {
        if tx != nil {
            for target in scroll.targets {
                tx?.instant()
                if target.inline { tx?.scrollIntoView("\(target.listKey)/\(target.rowKey)") }
                else { tx?.scrollIntoViewIn(target.listKey, target.rowKey) }
            }
            scroll.targets.removeAll()
        }
        var delivered = false
        for (path, item) in scroll.takePending() {
            let p = item.pos
            let fields: EventFields = [
                "x": .number(Double(p.offset.x)), "y": .number(Double(p.offset.y)),
                "maxX": .number(Double(p.max.x)), "maxY": .number(Double(p.max.y)),
                "fy": normalized(p.offset.y, p.max.y)
            ]
            if item.handler.handle("scroll", item.key, fields: fields, tx: &tx),
               vmId == item.handler.function.vmId {
                scroll.recordLast(path, p)
                delivered = true
            }
        }
        return delivered
    }
}
