import Foundation

extension Scene {
    /// Reclaims unused scene storage, including during continuous animations. Active
    /// timelines preserve external TrackIds, travel, pending segments and unread output.
    public mutating func shrinkToLive() {
        let live = index.count
        commitBuffers.shrink(live: live)
        let indexFloor = max(live * 2, 64)
        let nodeFloor = nodes.count > live ? max(live + live / 2, 64) : indexFloor
        let idle = min(max(live, 16), 256)
        if store.isAnimatingAny {
            shrinkArray(&out, floor: idle)
            shrinkArray(&paintChanged, floor: idle)
        } else {
            shrinkOutput(&out, idle: idle)
            shrinkOutput(&paintChanged, idle: idle)
        }
        shrinkArray(&late, floor: 16)
        shrinkArray(&exitingNodes, floor: 16)
        exitedCarry.shrink()
        shrinkArray(&toRemove, floor: 16)
        shrinkArray(&travelling, floor: 16)
        shrinkArray(&intents, floor: 16)
        shrinkArray(&handovers, floor: 16)
        shrinkDictionary(&transitionMotion, floor: 16)
        shrinkDictionary(&transitionOpacityMotion, floor: 16)
        shrinkDictionary(&launchEndpoints, floor: 16)
        shrinkDictionary(&paths, floor: 16)
        shrinkDictionary(&presentedExtras, floor: 16)

        let sceneSparse = nodes.capacity > nodeFloor
            || rests.capacity > nodeFloor
            || free.capacity > 64
            || index.capacity > indexFloor
            || order.capacity > nodeFloor
            || orderPos.capacity > nodeFloor
            || dirtySlots.capacity > nodeFloor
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
            sparse.remap(remap)
            nodes = newNodes
            rests = newRests
            index = newIndex
            free = []
            func remapSlots(_ slots: inout [UInt32], floor: Int) {
                var count = 0
                for k in slots.indices {
                    let slot = mapSlot(slots[k])
                    if slot != Self.noneIdx {
                        slots[count] = slot
                        count += 1
                    }
                }
                slots.removeLast(slots.count - count)
                shrinkArray(&slots, floor: floor)
            }
            if orderDirty {
                order = []
                orderPos = []
                invalidateSnapshot()
            } else {
                // Immediate readers such as samplingError must still see the live order.
                remapSlots(&order, floor: max(live, 16))
                orderPos = [UInt32](repeating: Self.noneIdx, count: nodes.count)
                for (position, slot) in order.enumerated() { orderPos[Int(slot)] = UInt32(position) }
            }
            remapSlots(&dirtySlots, floor: max(live, 16))
            remapSlots(&toRemove, floor: 16)
            remapSlots(&travelling, floor: 16)
        }

        sparse.shrink()
        transitions.compact(&nodes)
        visuals.compact(&nodes)
        presences.compact(&nodes)
        if !store.hasLivePendingSets { retireSettledBaseTracks() }
        hotTracks.pruneStale(in: &nodes, store: store)
        if let trackRemap = store.compactWithRemap() {
            for i in nodes.indices where nodes[i].alive && nodes[i].hotSlot != Self.noneIdx {
                hotTracks.remap(&nodes[i].hotSlot, trackRemap)
            }
        } else {
            store.shrinkTransient()
        }
        hotTracks.compact(&nodes)
    }

    /// The scene's authored fallback must reproduce both the raw track and the displayed
    /// color. A zero-alpha nonblack color, for example, loses its RGB in premultiplied lanes.
    private func baseLanes(_ i: Int, _ prop: PropId) -> (MotionLanes, Int)? {
        let n = nodes[i]
        switch prop {
        case Props.OPACITY.id: return (n.opacity.toLanes(), 1)
        case Props.FRAME.id:
            // Swift keeps the four edge values directly.
            return (n.frame.toLanes(), 4)
        case Props.OFFSET.id: return (n.baseOffset.toLanes(), 2)
        case Props.SCALE.id: return (n.baseScale2D.toLanes(), 2)
        case Props.UNIFORM_SCALE.id, Props.PRESENCE.id: return (MotionLanes(1), 1)
        case Props.PRESENCE_OPACITY.id:
            // Without an independent effects track, opacity follows spatial progress.
            if hotTracks[n.hotSlot][Int(Props.PRESENCE.id.rawValue)] != nil { return nil }
            return (MotionLanes(1), 1)
        case Props.ROTATE.id: return (n.baseRotate.toLanes(), 1)
        case Props.ROTATE_Y.id: return (n.baseRotateY.toLanes(), 1)
        case Props.ROTATE_X.id: return (n.baseRotateX.toLanes(), 1)
        case Props.BLUR_SCALAR.id:
            if hotTracks[n.hotSlot][Int(Props.BLUR.id.rawValue)] != nil { return nil }
            return (n.baseBlur.toLanes(), 1)
        case Props.BLUR.id: return (n.baseBlur.toLanes(), 1)
        case Props.CORNERS.id: return (nodeVisual(n).radius.toLanes(), 4)
        case Props.FILL.id, Props.BORDER.id:
            guard prop == Props.FILL.id ? n.hasFill : n.hasBorder else { return nil }
            let color = prop == Props.FILL.id ? nodeVisual(n).fill : n.border
            let lanes = color.toLanes()
            guard equalColorBits(MotionColor.fromLanes(lanes), color) else { return nil }
            return (lanes, 4)
        case Props.MASK.id: return (.zero, 4)
        default: return nil
        }
    }

    private mutating func retireSettledBaseTracks() {
        for i in nodes.indices where nodes[i].alive && !nodes[i].hasPath && isResting(i) {
            var bits = hotTracks[nodes[i].hotSlot].mask
            while bits != 0 {
                let prop = NodeTracks.property(bits.trailingZeroBitCount)
                bits &= bits - 1
                let key = Int(prop.rawValue)
                guard let id = hotTracks[nodes[i].hotSlot][key], store.contains(id),
                      store.tMeta[id.indexInt].sceneOwned,
                      let (base, count) = baseLanes(i, prop),
                      store.isTrackAtRestOnBits(id, lanes: base, count: count) else { continue }
                store.removeTrack(id)
                hotTracks.set(&nodes[i].hotSlot, key, nil)
            }
        }
    }
}

private func shrinkOutput<T>(_ values: inout [T], idle: Int) {
    // Array may round a requested capacity up by a few elements.
    guard values.capacity > max(idle, values.count + 1) else { return }
    if values.isEmpty {
        values = []
    } else {
        var compact: [T] = []
        compact.reserveCapacity(values.count)
        compact.append(contentsOf: values)
        values = compact
    }
}
