import RuneMotion

public enum ScrollCommitMode: Sendable, Equatable {
    case reconcile, authoritativeJump
}

public struct ScrollCommitCorrection: Sendable, Equatable {
    public var committedOffset: Vec2
    public var ackedPresenterDelta: SIMD2<Double>
    public var scrollEpoch: UInt64
    public var ackedSeq: UInt64
    public var mode: ScrollCommitMode

    public init(committedOffset: Vec2, ackedPresenterDelta: SIMD2<Double>, scrollEpoch: UInt64, ackedSeq: UInt64,
                mode: ScrollCommitMode) {
        self.committedOffset = committedOffset
        self.ackedPresenterDelta = ackedPresenterDelta
        self.scrollEpoch = scrollEpoch
        self.ackedSeq = ackedSeq
        self.mode = mode
    }

    public static func reconcileFrom(_ report: ScrollReport, committedOffset: Vec2) -> Self {
        Self(committedOffset: committedOffset, ackedPresenterDelta: report.cumulativePresenterDelta,
             scrollEpoch: report.scrollEpoch, ackedSeq: report.seq, mode: .reconcile)
    }

    public static func authoritativeJump(_ committedOffset: Vec2, ackedSeq: UInt64) -> Self {
        authoritativeJumpInEpoch(committedOffset, scrollEpoch: 0, ackedSeq: ackedSeq)
    }

    public static func authoritativeJumpInEpoch(_ committedOffset: Vec2, scrollEpoch: UInt64,
                                                ackedSeq: UInt64) -> Self {
        Self(committedOffset: committedOffset, ackedPresenterDelta: .zero, scrollEpoch: scrollEpoch,
             ackedSeq: ackedSeq, mode: .authoritativeJump)
    }
}

public struct ScrollReport: Sendable, Equatable {
    public var layer: RetainedLayerId
    public var scrollEpoch: UInt64
    public var seq: UInt64
    public var presentedOffset: Vec2
    public var cumulativePresenterDelta: SIMD2<Double>
    public var velocity: Vec2
    public var clampedEdges: ClampedEdges

    public init(layer: RetainedLayerId, scrollEpoch: UInt64, seq: UInt64, presentedOffset: Vec2,
                cumulativePresenterDelta: SIMD2<Double>, velocity: Vec2, clampedEdges: ClampedEdges) {
        self.layer = layer
        self.scrollEpoch = scrollEpoch
        self.seq = seq
        self.presentedOffset = presentedOffset
        self.cumulativePresenterDelta = cumulativePresenterDelta
        self.velocity = velocity
        self.clampedEdges = clampedEdges
    }
}

public enum StructuralOp: Sendable, Equatable {
    case insert(layer: RetainedLayerDesc, index: Int? = nil)
    case remove(id: RetainedLayerId)
    case reorder(id: RetainedLayerId, newIndex: Int)
    case replaceHitRegions(id: RetainedLayerId, generation: TargetGeneration, hitRegions: [HitRegion])
    case updateResourceFences(id: RetainedLayerId, fences: [ResourceFence])
    case markContentDirty(id: RetainedLayerId, contentId: UInt64?)
    case updateBounds(id: RetainedLayerId, localBounds: PresentRect, clipRect: PresentRect)
    case setViewport(viewport: PresentRect, dpiScale: Float)
}

private enum PresenterPropertySlot: Hashable {
    case translation, opacity, clip, populatedRange, pinned, scrollDelta, scrollMotion, scrollCommit

    /// Updates on one axis of state can change how an earlier property would
    /// have been interpreted. Preserve those barriers when coalescing.
    var barriers: [Self] {
        switch self {
        case .populatedRange: [.scrollDelta, .scrollMotion, .scrollCommit]
        case .pinned: [.translation, .scrollDelta, .scrollMotion, .scrollCommit]
        case .translation: [.pinned]
        case .scrollCommit: [.scrollDelta, .scrollMotion, .populatedRange, .pinned]
        case .scrollDelta: [.scrollMotion, .scrollCommit, .populatedRange, .pinned]
        case .scrollMotion: [.scrollDelta, .scrollCommit, .populatedRange, .pinned]
        case .opacity, .clip: []
        }
    }
}

public enum PropertyUpdate: Sendable, Equatable {
    case setTranslation(id: RetainedLayerId, target: Vec2, spring: Spring? = nil)
    case setOpacity(id: RetainedLayerId, target: Float, spring: Spring? = nil, forceIsolated: Bool? = nil)
    case setClip(id: RetainedLayerId, clipRect: PresentRect)
    case setPopulatedRange(id: RetainedLayerId, populated: PopulatedRange)
    case setPinnedForComposition(id: RetainedLayerId, pinned: Bool)
    case scrollDelta(id: RetainedLayerId, delta: Vec2)
    case scrollImpulse(id: RetainedLayerId, velocity: Vec2, decay: Decay? = nil)
    case stopScrollMomentum(id: RetainedLayerId)
    case scrollCommit(id: RetainedLayerId, correction: ScrollCommitCorrection)

    public var layerId: RetainedLayerId {
        switch self {
        case let .setTranslation(id, _, _), let .setOpacity(id, _, _, _), let .setClip(id, _),
             let .setPopulatedRange(id, _), let .setPinnedForComposition(id, _), let .scrollDelta(id, _),
             let .scrollImpulse(id, _, _), let .stopScrollMomentum(id), let .scrollCommit(id, _): id
        }
    }

    fileprivate var slot: PresenterPropertySlot {
        switch self {
        case .setTranslation: .translation
        case .setOpacity: .opacity
        case .setClip: .clip
        case .setPopulatedRange: .populatedRange
        case .setPinnedForComposition: .pinned
        case .scrollDelta: .scrollDelta
        case .scrollImpulse, .stopScrollMomentum: .scrollMotion
        case .scrollCommit: .scrollCommit
        }
    }

    fileprivate func merged(with newer: Self) -> Self? {
        func instant(_ spring: Spring?) -> Bool { spring == nil || spring == Spring.none }
        switch (self, newer) {
        case let (.setTranslation(_, _, a), .setTranslation(_, _, b)):
            return instant(a) && !instant(b) ? nil : newer
        case let (.setOpacity(_, _, a, previous), .setOpacity(id, target, b, isolated)):
            if instant(a) && !instant(b) { return nil }
            return .setOpacity(id: id, target: target, spring: b, forceIsolated: isolated ?? previous)
        case let (.scrollDelta(id, a), .scrollDelta(_, b)):
            let x = presentVector(a), y = presentVector(b)
            return .scrollDelta(id: id, delta: Vec2(x.x + y.x, x.y + y.y))
        case let (.scrollCommit(_, a), .scrollCommit(_, b)):
            guard a.mode == .reconcile, b.mode == .reconcile, a.scrollEpoch == b.scrollEpoch else { return nil }
            return b.ackedSeq >= a.ackedSeq ? newer : self
        default:
            return newer
        }
    }
}

public enum PatchOp: Sendable, Equatable {
    case structural(StructuralOp)
    case property(PropertyUpdate)
}

public struct ScenePatch: Sendable, Equatable {
    public var seq: UInt64
    public var endSeq: UInt64
    public var sceneGen: SceneGeneration
    public var surfaceGen: SurfaceGeneration
    public var deviceGen: DeviceGeneration
    public var ops: [PatchOp]
    public var coalescedCount: UInt64

    public init(seq: UInt64, endSeq: UInt64? = nil, sceneGen: SceneGeneration, surfaceGen: SurfaceGeneration,
                deviceGen: DeviceGeneration, ops: [PatchOp] = [], coalescedCount: UInt64 = 0) {
        self.seq = seq
        self.endSeq = endSeq ?? seq
        self.sceneGen = sceneGen
        self.surfaceGen = surfaceGen
        self.deviceGen = deviceGen
        self.ops = ops
        self.coalescedCount = coalescedCount
    }

    public func withStructural(_ op: StructuralOp) -> Self {
        var c = self
        c.ops.append(.structural(op))
        return c
    }

    public func withProperty(_ op: PropertyUpdate) -> Self {
        var c = self
        c.ops.append(.property(op))
        return c
    }

    public var hasStructuralOps: Bool {
        ops.contains { if case .structural = $0 { return true }; return false }
    }

    @discardableResult
    public mutating func coalesceInPlace() -> UInt64 {
        var batch = PatchBatch()
        for op in ops {
            switch op {
            case let .structural(value): batch.pushStructural(value)
            case let .property(value): batch.pushProperty(value)
            }
        }
        let folded = batch.coalescedCount
        ops = batch.intoOps()
        coalescedCount = presentAdding(coalescedCount, folded)
        return folded
    }

    /// A nil result leaves both patches available for separate submission.
    public mutating func tryCoalescePropertyOnly(_ newer: Self) -> UInt64? {
        guard endSeq >= seq, newer.endSeq >= newer.seq, !newer.hasStructuralOps,
              newer.surfaceGen == surfaceGen, newer.deviceGen == deviceGen,
              newer.seq == endSeq &+ 1 else { return nil }
        endSeq = newer.endSeq
        sceneGen = newer.sceneGen
        coalescedCount = presentAdding(coalescedCount, newer.coalescedCount)
        ops.append(contentsOf: newer.ops)
        return coalesceInPlace()
    }
}

public struct PatchBatch: Sendable {
    private struct Key: Hashable, Sendable {
        var layer: RetainedLayerId
        var slot: PresenterPropertySlot
    }

    private var ops: [PatchOp] = []
    private var pending: [PropertyUpdate] = []
    private var index: [Key: Int] = [:]
    public private(set) var coalescedCount: UInt64 = 0

    public init() {}
    public var isEmpty: Bool { ops.isEmpty && pending.isEmpty }

    public mutating func pushStructural(_ op: StructuralOp) {
        if case let .remove(id) = op {
            let before = pending.count
            pending.removeAll { $0.layerId == id }
            coalescedCount = presentAdding(coalescedCount, UInt64(before - pending.count))
        }
        flushPending()
        ops.append(.structural(op))
    }

    public mutating func pushProperty(_ property: PropertyUpdate) {
        let key = Key(layer: property.layerId, slot: property.slot)
        if let i = index[key], let merged = pending[i].merged(with: property) {
            pending[i] = merged
            coalescedCount = presentAdding(coalescedCount)
            return
        }
        for slot in key.slot.barriers { index.removeValue(forKey: Key(layer: key.layer, slot: slot)) }
        index[key] = pending.count
        pending.append(property)
    }

    private mutating func flushPending() {
        for property in pending { ops.append(.property(property)) }
        pending.removeAll(keepingCapacity: true)
        index.removeAll(keepingCapacity: true)
    }

    fileprivate consuming func intoOps() -> [PatchOp] {
        flushPending()
        return ops
    }

    public consuming func finish(seq: UInt64, sceneGen: SceneGeneration, surfaceGen: SurfaceGeneration,
                                 deviceGen: DeviceGeneration) -> ScenePatch {
        flushPending()
        return ScenePatch(seq: seq, sceneGen: sceneGen, surfaceGen: surfaceGen, deviceGen: deviceGen,
                          ops: ops, coalescedCount: coalescedCount)
    }
}

public struct SceneSnapshot: Sendable, Equatable {
    public var sceneGen: SceneGeneration
    public var surfaceGen: SurfaceGeneration
    public var deviceGen: DeviceGeneration
    public var nextSeq: UInt64
    public var viewport: PresentRect
    public var dpiScale: Float
    public var layers: [RetainedLayerDesc]

    public init(sceneGen: SceneGeneration, surfaceGen: SurfaceGeneration, deviceGen: DeviceGeneration,
                nextSeq: UInt64, viewport: PresentRect, dpiScale: Float, layers: [RetainedLayerDesc]) {
        self.sceneGen = sceneGen
        self.surfaceGen = surfaceGen
        self.deviceGen = deviceGen
        self.nextSeq = nextSeq
        self.viewport = viewport
        self.dpiScale = dpiScale
        self.layers = layers
    }
}

public enum SnapshotReason: Sendable, Equatable {
    case uninitialized
    case sequenceGap(expected: UInt64, got: UInt64)
    case channelOverflow(expectedSeq: UInt64)
    case surfaceChanged(surfaceGen: SurfaceGeneration)
    case deviceLost(deviceGen: DeviceGeneration)
    case explicit
}

public enum PatchApplyError: Error, Sendable, Equatable {
    case needsSnapshot(SnapshotReason)
    case staleSurface(expected: SurfaceGeneration, got: SurfaceGeneration)
    case staleDevice(expected: DeviceGeneration, got: DeviceGeneration)
    case stopped
}

public struct FallbackRejection: Sendable, Equatable {
    public var layer: RetainedLayerId
    public var reason: FallbackReason

    public init(layer: RetainedLayerId, reason: FallbackReason) {
        self.layer = layer
        self.reason = reason
    }
}
