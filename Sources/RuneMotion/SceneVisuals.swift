// rune-motion/src/scene/intern.rs
extension Scene {
    /// Many rows share the same fill and corners. Use the lane bits as keys so
    /// signed zeroes and NaN payloads survive interning and compaction.
    struct Visual: Sendable, Hashable {
        var radius: Corners
        var fill: MotionColor
        static let identity = Self(radius: .zeroValue, fill: .zeroValue)

        static func == (lhs: Self, rhs: Self) -> Bool {
            equalLaneBits(lhs.radius, rhs.radius) && equalColorBits(lhs.fill, rhs.fill)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(radius.topLeft.bitPattern)
            hasher.combine(radius.topRight.bitPattern)
            hasher.combine(radius.bottomRight.bitPattern)
            hasher.combine(radius.bottomLeft.bitPattern)
            hasher.combine(fill.r.bitPattern)
            hasher.combine(fill.g.bitPattern)
            hasher.combine(fill.b.bitPattern)
            hasher.combine(fill.a.bitPattern)
        }
    }

    struct VisualTable: Sendable {
        private static let linearLimit = 32
        private var entries: [Visual] = []
        private var lookup: [Visual: UInt16] = [:]
        private var overflow: [NodeId: Visual] = [:]
        private var removedSinceCompact = false

        var count: Int { entries.count }
        var overflowCount: Int { overflow.count }
        var estimatedBytes: Int {
            motionStorage(entries) + motionStorage(lookup) + motionStorage(overflow)
        }

        mutating func intern(_ node: NodeId, _ radius: Corners, _ fill: MotionColor) -> UInt16 {
            let visual = Visual(radius: radius, fill: fill)
            if !overflow.isEmpty { overflow.removeValue(forKey: node) }
            if visual == .identity { return 0 }
            if let found = lookup.isEmpty ? entries.firstIndex(of: visual).map(UInt16.init) : lookup[visual] {
                return found
            }
            if entries.isEmpty { entries.append(.identity) }
            guard entries.count < Int(UInt16.max) else {
                overflow[node] = visual
                return .max
            }
            let id = UInt16(entries.count)
            entries.append(visual)
            if !lookup.isEmpty {
                lookup[visual] = id
            } else if entries.count >= Self.linearLimit {
                lookup.reserveCapacity(entries.count)
                for i in entries.indices { lookup[entries[i]] = UInt16(i) }
            }
            return id
        }

        @inline(__always)
        func get(_ id: UInt16, _ node: NodeId) -> Visual {
            if id == 0 { return .identity }
            if id == .max { return overflow[node] ?? .identity }
            return entries[Int(id)]
        }

        mutating func release(_ id: UInt16, _ node: NodeId) {
            if id == .max { overflow.removeValue(forKey: node) }
            if id != 0 { removedSinceCompact = true }
        }

        mutating func compact(_ nodes: inout [Node]) {
            guard removedSinceCompact else { return }
            var next = VisualTable()
            for i in nodes.indices where nodes[i].alive && nodes[i].visual != 0 {
                let node = nodes[i].id
                let previous = get(nodes[i].visual, node)
                nodes[i].visual = next.intern(node, previous.radius, previous.fill)
            }
            self = next
        }
    }

    @inline(__always)
    func nodeVisual(_ node: borrowing Node) -> Visual {
        visuals.get(node.visual, node.id)
    }
}
