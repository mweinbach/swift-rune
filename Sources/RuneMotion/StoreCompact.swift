import Foundation

internal func shrinkArray<T>(_ v: inout [T], floor: Int) {
    let cap = max(v.count * 2, floor)
    if v.capacity > cap {
        if v.isEmpty {
            v = []
        } else {
            var next: [T] = []
            next.reserveCapacity(v.count)
            next.append(contentsOf: v)
            v = next
        }
    }
}

internal func shrinkDictionary<K: Hashable, V>(_ d: inout [K: V], floor: Int) {
    let cap = max(d.count * 2, floor)
    if (d.isEmpty && d.capacity > 0) || d.capacity > cap * 2 {
        if d.isEmpty {
            d = [:]
        } else {
            var next = Dictionary<K, V>(minimumCapacity: d.count)
            for (k, v) in d {
                next[k] = v
            }
            d = next
        }
    }
}

extension AnimationStore {
    internal var isAnimatingAny: Bool {
        !activeIndices.isEmpty
    }

    /// Lane indices belong to the store. A track ID can be held by a clock, choreography
    /// or a caller, so a live timeline is compacted without moving its track slots.
    private struct PackedLanes {
        var target: [Float] = []
        var origin: [Float] = []
        var value: [Float] = []
        var velocity: [Float] = []
        var layer: [Layer] = []
        var more: [UInt32] = []
        var scheduled: [UInt32] = []
        var curve: [Curve] = []
        var extras: [Extra] = []
        var segments: [Pending] = []

        init(count: Int) {
            target.reserveCapacity(count)
            origin.reserveCapacity(count)
            value.reserveCapacity(count)
            velocity.reserveCapacity(count)
            layer.reserveCapacity(count)
            more.reserveCapacity(count)
            scheduled.reserveCapacity(count)
            curve.reserveCapacity(count)
        }

        mutating func append(_ store: borrowing AnimationStore, track t: Int) -> UInt32 {
            let result = UInt32(target.count)
            let start = Int(store.tLane0[t])
            for l in start..<(start + Int(store.tN[t])) {
                target.append(store.lTarget[l])
                origin.append(store.lOrigin[l])
                value.append(store.lValue[l])
                velocity.append(store.lVel[l])
                layer.append(store.lLayer[l])
                curve.append(store.lCurve[l])

                // Compact each linked run contiguously in its original traversal order.
                // Copy the entire records, including restWithin and any explicit velocity.
                var m = store.lMore[l]
                more.append(m == AnimationStore.none ? m : UInt32(extras.count))
                while m != AnimationStore.none {
                    var item = store.extra[Int(m)]
                    m = item.next
                    if m != AnimationStore.none { item.next = UInt32(extras.count + 1) }
                    extras.append(item)
                }
                var p = store.lPending[l]
                scheduled.append(p == AnimationStore.none ? p : UInt32(segments.count))
                while p != AnimationStore.none {
                    var segment = store.pending[Int(p)]
                    p = segment.next
                    if p != AnimationStore.none { segment.next = UInt32(segments.count + 1) }
                    segments.append(segment)
                }
            }
            return result
        }

        consuming func install(into store: inout AnimationStore) {
            store.lTarget = target
            store.lOrigin = origin
            store.lValue = value
            store.lVel = velocity
            store.lLayer = layer
            store.lMore = more
            store.lPending = scheduled
            store.lCurve = curve
            for i in store.laneFree.indices { store.laneFree[i] = [] }
            store.extra = extras
            store.extraFree = AnimationStore.none
            store.pending = segments
            store.pendingFree = AnimationStore.none
        }
    }

    private var liveLaneCount: Int {
        var count = 0
        for t in tMeta.indices where tMeta[t].alive { count += Int(tN[t]) }
        return count
    }

    internal mutating func shrinkTransient() {
        shrinkArray(&touchedBuffer, floor: 64)
        shrinkArray(&setTouched, floor: 64)
        shrinkArray(&starts, floor: 64)
        shrinkArray(&tickedStarts, floor: 64)
        eventCarry.shrink()
        shrinkArray(&clockFree, floor: 16)
    }

    /// Active stores can pack sparse lane pools without renumbering any tracks. At rest,
    /// also compact track slots and return a remap for the scene's cached handles.
    internal mutating func compactWithRemap() -> [UInt32]? {
        let liveTracks = index.count
        let laneFloor = max(liveTracks * 8, 256)
        let trackFloor = max(liveTracks * 2, 64)
        let lanesSparse = (lTarget.capacity > laneFloor &&
            (laneFree.contains { !$0.isEmpty } || lTarget.capacity > max(lTarget.count * 2, 256)))
            || laneFree.contains { $0.capacity > 64 }
        let extraSparse = (extraFree != Self.none && extra.capacity > 64)
            || extra.capacity > max(extra.count * 2, 64)
        let pendingSparse = (pendingFree != Self.none && pending.capacity > 64)
            || pending.capacity > max(pending.count * 2, 64)
        if isAnimatingAny {
            if lanesSparse || extraSparse || pendingSparse {
                var packed = PackedLanes(count: liveLaneCount)
                for t in tMeta.indices where tMeta[t].alive {
                    let next = packed.append(self, track: t)
                    tLane0[t] = next
                }
                packed.install(into: &self)
            }
            shrinkArray(&activeIndices, floor: 64)
            shrinkTransient()
            return nil
        }
        let sparse = tMeta.capacity > trackFloor
            || lanesSparse || extraSparse || pendingSparse
            || trackFree.capacity > 64
            || activeIndices.capacity > 64
            || touchedBuffer.capacity > max(touchedBuffer.count * 2, 64)
            || setTouched.capacity > max(setTouched.count * 2, 64)
            || starts.capacity > max(starts.count * 2, 64)
            || tickedStarts.capacity > max(tickedStarts.count * 2, 64)
            || index.capacity > trackFloor
            || nodeHead.capacity > max(nodeHead.count * 2, 64)
        guard sparse else { return nil }

        if liveTracks == 0 {
            eventCarry.updateEach {
                if case let .settled(track, node, prop) = $0 {
                    let retired = TrackId(index: Self.none, generation: track.generation)
                    $0 = .settled(track: retired, node: node, prop: prop)
                }
            }
            PackedLanes(count: 0).install(into: &self)
            tLane0 = []
            tN = []
            tSettleAt = []
            tNextDue = []
            tSlot = []
            tMeta = []
            tClock = []
            tHeld = []
            trackFree = []
            extra = []
            extraFree = Self.none
            pending = []
            pendingFree = Self.none
            activeIndices = []
            touchedBuffer = []
            setTouched = []
            starts = []
            tickedStarts = []
            index = [:]
            countsByProperty = [:]
            nodeHead = [:]
            eventCarry.shrink()
            shrinkArray(&clockFree, floor: 16)
            return []
        }

        let oldLen = tMeta.count
        var packed = PackedLanes(count: liveLaneCount)
        var remap = [UInt32](repeating: Self.none, count: oldLen)
        var newTLane0: [UInt32] = []
        var newTN: [UInt8] = []
        var newTSettleAt: [Double] = []
        var newTNextDue: [Double] = []
        var newTSlot: [UInt32] = []
        var newTMeta: [Meta] = []
        var newTClock: [UInt32] = []
        var newTHeld: [Bool] = []
        newTLane0.reserveCapacity(liveTracks)
        newTN.reserveCapacity(liveTracks)
        newTSettleAt.reserveCapacity(liveTracks)
        newTNextDue.reserveCapacity(liveTracks)
        newTSlot.reserveCapacity(liveTracks)
        newTMeta.reserveCapacity(liveTracks)
        newTClock.reserveCapacity(liveTracks)
        newTHeld.reserveCapacity(liveTracks)

        var newIndex = Dictionary<Key, UInt32>(minimumCapacity: liveTracks)
        var newNodeHead = Dictionary<UInt64, UInt32>(minimumCapacity: nodeHead.count)
        var newCountsByProperty = Dictionary<PropId, Int>(minimumCapacity: countsByProperty.count)

        for oldT in 0..<oldLen {
            var meta = tMeta[oldT]
            guard meta.alive else { continue }
            let newT = UInt32(newTMeta.count)
            remap[oldT] = newT
            let newL0 = packed.append(self, track: oldT)
            let prevHead = newNodeHead.updateValue(newT, forKey: meta.node.rawValue) ?? Self.none
            meta.nodeNext = prevHead
            newIndex[Key(node: meta.node.rawValue, prop: meta.prop.rawValue)] = newT
            newCountsByProperty[meta.prop, default: 0] += 1
            newTLane0.append(newL0)
            newTN.append(tN[oldT])
            newTSettleAt.append(tSettleAt[oldT])
            newTNextDue.append(tNextDue[oldT])
            newTSlot.append(Self.none)
            newTMeta.append(meta)
            newTClock.append(tClock[oldT])
            newTHeld.append(tHeld[oldT])
        }

        let oldMeta = tMeta
        func remapIds(_ ids: inout [TrackId]) {
            var kept: [TrackId] = []
            for var id in ids {
                let old = id.indexInt
                guard old < remap.count else { continue }
                let newT = remap[old]
                if newT == Self.none || !oldMeta[old].alive || oldMeta[old].generation != id.generation {
                    continue
                }
                id.index = newT
                kept.append(id)
            }
            ids = kept
            shrinkArray(&ids, floor: 16)
        }
        remapIds(&touchedBuffer)
        remapIds(&setTouched)
        remapIds(&starts)
        remapIds(&tickedStarts)

        eventCarry.updateEach { event in
            guard case let .settled(track, node, prop) = event else { return }
            var updated = track
            let i = track.indexInt
            if i < oldLen, oldMeta[i].alive, oldMeta[i].generation == track.generation {
                updated.index = remap[i]
            } else {
                updated.index = Self.none
            }
            event = .settled(track: updated, node: node, prop: prop)
        }
        packed.install(into: &self)
        tLane0 = newTLane0
        tN = newTN
        tSettleAt = newTSettleAt
        tNextDue = newTNextDue
        tSlot = newTSlot
        tMeta = newTMeta
        tClock = newTClock
        tHeld = newTHeld
        trackFree = []
        activeIndices = []
        index = newIndex
        countsByProperty = newCountsByProperty
        nodeHead = newNodeHead
        eventCarry.shrink()
        shrinkArray(&clockFree, floor: 16)
        return remap
    }
}
