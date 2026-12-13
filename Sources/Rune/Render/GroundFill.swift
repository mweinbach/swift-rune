/// The first instance can sometimes be satisfied entirely by the attachment's
/// clear. Keep the prepared size and transfer with the color for later passes.
public struct GroundFill: Equatable, Sendable {
    public var fill: SIMD4<Float>
    public var viewport: SIMD2<UInt32>
    public var srgbBlend: Bool

    public init(fill: SIMD4<Float>, viewport: SIMD2<UInt32>, srgbBlend: Bool) {
        self.fill = fill
        self.viewport = viewport
        self.srgbBlend = srgbBlend
    }
}

public struct PassTarget: Equatable, Sendable {
    public var rendererFormat, passFormat, texFormat: GpuTextureFormat
    public var viewport, texSize: SIMD2<UInt32>
    /// Single-sampled 2D texture with exactly one mip level.
    public var plainTex: Bool

    public init(rendererFormat: GpuTextureFormat, passFormat: GpuTextureFormat, texFormat: GpuTextureFormat,
                viewport: SIMD2<UInt32>, texSize: SIMD2<UInt32>, plainTex: Bool) {
        self.rendererFormat = rendererFormat
        self.passFormat = passFormat
        self.texFormat = texFormat
        self.viewport = viewport
        self.texSize = texSize
        self.plainTex = plainTex
    }
}

public func formatMatchesBlend(_ format: GpuTextureFormat, srgbBlend: Bool) -> Bool {
    switch format {
    case .bgra8Unorm, .rgba8Unorm: srgbBlend
    case .bgra8UnormSrgb, .rgba8UnormSrgb, .rgba16Float, .rgb10a2Unorm: !srgbBlend
    default: false
    }
}

/// Verify the shader's exact coverage at the extreme pixel centers. Testing
/// bounds alone would miss rounding of the half sizes and centers in Float.
public func groundOf(_ first: RenderInstance?, viewport: SIMD2<UInt32>, srgbBlend: Bool) -> GroundFill? {
    guard viewport.x > 0, viewport.y > 0,
          let i = first, i.params.y == KIND_RECT, i.params.x == 0,
          i.params.z >= 0, i.params.z <= 0.5, i.radii == .zero, i.uv == .zero, i.fade == .zero,
          i.fill.w == 1, i.fill.x.isFinite, i.fill.y.isFinite, i.fill.z.isFinite else { return nil }
    for lane in 0..<2 {
        let extent = Float(viewport[lane])
        let origin = i.rect[lane], size = i.rect[lane + 2]
        guard abs(origin) <= 1_000_000, size > 0, size <= 2_000_000, origin <= 0, origin + size >= extent,
              i.clip[lane].isFinite, i.clip[lane] <= 0,
              i.clip[lane + 2].isFinite, i.clip[lane + 2] >= extent else { return nil }
        let half = size * 0.5
        let center = origin + half
        guard abs(0.5 - center) - half <= -0.5,
              abs(extent - 0.5 - center) - half <= -0.5 else { return nil }
    }
    return GroundFill(fill: i.fill, viewport: viewport, srgbBlend: srgbBlend)
}

/// Clear colors in the graphics API have double precision. Preserve signed
/// zero and reject close colors which happen to round to the same Float.
public func clearMatchesGround(_ clear: SIMD4<Double>, ground: SIMD4<Float>) -> Bool {
    for lane in 0..<4 {
        guard clear[lane].isFinite, clear[lane].bitPattern == Double(ground[lane]).bitPattern else { return false }
    }
    return true
}

/// A nil clear color loads previous contents. Keep original instance indices
/// for all following image runs, retained ranges and compact glyph batches.
public func clearedGroundRange(
    _ ground: GroundFill?, srgbBlend: Bool, target: PassTarget, hasActiveSurfaces: Bool,
    vertexEntryIsVS: Bool, clear: SIMD4<Double>?, range: Range<Int>
) -> Range<Int> {
    guard !hasActiveSurfaces, vertexEntryIsVS, range.lowerBound == 0, !range.isEmpty,
          let clear, let ground, target.plainTex, target.viewport.x > 0, target.viewport.y > 0,
          target.viewport == ground.viewport, target.texSize == target.viewport,
          target.passFormat == target.rendererFormat, target.texFormat == target.passFormat,
          ground.srgbBlend == srgbBlend, formatMatchesBlend(target.passFormat, srgbBlend: srgbBlend),
          clearMatchesGround(clear, ground: ground.fill) else { return range }
    return 1..<range.upperBound
}

#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal

extension RenderFrameEngine {
    func clearedRange(_ range: Range<Int>, frame: RenderFrame, target: MTLTexture,
                      clear: SIMD4<Float>) -> Range<Int> {
        guard range.lowerBound == 0, !range.isEmpty, springBindings == nil,
              let width = UInt32(exactly: frame.width), let height = UInt32(exactly: frame.height),
              target.width == frame.width, target.height == frame.height,
              target.pixelFormat == (hasExplicitFormat ? currentFormat : (frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb)),
              // A texture view can reinterpret linear and sRGB storage.
              target.parentTexture == nil, target.textureType == .type2D,
              target.sampleCount == 1, target.mipmapLevelCount == 1 else { return range }
        let format: GpuTextureFormat
        switch target.pixelFormat {
        case .bgra8Unorm: format = .bgra8Unorm
        case .rgba8Unorm: format = .rgba8Unorm
        case .bgra8Unorm_srgb: format = .bgra8UnormSrgb
        case .rgba8Unorm_srgb: format = .rgba8UnormSrgb
        case .rgb10a2Unorm: format = .rgb10a2Unorm
        case .rgba16Float: format = .rgba16Float
        case _ where target.pixelFormat.compactWideColor != nil: format = .rgba16Float
        default: return range
        }
        let viewport = SIMD2(width, height)
        guard let ground = groundOf(frame.instances.first, viewport: viewport, srgbBlend: frame.srgbBlend),
              ShaderSourceRegistry.shared.override(named: "shader") == nil else { return range }
        let pass = PassTarget(rendererFormat: format, passFormat: format, texFormat: format,
                              viewport: viewport, texSize: viewport, plainTex: true)
        return clearedGroundRange(ground, srgbBlend: frame.srgbBlend, target: pass,
                                  hasActiveSurfaces: !frame.surfaces.isEmpty, vertexEntryIsVS: true,
                                  clear: SIMD4<Double>(clear), range: range)
    }
}
#endif
