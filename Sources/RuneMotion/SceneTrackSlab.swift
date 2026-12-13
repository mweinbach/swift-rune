// rune-motion/src/scene/storage.rs and scene/compact.rs
extension Scene {
    /// An idle node needs only a slot number. The first animated property in
    /// a slot is inline. Further properties use the existing packed bit ranks.
    struct HotTrackSlab: Sendable {
        private var slots: [NodeTracks] = []
        private var free: [UInt32] = []
        var count: Int { slots.count - free.count }
        var capacity: Int { slots.capacity }
        var estimatedBytes: Int {
            var bytes = motionStorage(slots) + motionStorage(free)
            for tracks in slots { bytes += motionStorage(tracks.entries) }
            return bytes
        }

        @inline(__always)
        subscript(_ slot: UInt32) -> NodeTracks {
            slot == Scene.noneIdx ? NodeTracks() : slots[Int(slot)]
        }

        mutating func set(_ slot: inout UInt32, _ property: Int, _ track: TrackId?) {
            if slot == Scene.noneIdx {
                guard track != nil, NodeTracks.slot(property) != nil else { return }
                if let old = free.popLast() { slot = old }
                else {
                    slot = UInt32(slots.count)
                    slots.append(NodeTracks())
                }
            }
            slots[Int(slot)][property] = track
            if slots[Int(slot)].isEmpty { release(&slot) }
        }

        mutating func release(_ slot: inout UInt32) {
            if slot == Scene.noneIdx { return }
            slots[Int(slot)] = NodeTracks()
            free.append(slot)
            slot = Scene.noneIdx
        }

        mutating func remap(_ slot: inout UInt32, _ indices: [UInt32]) {
            if slot == Scene.noneIdx { return }
            slots[Int(slot)].remap(indices)
            if slots[Int(slot)].isEmpty { release(&slot) }
        }

        /// Removing a track through AnimationStore does not immediately notify
        /// its scene. Clean up stale handles even when an animation blocks a store remap.
        mutating func pruneStale(in nodes: inout [Node], store: borrowing AnimationStore) {
            for i in nodes.indices where nodes[i].alive && nodes[i].hotSlot != Scene.noneIdx {
                let index = Int(nodes[i].hotSlot)
                var bits = slots[index].mask
                while bits != 0 {
                    let key = Int(NodeTracks.property(bits.trailingZeroBitCount).rawValue)
                    bits &= bits - 1
                    if let id = slots[index][key], !store.contains(id) { slots[index][key] = nil }
                }
                if slots[index].isEmpty { release(&nodes[i].hotSlot) }
            }
        }

        mutating func compact(_ nodes: inout [Node]) {
            #if DEBUG
            if !slots.isEmpty {
                var seen = [Bool](repeating: false, count: slots.count)
                for idx in free {
                    assert(!seen[Int(idx)] && slots[Int(idx)].isEmpty)
                    seen[Int(idx)] = true
                }
                for node in nodes where node.alive && node.hotSlot != Scene.noneIdx {
                    let index = Int(node.hotSlot)
                    assert(!seen[index] && !slots[index].isEmpty)
                    seen[index] = true
                }
                assert(!seen.contains(false))
            }
            #endif
            let live = count
            if live == 0 {
                if slots.capacity > 0 || free.capacity > 0 { self = HotTrackSlab() }
                return
            }
            guard slots.capacity > max(live * 2, 16) || free.capacity > 16 else { return }
            var next: [NodeTracks] = []
            next.reserveCapacity(live)
            for i in nodes.indices where nodes[i].alive && nodes[i].hotSlot != Scene.noneIdx {
                let packed = UInt32(next.count)
                next.append(slots[Int(nodes[i].hotSlot)])
                nodes[i].hotSlot = packed
            }
            slots = next
            free = []
        }
    }
}
