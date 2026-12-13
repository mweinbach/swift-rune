import RuneMotion

public let MAX_OVERLAY_OCCLUDERS = 512

/// A stable layer identity with optional motion targets. The impulse sequence
/// prevents retransmitting an inertial kick on an unrelated paint commit.
public struct RetainedLayerSpec: Sendable {
    public var id: RetainedLayerId
    public var translation: Vec2
    public var translationSpring: Spring?
    public var opacity: Float
    public var opacitySpring: Spring?
    public var forceIsolated: Bool
    public var scroll: ScrollConfig?
    public var scrollImpulse: (seq: UInt64, velocity: Vec2)?
    public var traits: LayerTraits
    public var resourceFences: [ResourceFence]
    public var pinnedForComposition: Bool
    public var preferThreaded: Bool

    public init(id: RetainedLayerId, translation: Vec2 = .zero, translationSpring: Spring? = nil,
                opacity: Float = 1, opacitySpring: Spring? = nil, forceIsolated: Bool = false,
                scroll: ScrollConfig? = nil, scrollImpulse: (seq: UInt64, velocity: Vec2)? = nil,
                traits: LayerTraits = .supported2D, resourceFences: [ResourceFence] = [],
                pinnedForComposition: Bool = false, preferThreaded: Bool = false) {
        self.id = id
        self.translation = translation
        self.translationSpring = translationSpring
        self.opacity = opacity
        self.opacitySpring = opacitySpring
        self.forceIsolated = forceIsolated
        self.scroll = scroll
        self.scrollImpulse = scrollImpulse
        self.traits = traits
        self.resourceFences = resourceFences
        self.pinnedForComposition = pinnedForComposition
        self.preferThreaded = preferThreaded
    }

    public func withTranslation(_ translation: Vec2) -> Self {
        var c = self
        c.translation = presentVector(translation)
        c.translationSpring = nil
        return c
    }

    public func withTranslationSpring(_ translation: Vec2, spring: Spring) -> Self {
        var c = withTranslation(translation)
        c.translationSpring = spring
        return c
    }

    public func withOpacity(_ opacity: Float) -> Self {
        var c = self
        c.opacity = presentClamp(opacity, 0, 1)
        c.opacitySpring = nil
        return c
    }

    public func withOpacitySpring(_ opacity: Float, spring: Spring) -> Self {
        var c = withOpacity(opacity)
        c.opacitySpring = spring
        return c
    }

    public func withForceIsolated(_ value: Bool) -> Self { var c = self; c.forceIsolated = value; return c }
    public func withScroll(_ config: ScrollConfig) -> Self { var c = self; c.scroll = config; return c }
    public func withTraits(_ traits: LayerTraits) -> Self { var c = self; c.traits = traits; return c }
    public func withThreaded(_ threaded: Bool) -> Self { var c = self; c.preferThreaded = threaded; return c }

    public func withScrollImpulse(seq: UInt64, velocity: Vec2) -> Self {
        var c = self
        c.scrollImpulse = (seq, presentVector(velocity))
        return c
    }

    public func withResourceFence(_ fence: ResourceFence) -> Self {
        var c = self
        c.resourceFences.append(fence)
        return c
    }

    public func withResourceFences(_ fences: [ResourceFence]) -> Self {
        var c = self
        c.resourceFences = fences
        return c
    }

    public func withPinnedForComposition(_ pinned: Bool) -> Self {
        var c = self
        c.pinnedForComposition = pinned
        return c
    }

    public func sameBits(_ other: Self) -> Bool {
        func sameVector(_ a: Vec2, _ b: Vec2) -> Bool {
            a.x.bitPattern == b.x.bitPattern && a.y.bitPattern == b.y.bitPattern
        }
        func sameSpring(_ a: Spring?, _ b: Spring?) -> Bool {
            a?.duration.bitPattern == b?.duration.bitPattern && a?.bounce.bitPattern == b?.bounce.bitPattern
        }
        func sameScroll(_ a: ScrollConfig?, _ b: ScrollConfig?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            let x = a.populated, y = b.populated
            return x.minX.bitPattern == y.minX.bitPattern && x.maxX.bitPattern == y.maxX.bitPattern
                && x.minY.bitPattern == y.minY.bitPattern && x.maxY.bitPattern == y.maxY.bitPattern
                && sameVector(a.initialOffset, b.initialOffset) && a.decay.rate.bitPattern == b.decay.rate.bitPattern
                && a.resetOnSnapshot == b.resetOnSnapshot
        }
        return id == other.id && sameVector(translation, other.translation)
            && sameSpring(translationSpring, other.translationSpring)
            && opacity.bitPattern == other.opacity.bitPattern && sameSpring(opacitySpring, other.opacitySpring)
            && forceIsolated == other.forceIsolated && sameScroll(scroll, other.scroll)
            && scrollImpulse?.seq == other.scrollImpulse?.seq
            && sameVector(scrollImpulse?.velocity ?? .zero, other.scrollImpulse?.velocity ?? .zero)
            && traits == other.traits && resourceFences == other.resourceFences
            && pinnedForComposition == other.pinnedForComposition && preferThreaded == other.preferThreaded
    }
}

public struct RetainedTargetBinding: Sendable, Equatable {
    public var target: TargetId
    public var generation: TargetGeneration
    public var nodeId: NodeId
    public var localRect: PresentRect

    public init(target: TargetId, generation: TargetGeneration, nodeId: NodeId, localRect: PresentRect) {
        self.target = target
        self.generation = generation
        self.nodeId = nodeId
        self.localRect = localRect
    }
}

/// Paint and hit data live as copy-on-write arrays, shared across frame snapshots.
/// Each slot is relative to the base stream before retained content is spliced.
public struct RetainedLayerContent: Sendable {
    public var key: LayerContentKey
    public var layerId: RetainedLayerId
    public var rootNode: NodeId
    public var baseBounds: PresentRect
    public var baseClip: PresentRect
    public var baseScrollOffset: Vec2
    public var dpiScale: Float
    public var instances: [RenderInstance]
    public var marks: [UInt32]?
    public var zSlot: Int
    public var surfaceSlot: Int
    public var hitSlot: Int
    public var wheelSlot: Int
    public var helpSlot: Int
    public var dropSlot: Int
    public var overlaySlot: Int
    public var overlayOccluders: [PresentRect]
    public var occludersOverflowed: Bool
    public var targets: [RetainedTargetBinding]
    public var wheelTargets: [(NodeId, PresentRect)]
    public var helpTargets: [(NodeId, PresentRect, Int, Int?)]
    public var overlayLocalRects: [PresentRect]
    public var glyphPagesMask: UInt32
    public var paintedCoverage: PaintedCoverage
    public var virtualWindow: VirtualWindowCertificate?
    public var scrollChrome: ArmedScrollChrome?
    public var contentHash: UInt64

    public init(key: LayerContentKey, layerId: RetainedLayerId, rootNode: NodeId, baseBounds: PresentRect,
                baseClip: PresentRect, baseScrollOffset: Vec2 = .zero, dpiScale: Float = 1,
                instances: [RenderInstance], marks: [UInt32]? = nil, zSlot: Int = 0, surfaceSlot: Int = 0,
                hitSlot: Int = 0, wheelSlot: Int = 0, helpSlot: Int = 0, dropSlot: Int = 0, overlaySlot: Int = 0,
                overlayOccluders: [PresentRect] = [], occludersOverflowed: Bool = false,
                targets: [RetainedTargetBinding] = [], wheelTargets: [(NodeId, PresentRect)] = [],
                helpTargets: [(NodeId, PresentRect, Int, Int?)] = [],
                overlayLocalRects: [PresentRect] = [], glyphPagesMask: UInt32 = 0,
                paintedCoverage: PaintedCoverage, virtualWindow: VirtualWindowCertificate? = nil,
                scrollChrome: ArmedScrollChrome? = nil, contentHash: UInt64 = 0) {
        self.key = key
        self.layerId = layerId
        self.rootNode = rootNode
        self.baseBounds = baseBounds
        self.baseClip = baseClip
        self.baseScrollOffset = baseScrollOffset
        self.dpiScale = dpiScale
        self.instances = instances
        self.marks = marks
        self.zSlot = zSlot
        self.surfaceSlot = surfaceSlot
        self.hitSlot = hitSlot
        self.wheelSlot = wheelSlot
        self.helpSlot = helpSlot
        self.dropSlot = dropSlot
        self.overlaySlot = overlaySlot
        self.overlayOccluders = overlayOccluders
        self.occludersOverflowed = occludersOverflowed
        self.targets = targets
        self.wheelTargets = wheelTargets
        self.helpTargets = helpTargets
        self.overlayLocalRects = overlayLocalRects
        self.glyphPagesMask = glyphPagesMask
        self.paintedCoverage = paintedCoverage
        self.virtualWindow = virtualWindow
        self.scrollChrome = scrollChrome
        self.contentHash = contentHash
    }

    public func isOccludedAt(_ point: Vec2) -> Bool {
        occludersOverflowed || overlayOccluders.contains { $0.contains(point) }
    }

    public var approxHeapBytes: Int {
        instances.capacity * MemoryLayout<RenderInstance>.stride
        + (marks?.capacity ?? 0) * MemoryLayout<UInt32>.stride
        + overlayOccluders.capacity * MemoryLayout<PresentRect>.stride
        + targets.capacity * MemoryLayout<RetainedTargetBinding>.stride
        + wheelTargets.capacity * MemoryLayout<(NodeId, PresentRect)>.stride
        + helpTargets.capacity * MemoryLayout<(NodeId, PresentRect, Int, Int?)>.stride
        + overlayLocalRects.capacity * MemoryLayout<PresentRect>.stride
    }
}

/// Stable Fx hash over float bits and the complete byte stream. Rust slice
/// hashing prefixes the byte count separately from the instance count.
public func hashRetainedContent(dpiScale: Float, baseBounds: PresentRect, baseClip: PresentRect,
                                baseScrollOffset: Vec2, instances: [RenderInstance]) -> UInt64 {
    var hash: UInt64 = 0
    @inline(__always) func add(_ value: UInt64) {
        hash = ((hash << 5 | hash >> 59) ^ value) &* 0x517c_c1b7_2722_0a95
    }
    for v in [presentScale(dpiScale), baseBounds.x, baseBounds.y, baseBounds.w, baseBounds.h,
              baseClip.x, baseClip.y, baseClip.w, baseClip.h, baseScrollOffset.x, baseScrollOffset.y] {
        add(UInt64(v.bitPattern))
    }
    add(UInt64(instances.count))
    instances.withUnsafeBytes { bytes in
        add(UInt64(bytes.count))
        for byte in bytes { add(UInt64(byte)) }
    }
    return hash
}

public func glyphPagesMask(_ instances: some Sequence<RenderInstance>) -> UInt32 {
    var mask: UInt32 = 0
    for instance in instances where instance.primitiveKind == .glyph {
        let page = min(31, max(0, instance.params.z))
        mask |= 1 << UInt32(page)
    }
    return mask
}

public func instancesBytesEq(_ a: [RenderInstance], _ b: [RenderInstance]) -> Bool {
    guard a.count == b.count else { return false }
    return a.withUnsafeBytes { x in b.withUnsafeBytes { y in x.elementsEqual(y) } }
}
