import RuneMotion

public struct FallbackPose: Sendable, Equatable {
    public var translation: Vec2
    public var opacity: Float
    public var scrollDelta: Vec2
    public var forceIsolated: Bool
    /// True while the presenter, rather than the runtime, is advancing this layer.
    public var hasActiveMotion: Bool

    public init(translation: Vec2 = .zero, opacity: Float = 1, scrollDelta: Vec2 = .zero,
                forceIsolated: Bool = false, hasActiveMotion: Bool = false) {
        self.translation = translation
        self.opacity = opacity
        self.scrollDelta = scrollDelta
        self.forceIsolated = forceIsolated
        self.hasActiveMotion = hasActiveMotion
    }
}

/// Start positions in all paint and interaction streams for one candidate layer.
/// The capture is open until its subtree has finished painting.
public struct OpenRetainedCapture: Sendable {
    public var nodeIndex: Int
    public var rootNode: NodeId
    public var spec: RetainedLayerSpec
    public var layerDepth: Int
    public var instStart: Int
    public var surfaceStart: Int
    public var hitStart: Int
    public var wheelStart: Int
    public var helpStart: Int
    public var dropStart: Int
    public var overlayStart: Int
    public var shaderStart: Int
    public var maskStart: Int
    public var materialStart: Int
    public var baseBounds: PresentRect
    public var baseClip: PresentRect
    public var outerClipPx: SIMD4<Float>
    public var cullRectPx: SIMD4<Float>
    public var dpiScale: Float
    public var bakedScrollOffset: Vec2
    public var provenInterval: PopulatedRange
    public var scrollAxesMask: UInt8
    public var culledAny: Bool
    public var fixedViewportBox: Bool
    public var childrenActive: Bool
    public var cyclesActive: Bool
    public var budgetExceeded: Bool
    public var earlyTraits: LayerTraits
    public var hasPoseBlockingDescendants: Bool
    public var earlyFallback: FallbackReason?
    public var duplicateId: Bool

    public init(nodeIndex: Int, rootNode: NodeId, spec: RetainedLayerSpec, layerDepth: Int = 0,
                instStart: Int = 0, surfaceStart: Int = 0, hitStart: Int = 0, wheelStart: Int = 0,
                helpStart: Int = 0, dropStart: Int = 0, overlayStart: Int = 0, shaderStart: Int = 0,
                maskStart: Int = 0, materialStart: Int = 0, baseBounds: PresentRect, baseClip: PresentRect,
                outerClipPx: SIMD4<Float> = .zero, cullRectPx: SIMD4<Float> = .zero, dpiScale: Float = 1,
                bakedScrollOffset: Vec2 = .zero, provenInterval: PopulatedRange,
                scrollAxesMask: UInt8 = POSE_AXIS_X | POSE_AXIS_Y, culledAny: Bool = false,
                fixedViewportBox: Bool = false, childrenActive: Bool = false, cyclesActive: Bool = false,
                budgetExceeded: Bool = false, earlyTraits: LayerTraits = .supported2D,
                hasPoseBlockingDescendants: Bool = false, earlyFallback: FallbackReason? = nil,
                duplicateId: Bool = false) {
        self.nodeIndex = nodeIndex
        self.rootNode = rootNode
        self.spec = spec
        self.layerDepth = layerDepth
        self.instStart = instStart
        self.surfaceStart = surfaceStart
        self.hitStart = hitStart
        self.wheelStart = wheelStart
        self.helpStart = helpStart
        self.dropStart = dropStart
        self.overlayStart = overlayStart
        self.shaderStart = shaderStart
        self.maskStart = maskStart
        self.materialStart = materialStart
        self.baseBounds = baseBounds
        self.baseClip = baseClip
        self.outerClipPx = outerClipPx
        self.cullRectPx = cullRectPx
        self.dpiScale = dpiScale
        self.bakedScrollOffset = bakedScrollOffset
        self.provenInterval = provenInterval
        self.scrollAxesMask = scrollAxesMask
        self.culledAny = culledAny
        self.fixedViewportBox = fixedViewportBox
        self.childrenActive = childrenActive
        self.cyclesActive = cyclesActive
        self.budgetExceeded = budgetExceeded
        self.earlyTraits = earlyTraits
        self.hasPoseBlockingDescendants = hasPoseBlockingDescendants
        self.earlyFallback = earlyFallback
        self.duplicateId = duplicateId
    }

    public mutating func noteUnpaintedPx(_ rectPx: SIMD4<Float>) {
        guard spec.scroll != nil, rectPx.z > rectPx.x, rectPx.w > rectPx.y,
              (0..<4).allSatisfy({ rectPx[$0].isFinite }) else { return }
        let base = SIMD4(baseBounds.x, baseBounds.y, baseBounds.x, baseBounds.y)
        let offset = SIMD4(bakedScrollOffset.x, bakedScrollOffset.y, bakedScrollOffset.x, bakedScrollOffset.y)
        noteUnpaintedLocal(rectPx / presentScale(dpiScale) - base + offset)
    }

    /// Trim the proven interval only where the omitted paint intersects the
    /// other scrolling axis. Any hole in the current viewport invalidates it.
    public mutating func noteUnpaintedLocal(_ local: SIMD4<Float>) {
        guard spec.scroll != nil, local.z > local.x, local.w > local.y,
              (0..<4).allSatisfy({ local[$0].isFinite }) else { return }
        let x = scrollAxesMask & POSE_AXIS_X != 0, y = scrollAxesMask & POSE_AXIS_Y != 0
        let left = bakedScrollOffset.x, top = bakedScrollOffset.y
        let right = left + max(0, baseBounds.w), bottom = top + max(0, baseBounds.h)
        let xLo = x ? min(provenInterval.minX, left) : left
        let xHi = x ? max(provenInterval.maxX, right) : right
        let yLo = y ? min(provenInterval.minY, top) : top
        let yHi = y ? max(provenInterval.maxY, bottom) : bottom

        func trim(_ a: Float, _ b: Float, _ start: Float, _ end: Float, lo: inout Float, hi: inout Float) {
            if (a <= start && b >= end) || (a >= start && b <= end) {
                hi = lo
            } else if a >= start && a < hi {
                hi = max(a, lo)
            } else if a < start && b <= end && b > lo {
                lo = min(b, hi)
            }
        }
        if y && local.z > xLo && local.x < xHi {
            culledAny = true
            trim(local.y, local.w, top, bottom, lo: &provenInterval.minY, hi: &provenInterval.maxY)
        }
        if x && local.w > yLo && local.y < yHi {
            culledAny = true
            trim(local.x, local.z, left, right, lo: &provenInterval.minX, hi: &provenInterval.maxX)
        }
    }
}

public enum CapturedLayer: Sendable {
    case eligible(spec: RetainedLayerSpec, content: RetainedLayerContent)
    case fallback(id: RetainedLayerId, traits: LayerTraits, reason: FallbackReason,
                  pose: FallbackPose, duplicateId: Bool)
}
