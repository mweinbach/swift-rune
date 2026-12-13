// Keep type identity across the standalone import and existing Rune clients.
@_exported import Rune
@_exported import RunePaint

/// The same device-backed renderer used by Rune's headless compositor.
/// Existing clients importing Rune retain all of their original type names.
public typealias Renderer = Rune.OffscreenGPURenderer
public typealias RendererCore = Rune.OffscreenGPURenderer
public typealias Atlas = Rune.GlyphAtlas
// Prefer the public wire-format enum over RuneRef's package-only matrix.
public typealias LayerTransform = RunePaint.LayerTransform

/// The packed layer tags and limits are shared with the renderer that
/// consumes this stream. Keep standalone applications on the same ABI.
public let LAYER_MASK_PARAM = layerMaskParam
public let LAYER_MOTION_BLUR_PARAM = layerMotionBlurParam
public let LAYER_SCROLL_FADE_BLUR_PARAM = layerScrollFadeBlurParam
public let MAX_MASK_STOPS = LayerMaskDraw.maxStops
public let MAX_MOTION_BLUR_RADIUS = LayerMotionBlurDraw.maxMotionBlurRadius
public let MIN_SCROLL_FADE_BLUR_PX = ScrollFadeBlurEdge.minimumSigma
public let MAX_CACHE_DIM = UInt32(LayerPoolLimits.maxDimension)
public let BACKDROP_FILTER_PARAM = backdropFilterParam
public let BACKDROP_IDLE_FRAMES = BackdropRetention.idleFrames
public typealias CopyRect = BackdropBlurSchedule.CopyRect

public func clampCopyRect(_ rect: SIMD4<Float>, origin: SIMD2<Float>, srcSize: SIMD2<UInt32>,
                          bdOrigin: SIMD2<UInt32>, bdSize: SIMD2<UInt32>) -> CopyRect? {
    BackdropBlurSchedule.clampCopyRect(rect, origin: origin, source: srcSize,
                                      copyOrigin: bdOrigin, copySize: bdSize)
}

public let MAX_RECTS = FrameDamage.maxRects
public let ELEMENT_SHADER_PRELUDE_WGSL = elementShaderPreludeWGSL
public let LAYER_SHADER_PARAM = layerShaderParam
public let MAX_SHADER_UNIFORM_FLOATS = maxShaderUniformFloats
public let MAX_SHADER_UNIFORM_BYTES = maxShaderUniformBytes

/// GPU input attributes use the offsets of the frozen compact glyph record.
/// This layout descriptor is also available to non-Metal shader clients.
public let COMPACT_GLYPH_VERTEX_ATTRS: [MetalVertexLayout.Attribute] = [
    .init(format: .float32x4, offset: UInt64(MemoryLayout<CompactGlyphInstance>.offset(of: \.x)!), location: 0),
    .init(format: .uint16x2, offset: UInt64(MemoryLayout<CompactGlyphInstance>.offset(of: \.uvOrigin)!), location: 1),
    .init(format: .uint32, offset: UInt64(MemoryLayout<CompactGlyphInstance>.offset(of: \.styleIndex)!), location: 2),
]

public func compactGlyphVertexLayout() -> MetalVertexLayout.Buffer {
    .init(stride: UInt64(COMPACT_GLYPH_BYTES), step: .instance, attributes: COMPACT_GLYPH_VERTEX_ATTRS)
}
