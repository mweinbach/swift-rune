import Foundation

internal func shrinkArray<T>(_ v: inout [T], floor: Int) {
    let cap = max(v.count * 2, floor)
    if v.capacity > cap {
        if v.isEmpty {
            v = []
        } else {
            var next: [T] = []
            next.reserveCapacity(cap)
            next.append(contentsOf: v)
            v = next
        }
    }
}

internal func shrinkDictionary<K: Hashable, V>(_ d: inout [K: V], floor: Int) {
    let cap = max(d.count * 2, floor)
    if d.capacity > cap {
        if d.isEmpty {
            d = [:]
        } else {
            var next = Dictionary<K, V>(minimumCapacity: cap)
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

    /// Compacts live tracks and lanes when idle (no active tracks) and capacity has grown far
    /// beyond live count. Returns `remap` mapping old track indices to new ones whenever any live
    /// track moved so `Scene` can rewrite its track handles (`store/compact.rs`).
    internal mutating func compactWithRemap() -> [UInt32]? {
        if !activeIndices.isEmpty {
            return nil
        }
        let liveTracks = index.count
        let laneFloor = max(liveTracks * 8, 256)
        let trackFloor = max(liveTracks * 2, 64)
        let sparse = tMeta.capacity > trackFloor
            || lTarget.capacity > laneFloor
            || trackFree.capacity > 64
            || extra.capacity > 64
            || pending.capacity > 64
            || activeIndices.capacity > 64
            || touchedBuffer.capacity > 64
            || setTouched.capacity > 64
            || starts.capacity > 64
            || tickedStarts.capacity > 64
            || index.capacity > trackFloor
            || nodeHead.capacity > max(nodeHead.count * 2, 64)
            || laneFree.contains { $0.capacity > 64 }
        if !sparse {
            return nil
        }

        if liveTracks == 0 {
            lTarget = []
            lValue = []
            lVel = []
            lLayer = []
            lMore = []
            lPending = []
            lCurve = []
            for i in laneFree.indices {
                laneFree[i] = []
            }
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
        var liveLanes = 0
        for t in 0..<oldLen where tMeta[t].alive {
            liveLanes += Int(tN[t])
        }

        var remap = [UInt32](repeating: Self.none, count: oldLen)
        var newLTarget: [Float] = []
        var newLValue: [Float] = []
        var newLVel: [Float] = []
        var newLLayer: [Layer] = []
        var newLMore: [UInt32] = []
        var newLPending: [UInt32] = []
        var newLCurve: [Curve] = []
        newLTarget.reserveCapacity(liveLanes)
        newLValue.reserveCapacity(liveLanes)
        newLVel.reserveCapacity(liveLanes)
        newLLayer.reserveCapacity(liveLanes)
        newLMore.reserveCapacity(liveLanes)
        newLPending.reserveCapacity(liveLanes)
        newLCurve.reserveCapacity(liveLanes)
        var newExtra: [Extra] = []
        var newPending: [Pending] = []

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
            let oldL0 = Int(tLane0[oldT])
            let n = Int(tN[oldT])
            let newL0 = UInt32(newLTarget.count)
            for l in oldL0..<(oldL0 + n) {
                newLTarget.append(lTarget[l])
                newLValue.append(lValue[l])
                newLVel.append(lVel[l])
                newLLayer.append(lLayer[l])
                newLCurve.append(lCurve[l])

                var mHead = Self.none
                var mTail = Self.none
                var curM = lMore[l]
                while curM != Self.none {
                    let e = extra[Int(curM)]
                    let idx = UInt32(newExtra.count)
                    newExtra.append(Extra(layer: e.layer, next: Self.none))
                    if mHead == Self.none {
                        mHead = idx
                    } else {
                        newExtra[Int(mTail)].next = idx
                    }
                    mTail = idx
                    curM = e.next
                }
                newLMore.append(mHead)

                var pHead = Self.none
                var pTail = Self.none
                var curP = lPending[l]
                while curP != Self.none {
                    let p = pending[Int(curP)]
                    let idx = UInt32(newPending.count)
                    newPending.append(Pending(
                        at: p.at,
                        target: p.target,
                        velocity: p.velocity,
                        curve: p.curve,
                        blend: p.blend,
                        next: Self.none
                    ))
                    if pHead == Self.none {
                        pHead = idx
                    } else {
                        newPending[Int(pTail)].next = idx
                    }
                    pTail = idx
                    curP = p.next
                }
                newLPending.append(pHead)
            }
            let prevHead = newNodeHead.updateValue(newT, forKey: meta.node.rawValue) ?? Self.none
            meta.nodeNext = prevHead
            newIndex[Key(node: meta.node.rawValue, prop: meta.prop.rawValue)] = newT
            newCountsByProperty[meta.prop, default: 0] += 1
            newTLane0.append(newL0)
            newTN.append(tN[oldT])
            newTSettleAt.append(tSettleAt[oldT])
            newTNextDue.append(tNextDue[oldT])
            newTSlot.append(tSlot[oldT])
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

        lTarget = newLTarget
        lValue = newLValue
        lVel = newLVel
        lLayer = newLLayer
        lMore = newLMore
        lPending = newLPending
        lCurve = newLCurve
        for i in laneFree.indices {
            laneFree[i] = []
        }
        tLane0 = newTLane0
        tN = newTN
        tSettleAt = newTSettleAt
        tNextDue = newTNextDue
        tSlot = newTSlot
        tMeta = newTMeta
        tClock = newTClock
        tHeld = newTHeld
        trackFree = []
        extra = newExtra
        extraFree = Self.none
        pending = newPending
        pendingFree = Self.none
        activeIndices = []
        index = newIndex
        countsByProperty = newCountsByProperty
        nodeHead = newNodeHead
        eventCarry.shrink()
        shrinkArray(&clockFree, floor: 16)
        return remap
    }
}
