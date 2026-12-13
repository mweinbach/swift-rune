// rune-motion/src/scene/sparse.rs
extension Scene {
    /// Anchors, reveals and vertical rides are rare. Node flags keep ordinary
    /// presentation free of dictionary lookups, and keys track compact slot IDs.
    struct SparseProperties: Sendable {
        var anchors: [UInt32: Vec2] = [:]
        var reveals: [UInt32: Reveal] = [:]
        var verticalRides: [UInt32: Float] = [:]

        var estimatedBytes: Int {
            motionStorage(anchors) + motionStorage(reveals) + motionStorage(verticalRides)
        }

        mutating func remove(_ node: borrowing Node, _ slot: UInt32) {
            if node.hasAnchor { anchors.removeValue(forKey: slot) }
            if node.hasReveal { reveals.removeValue(forKey: slot) }
            if node.hasVerticalRide { verticalRides.removeValue(forKey: slot) }
        }

        mutating func remap(_ map: [UInt32]) {
            func move<Element>(_ entries: inout [UInt32: Element]) {
                guard !entries.isEmpty else { return }
                var next = Dictionary<UInt32, Element>(minimumCapacity: entries.count)
                for (slot, value) in entries where Int(slot) < map.count {
                    let moved = map[Int(slot)]
                    if moved != Scene.noneIdx { next[moved] = value }
                }
                entries = next
            }
            move(&anchors)
            move(&reveals)
            move(&verticalRides)
        }

        mutating func shrink() {
            shrinkDictionary(&anchors, floor: 16)
            shrinkDictionary(&reveals, floor: 16)
            shrinkDictionary(&verticalRides, floor: 16)
        }
    }

    @inline(__always)
    func nodeAnchor(_ i: Int) -> Vec2 {
        if nodes[i].hasAnchor, let value = sparse.anchors[UInt32(i)] { return value }
        return Vec2(0.5, 0.5)
    }

    @inline(__always)
    func nodeReveal(_ i: Int) -> Reveal? {
        nodes[i].hasReveal ? sparse.reveals[UInt32(i)] : nil
    }

    @inline(__always)
    func nodeRideVertical(_ i: Int) -> Float {
        if nodes[i].hasVerticalRide, let value = sparse.verticalRides[UInt32(i)] { return value }
        return 0
    }

    mutating func setNodeAnchor(_ i: Int, _ value: Vec2) {
        let custom = value != Vec2(0.5, 0.5)
        if custom { sparse.anchors[UInt32(i)] = value }
        else if nodes[i].hasAnchor { sparse.anchors.removeValue(forKey: UInt32(i)) }
        nodes[i].hasAnchor = custom
    }

    mutating func setNodeReveal(_ i: Int, _ value: Reveal?) {
        if value != nil || nodes[i].hasReveal { sparse.reveals[UInt32(i)] = value }
        nodes[i].hasReveal = value != nil
    }

    mutating func setNodeRideVertical(_ i: Int, _ value: Float) {
        if value != 0 { sparse.verticalRides[UInt32(i)] = value }
        else if nodes[i].hasVerticalRide { sparse.verticalRides.removeValue(forKey: UInt32(i)) }
        nodes[i].hasVerticalRide = value != 0
    }
}
