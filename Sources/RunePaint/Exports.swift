// Keep type identity across the standalone import and existing Rune clients.
@_exported import Rune

/// Upstream's shared paint stream. The native projection extension remains
/// available separately as RenderGlobals.
public typealias Instance = Rune.RenderInstance
public typealias Kind = Rune.RenderPrimitiveKind
public typealias Globals = Rune.PaintGlobals
public typealias LayerTransform = Rune.RenderLayerTransform
public typealias OpacityFields = Rune.InstanceOpacityFields
public typealias Points = Rune.InstancePoints

/// Preserve Blend for animation retargeting in existing Swift clients.
public typealias PaintBlend = Rune.RenderBlend

public let INSTANCE_WORDS = MemoryLayout<Instance>.size / MemoryLayout<UInt32>.size
public let LAYER_AFFINE_PARAM = layerAffineParam
public let LAYER_PERSPECTIVE_PARAM = layerPerspectiveParam
public let PERSPECTIVE_W_EPS = perspectiveWEpsilon
public let MAX_LAYER_BLUR_SIGMA = maxLayerBlurSigma

public func turnedBounds(_ edges: SIMD4<Float>, angle: Float, pivot: SIMD2<Float>) -> SIMD4<Float> {
    Instance.turnedBounds(edges, angle: angle, pivot: pivot)
}
