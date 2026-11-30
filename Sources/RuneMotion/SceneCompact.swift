import Foundation

extension Scene {
    /// Compacts dead node slots, animation tracks and scratch buffers to match live nodes when
    /// idle (nothing exiting, travelling or animating). Idempotent: a second call allocates and
    /// moves nothing (`scene/compact.rs`).
    public mutating func shrinkToLive() {
        if !exitingNodes.isEmpty || !travelling.isEmpty || store.isAnimatingAny {
            return
        }
        let live = index.count
        let nodeFloor = max(live * 2, 64)
        let sceneSparse = nodes.capacity > nodeFloor
            || rests.capacity > nodeFloor
            || free.capacity > 64
            || index.capacity > nodeFloor
            || order.capacity > nodeFloor
            || orderPos.capacity > nodeFloor
            || dirtySlots.capacity > nodeFloor
            || out.capacity > nodeFloor
            || late.capacity > 64
            || exitingNodes.capacity > 64
            || toRemove.capacity > 64
            || travelling.capacity > 64
            || intents.capacity > 64
            || handovers.capacity > 64
            || transitionMotion.capacity > max(transitionMotion.count * 2, 64)
            || launchEndpoints.capacity > max(launchEndpoints.count * 2, 64)

        if sceneSparse {
            let oldLen = nodes.count
            var remap = [UInt32](repeating: Self.noneIdx, count: oldLen)
            var newNodes: [Node] = []
            var newRests: [SceneRest] = []
            newNodes.reserveCapacity(live)
            newRests.reserveCapacity(live)
            for oldIdx in 0..<oldLen {
                let node = nodes[oldIdx]
                guard node.alive else { continue }
                let newIdx = UInt32(newNodes.count)
                remap[oldIdx] = newIdx
                newNodes.append(node)
                newRests.append(rests[oldIdx])
            }
            @inline(__always) func mapSlot(_ slot: UInt32) -> UInt32 {
                slot == Self.noneIdx ? Self.noneIdx : remap[Int(slot)]
            }
            var newIndex = Dictionary<UInt64, UInt32>(minimumCapacity: live)
            for i in newNodes.indices {
                newNodes[i].parent = mapSlot(newNodes[i].parent)
                newNodes[i].firstChild = mapSlot(newNodes[i].firstChild)
                newNodes[i].lastChild = mapSlot(newNodes[i].lastChild)
                newNodes[i].nextSibling = mapSlot(newNodes[i].nextSibling)
                newNodes[i].prevSibling = mapSlot(newNodes[i].prevSibling)
                newIndex[newNodes[i].id.rawValue] = UInt32(i)
            }
            rootHead = mapSlot(rootHead)
            rootTail = mapSlot(rootTail)
            exitingSlot = mapSlot(exitingSlot)
            nodes = newNodes
            rests = newRests
            index = newIndex
            free = []
            order = []
            orderPos = []
            var remappedDirty: [UInt32] = []
            remappedDirty.reserveCapacity(dirtySlots.count)
            for slot in dirtySlots {
                let mapped = mapSlot(slot)
                if mapped != Self.noneIdx {
                    remappedDirty.append(mapped)
                }
            }
            dirtySlots = remappedDirty
            shrinkArray(&dirtySlots, floor: max(live, 16))
            orderDirty = true
            invalidateSnapshot()
            shrinkArray(&out, floor: max(live, 16))
            shrinkArray(&late, floor: 16)
            shrinkArray(&exitingNodes, floor: 16)
            exitedCarry.shrink()
            shrinkArray(&toRemove, floor: 16)
            shrinkArray(&travelling, floor: 16)
            shrinkArray(&intents, floor: 16)
            shrinkArray(&handovers, floor: 16)
            shrinkDictionary(&transitionMotion, floor: 16)
            shrinkDictionary(&launchEndpoints, floor: 16)
        }

        if let trackRemap = store.compactWithRemap() {
            for i in nodes.indices {
                nodes[i].tracks.remap(trackRemap)
            }
        }
    }
}
