/// The storage owned by motion tables, measured in bytes of reserved capacity.
/// Count a dictionary's key/value slots and one byte per slot for occupancy.
/// Inline values are already part of the surrounding struct.
@inline(__always)
internal func motionStorage<Element>(_ values: borrowing [Element]) -> Int {
    values.capacity * MemoryLayout<Element>.stride
}

@inline(__always)
internal func motionStorage<Key, Value>(_ values: borrowing [Key: Value]) -> Int {
    values.capacity * (MemoryLayout<(Key, Value)>.stride + 1)
}

extension AnimationStore {
    /// Retained animation lanes, tracks, free lists, clocks and queued events.
    public var estimatedBytes: Int {
        var bytes = motionStorage(lTarget) + motionStorage(lOrigin) + motionStorage(lValue) + motionStorage(lVel)
        bytes += motionStorage(lLayer) + motionStorage(lMore) + motionStorage(lPending) + motionStorage(lCurve)
        bytes += motionStorage(laneFree)
        for entries in laneFree { bytes += motionStorage(entries) }
        bytes += motionStorage(tLane0) + motionStorage(tN) + motionStorage(tSettleAt) + motionStorage(tNextDue)
        bytes += motionStorage(tSlot) + motionStorage(tMeta) + motionStorage(tClock) + motionStorage(tHeld)
        bytes += motionStorage(trackFree) + motionStorage(clocks) + motionStorage(clockFree) + motionStorage(nodeClock)
        bytes += motionStorage(activeIndices) + motionStorage(touchedBuffer) + motionStorage(setTouched)
        bytes += motionStorage(starts) + motionStorage(tickedStarts) + motionStorage(extra) + motionStorage(pending)
        bytes += motionStorage(index) + motionStorage(countsByProperty) + motionStorage(nodeHead)
        bytes += eventCarry.estimatedBytes
        return bytes
    }
}

extension Scene {
    /// Estimated capacity of the live scene and its motion store. The ordered
    /// pose index shares its position table with the last frame. Count it
    /// once and include a keyed copy only if a caller materialized one.
    public var estimatedBytes: Int {
        var bytes = store.estimatedBytes
        bytes += motionStorage(nodes) + motionStorage(rests) + motionStorage(free) + motionStorage(index)
        for node in nodes {
            if node.authored != nil { bytes += AuthoredVisuals.estimatedBytes }
        }
        bytes += transitions.estimatedBytes + presences.estimatedBytes
        bytes += hotTracks.estimatedBytes + visuals.estimatedBytes + sparse.estimatedBytes
        bytes += motionStorage(paths) + motionStorage(presentedExtras) + motionStorage(paintChanged)
        bytes += motionStorage(order) + motionStorage(orderPos) + motionStorage(dirtySlots)
        bytes += motionStorage(out) + motionStorage(late) + motionStorage(exitingNodes)
        bytes += motionStorage(toRemove) + motionStorage(travelling) + motionStorage(launchEndpoints)
        bytes += motionStorage(intents) + motionStorage(handovers)
        bytes += motionStorage(transitionOpacityMotion) + motionStorage(transitionMotion)
        bytes += snapshotStorageBytes + exitedCarry.estimatedBytes + commitBuffers.estimatedBytes
        return bytes
    }
}
