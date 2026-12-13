import RuneMotion

public enum ClipProvenance: Sendable, Equatable {
    case provenFixedRect, ambiguousOuterClip
}

/// What was actually painted, including any overscan. A scrollable extent alone is insufficient.
public struct PaintedCoverage: Sendable, Equatable {
    public var paintedInterval: PopulatedRange
    public var paintedBounds: PresentRect
    public var culledAny: Bool
    public var enclosingLayerDepth: Int
    public var hasInnerLayersOrEffects: Bool
    public var hasPoseBlockingDescendants: Bool
    public var clipProvenance: ClipProvenance
    public var scrollAxesMask: UInt8
    public var fixedViewportBox: Bool
    public var thresholdBounds: ScrollThresholdBounds

    public init(paintedInterval: PopulatedRange, paintedBounds: PresentRect, culledAny: Bool = false,
                enclosingLayerDepth: Int = 0, hasInnerLayersOrEffects: Bool = false,
                hasPoseBlockingDescendants: Bool = false, clipProvenance: ClipProvenance = .provenFixedRect,
                scrollAxesMask: UInt8 = POSE_AXIS_X | POSE_AXIS_Y, fixedViewportBox: Bool = false,
                thresholdBounds: ScrollThresholdBounds = .unconstrained) {
        self.paintedInterval = paintedInterval
        self.paintedBounds = paintedBounds
        self.culledAny = culledAny
        self.enclosingLayerDepth = enclosingLayerDepth
        self.hasInnerLayersOrEffects = hasInnerLayersOrEffects
        self.hasPoseBlockingDescendants = hasPoseBlockingDescendants
        self.clipProvenance = clipProvenance
        self.scrollAxesMask = scrollAxesMask
        self.fixedViewportBox = fixedViewportBox
        self.thresholdBounds = thresholdBounds
    }

    public static func proven(paintedInterval: PopulatedRange, paintedBounds: PresentRect,
                              culledAny: Bool = false, enclosingLayerDepth: Int = 0,
                              hasInnerLayersOrEffects: Bool = false) -> Self {
        let x = paintedInterval.maxX > paintedInterval.minX
        let y = paintedInterval.maxY > paintedInterval.minY
        let mask = x == y ? (POSE_AXIS_X | POSE_AXIS_Y) : (x ? POSE_AXIS_X : POSE_AXIS_Y)
        return Self(paintedInterval: paintedInterval, paintedBounds: paintedBounds,
                    culledAny: culledAny, enclosingLayerDepth: enclosingLayerDepth,
                    hasInnerLayersOrEffects: hasInnerLayersOrEffects, scrollAxesMask: mask)
    }

    public func withScrollAxes(scrollsX: Bool, scrollsY: Bool) -> Self {
        var copy = self
        copy.scrollAxesMask = (scrollsX ? POSE_AXIS_X : 0) | (scrollsY ? POSE_AXIS_Y : 0)
        return copy
    }

    public func withThresholdBounds(_ bounds: ScrollThresholdBounds) -> Self {
        var copy = self
        copy.thresholdBounds = bounds
        return copy
    }

    public func withFixedViewportBox(_ fixed: Bool) -> Self {
        var copy = self
        copy.fixedViewportBox = fixed
        return copy
    }

    public var scrollsX: Bool { scrollAxesMask & POSE_AXIS_X != 0 }
    public var scrollsY: Bool { scrollAxesMask & POSE_AXIS_Y != 0 }

    public func validateDirectPose(instanceCount: Int) throws(PoseRejectReason) {
        guard instanceCount > 0 else { throw .emptyOrClippedOut }
        guard instanceCount <= POSE_MAX_RETAINED_INSTANCES else { throw .resourceBudgetExceeded }
        guard enclosingLayerDepth == 0 else { throw .enclosingLayer }
        guard !hasInnerLayersOrEffects else { throw .innerLayersOrEffects }
        guard !hasPoseBlockingDescendants else { throw .unsupportedSubtree }
        guard clipProvenance == .provenFixedRect else { throw .ambiguousOuterClip }
    }

    public func coversScrollOffset(_ offset: Vec2, viewport: Vec2) -> Bool {
        guard offset.x.isFinite, offset.y.isFinite, viewport.x.isFinite, viewport.y.isFinite,
              !paintedBounds.isEmpty else { return false }
        let p = paintedInterval
        let x = p.maxX > p.minX, y = p.maxY > p.minY
        let width = scrollsX && (x || culledAny || !y) ? max(0, viewport.x) : 0
        let height = scrollsY && (y || culledAny || !x) ? max(0, viewport.y) : 0
        return offset.x >= p.minX - 1e-3 && offset.x + width <= p.maxX + 1e-3
            && offset.y >= p.minY - 1e-3 && offset.y + height <= p.maxY + 1e-3
    }
}

public func sliceHasLayersOrEffects(_ instances: some Sequence<RenderInstance>) -> Bool {
    instances.contains {
        switch $0.primitiveKind {
        case .layer, .layerEnd, .effect, .backdropBlur: true
        default: false
        }
    }
}

public struct ArmedPoseLayer: Sendable, Equatable {
    public var layerId: RetainedLayerId
    public var layerGeneration: TargetGeneration
    public var rootNode: NodeId
    public var contentKey: LayerContentKey
    public var sceneGen: SceneGeneration
    public var surfaceGen: SurfaceGeneration
    public var deviceGen: DeviceGeneration
    public var viewport: PresentRect
    public var dpiScale: Float
    public var baseBounds: PresentRect
    public var prefixEnd: UInt32
    public var retainedLen: UInt32
    public var totalInstances: UInt32
    public var baseScrollOffset: Vec2
    public var paintedCoverage: PaintedCoverage
    public var virtualWindow: VirtualWindowCertificate?
    public var scrollChrome: ArmedScrollChrome?
    public var atlasEpoch: UInt64
    public var bindingEpoch: UInt64
    public var lastFrameId: FrameId
    public var lastScrollOffset: Vec2
    public var lastTranslation: Vec2

    public init(layerId: RetainedLayerId, layerGeneration: TargetGeneration, rootNode: NodeId,
                contentKey: LayerContentKey, sceneGen: SceneGeneration, surfaceGen: SurfaceGeneration,
                deviceGen: DeviceGeneration, viewport: PresentRect, dpiScale: Float, baseBounds: PresentRect,
                prefixEnd: UInt32, retainedLen: UInt32, totalInstances: UInt32, baseScrollOffset: Vec2,
                paintedCoverage: PaintedCoverage, virtualWindow: VirtualWindowCertificate? = nil,
                scrollChrome: ArmedScrollChrome? = nil, atlasEpoch: UInt64, bindingEpoch: UInt64,
                lastFrameId: FrameId = 0, lastScrollOffset: Vec2 = .zero, lastTranslation: Vec2 = .zero) {
        self.layerId = layerId
        self.layerGeneration = layerGeneration
        self.rootNode = rootNode
        self.contentKey = contentKey
        self.sceneGen = sceneGen
        self.surfaceGen = surfaceGen
        self.deviceGen = deviceGen
        self.viewport = viewport
        self.dpiScale = dpiScale
        self.baseBounds = baseBounds
        self.prefixEnd = prefixEnd
        self.retainedLen = retainedLen
        self.totalInstances = totalInstances
        self.baseScrollOffset = baseScrollOffset
        self.paintedCoverage = paintedCoverage
        self.virtualWindow = virtualWindow
        self.scrollChrome = scrollChrome
        self.atlasEpoch = atlasEpoch
        self.bindingEpoch = bindingEpoch
        self.lastFrameId = lastFrameId
        self.lastScrollOffset = lastScrollOffset
        self.lastTranslation = lastTranslation
    }
}

public struct PoseFrameInput: Sendable, Equatable {
    public var frameId: FrameId
    public var sceneGen: SceneGeneration
    public var surfaceGen: SurfaceGeneration
    public var deviceGen: DeviceGeneration
    public var viewport: PresentRect
    public var dpiScale: Float
    public var targetSizePx: SIMD2<UInt32>
    public var atlasEpoch: UInt64
    public var bindingEpoch: UInt64
    public var sample: LayerSample

    public init(frameId: FrameId, sceneGen: SceneGeneration, surfaceGen: SurfaceGeneration,
                deviceGen: DeviceGeneration, viewport: PresentRect, dpiScale: Float, targetSizePx: SIMD2<UInt32>,
                atlasEpoch: UInt64, bindingEpoch: UInt64, sample: LayerSample) {
        self.frameId = frameId
        self.sceneGen = sceneGen
        self.surfaceGen = surfaceGen
        self.deviceGen = deviceGen
        self.viewport = viewport
        self.dpiScale = dpiScale
        self.targetSizePx = targetSizePx
        self.atlasEpoch = atlasEpoch
        self.bindingEpoch = bindingEpoch
        self.sample = sample
    }
}
