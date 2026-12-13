/// The native views and the transparent holes in the Metal drawable must
/// move together. After four unchanged frames they can present asynchronously.
struct MaterialSettlement: Equatable, Sendable {
    static let settleFrames: UInt8 = 4
    private(set) var stableFrames: UInt8 = 0
    private(set) var active = false
    private(set) var pendingHide = false

    /// Compares visible native slots as a multiset. Stable IDs may reorder
    /// between frames, and duplicate IDs still need distinct matching slots.
    static func matches(slotCount: Int, slotAt: (Int) -> MaterialDraw?,
                        draws: [MaterialDraw], scale: Float, limit: Int,
                        resolve: (SystemMaterial) -> SystemMaterial) -> Bool {
        guard (0...128).contains(slotCount) else { return false }
        let cap = clampMaxNativeMaterials(limit)
        var shown = 0
        for i in 0..<slotCount where slotAt(i) != nil { shown += 1 }
        var matched = SIMD2<UInt64>.zero
        var wanted = 0
        for draw in draws {
            if wanted == cap { break }
            guard draw.rect.width > 0, draw.rect.height > 0, draw.opacity > 0.001 else { continue }
            wanted += 1
            if wanted > shown { return false }
            let material = resolve(draw.material)
            let proposed = draw.points(scale: scale)
            let alpha = min(1, max(0, proposed.opacity))
            var found = false
            for i in 0..<slotCount {
                let lane = i >> 6, bit = UInt64(1) << (i & 63)
                guard matched[lane] & bit == 0, let shown = slotAt(i),
                      shown.material == material, shown.id == proposed.id,
                      shown.rect == proposed.rect, shown.radius == proposed.radius,
                      shown.continuous == proposed.continuous, shown.blending == proposed.blending,
                      min(1, max(0, shown.opacity)) == alpha,
                      shown.params == proposed.params else { continue }
                matched[lane] |= bit
                found = true
                break
            }
            if !found { return false }
        }
        return wanted == shown
    }

    mutating func syncFlag(changed: Bool) -> Bool? {
        if changed {
            stableFrames = 0
            return true
        }
        if stableFrames < .max { stableFrames += 1 }
        return stableFrames >= Self.settleFrames ? false : nil
    }

    /// Deciding the dependency before nextDrawable avoids discarding an
    /// acquired drawable solely to change its transaction mode.
    @discardableResult
    mutating func step(mode: MaterialMode, visible: Bool, shown: Bool, matches: Bool,
                       flag: inout PresentSyncFlag) -> Bool? {
        active = visible && mode != .fallback
        pendingHide = !active && shown && mode != .unsynced
        if !active || mode == .unsynced {
            stableFrames = 0
            return flag.setMaterials(pendingHide)
        }
        guard let needed = syncFlag(changed: !matches) else { return nil }
        return flag.setMaterials(needed)
    }

    mutating func finishHide(flag: inout PresentSyncFlag) -> Bool? {
        guard pendingHide else { return nil }
        pendingHide = false
        return flag.setMaterials(false)
    }

    func requiresSync(mode: MaterialMode, hasHost: Bool, shown: Bool, flag: PresentSyncFlag) -> Bool {
        if flag.isSynced || pendingHide { return true }
        if !active { return shown }
        return mode == .unsynced || !hasHost || stableFrames < Self.settleFrames
    }
}
