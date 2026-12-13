import RuneMotion

/// Paint captures its own index maps so readers can inspect the last frame after a remount.
/// A packed visit bit distinguishes a missing node from one painted at unit
/// scale. The common unscaled frame has no per-node transform allocation.
struct PresentedScales {
    private var seen = PaintBits()
    private var samples: [Vec2] = []
    // Motion may settle for a few frames after scale returns to identity.
    // Keep those flags independent of the much larger transform array.
    private var moving = PaintBits()
    private var live = PaintBits()
    private var byPath: [String: Int] = [:]
    private var byId: [NodeId: Int] = [:]
    private var scaleByPath: [String: Vec2] = [:]
    private var motionById: [NodeId: PaintScaleMotion] = [:]

    init(count: Int, byPath: [String: Int], byId: [NodeId: Int], hasExits: Bool) {
        // Exits can reuse live slots and share a path with their replacement. Keep paint-order
        // writes by path and by ID whenever the committed indices cannot describe the frame.
        if !hasExits && byPath.count == count && byId.count == count {
            self.byPath = byPath
            self.byId = byId
            seen.reset(count: count)
        }
    }

    init(scaleByPath: [String: Vec2] = [:], motionById: [NodeId: PaintScaleMotion] = [:]) {
        self.scaleByPath = scaleByPath
        self.motionById = motionById
    }

    mutating func record(at index: Int, path: String, id: NodeId, scale: Vec2, motion: PaintScaleMotion) {
        if seen.isEmpty {
            scaleByPath[path] = scale
            motionById[id] = motion
            return
        }
        seen[index] = true
        if motion == .moving && moving.isEmpty { moving.reset(count: seen.count) }
        if motion == .live && live.isEmpty { live.reset(count: seen.count) }
        if !moving.isEmpty { moving[index] = motion == .moving }
        if !live.isEmpty { live[index] = motion == .live }
        if samples.isEmpty {
            guard scale != Vec2(1, 1) else { return }
            samples = Array(repeating: Vec2(1, 1), count: seen.count)
        }
        samples[index] = scale
    }

    subscript(path: String) -> Vec2? {
        if seen.isEmpty { return scaleByPath[path] }
        guard let index = byPath[path], seen[index] else { return nil }
        return samples.isEmpty ? Vec2(1, 1) : samples[index]
    }

    func motion(for id: NodeId) -> PaintScaleMotion? {
        if seen.isEmpty { return motionById[id] }
        guard let index = byId[id], seen[index] else { return nil }
        if !moving.isEmpty && moving[index] { return .moving }
        if !live.isEmpty && live[index] { return .live }
        return .still
    }

    /// Ignore motion bookkeeping when scale and visibility did not change.
    /// The layout generation separately identifies the ordered mount slots.
    func sameAccessibilityGeometry(as other: Self) -> Bool {
        seen == other.seen && samples == other.samples && scaleByPath == other.scaleByPath
    }

    var sampleCapacity: Int { samples.capacity }

    // The index dictionaries share the mount's buffers.
    var retainedBytes: Int {
        seen.heapBytes + moving.heapBytes + live.heapBytes + PaintKeep.bytes(samples)
            + PaintKeep.bytes(scaleByPath) + PaintKeep.bytes(motionById)
    }
}
