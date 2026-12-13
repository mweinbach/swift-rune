// crates/rune/src/render/facade/mod.rs and facade/damage_pose.rs

/// State belonging to the explicit prepare/draw API. Rendering a Swift runtime
/// still uses its own complete RenderFrame and its own authored blend settings.
final class RendererPreparation {
    var format = OFFSCREEN_FORMAT
    var srgbBlend = true
    var fadeStops = SIMD2<Float>.zero
    var frame: RenderFrame?
    var images: UploadedImages?
    // A bare display list addresses the caller-managed image pages currently
    // bound to this renderer. A complete RenderFrame owns its atlas instead.
    var usesCurrentImages = false
    var surfaces: [SurfaceDraw] = []
    var elementShaders: [ElementShaderDraw] = []
    var filters = FrameFilters()
    var prewarmEffects: PrewarmEffects = .none
    #if canImport(Dispatch) && !os(WASI)
    let effectWarmTiming = EffectWarmTiming()
    #endif
}

public func defaultSrgbBlend(_ format: GpuTextureFormat) -> Bool {
    format == .bgra8Unorm || format == .rgba8Unorm
}

extension OffscreenGPURenderer {
    public convenience init(format: GpuTextureFormat, reportAdapter: Bool = false) throws {
        try self.init(reportAdapter: reportAdapter)
        try setFormat(format)
    }

    public var format: GpuTextureFormat { preparation.format }
    public var srgbBlend: Bool { preparation.srgbBlend }
    public var fadeStops: SIMD2<Float> { preparation.fadeStops }

    public func setSrgbBlend(_ enabled: Bool) {
        preparation.srgbBlend = enabled
        preparation.frame?.srgbBlend = enabled
    }

    public func setFadeStops(_ stops: SIMD2<Float>) {
        preparation.fadeStops = stops
        preparation.frame?.fadeStops = stops
    }

    /// Register another color attachment format without changing the default
    /// blend space. GL programs are shared by all renderable color formats.
    public func addFormat(_ format: GpuTextureFormat) throws {
        try GpuCapturePlan.validate(format, encode: .native)
        #if canImport(Metal)
        metal.addFormat(try GpuFrameTexture.metalFormat(format))
        #endif
    }

    public func setFormat(_ format: GpuTextureFormat) throws {
        guard format != preparation.format else { return }
        try addFormat(format)
        #if canImport(Metal)
        metal.setFormat(try GpuFrameTexture.metalFormat(format))
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        gl.disarmPose()
        gl.forgetFrameDamage()
        #endif
        preparation.format = format
        setSrgbBlend(defaultSrgbBlend(format))
    }

    public func prepareSurfaces(_ surfaces: [SurfaceDraw]) {
        preparation.surfaces = surfaces
        preparation.frame?.surfaces = surfaces
    }

    public func setElementShaders(_ draws: [ElementShaderDraw]) {
        preparation.elementShaders = draws
        preparation.frame?.elementShaders = draws
    }

    public func setLayerMasks(_ draws: [LayerMaskDraw]) {
        preparation.filters.layerMasks = draws
        preparation.frame?.filters.layerMasks = draws
    }

    public func setLayerMotionBlurs(_ draws: [LayerMotionBlurDraw]) {
        preparation.filters.layerMotionBlurs = draws
        preparation.frame?.filters.layerMotionBlurs = draws
    }

    public func setLayerScrollFadeBlurs(_ draws: [LayerScrollFadeBlurDraw]) {
        preparation.filters.layerScrollFadeBlurs = draws
        preparation.frame?.filters.layerScrollFadeBlurs = draws
    }

    public func setLayerDropShadows(_ draws: [LayerDropShadowDraw]) {
        preparation.filters.layerDropShadows = draws
        preparation.frame?.filters.layerDropShadows = draws
    }

    public func setBackdropFilters(_ draws: [BackdropFilterDraw]) {
        preparation.filters.backdropFilters = draws
        preparation.frame?.filters.backdropFilters = draws
    }

    /// Keep an authored frame with its complete geometry, effects and atlas
    /// receipts. Native surface imports and uploads occur during encoding.
    public func prepare(_ frame: RenderFrame, images: UploadedImages? = nil) {
        preparation.frame = frame
        preparation.images = images
        preparation.usesCurrentImages = false
        preparation.fadeStops = frame.fadeStops
        preparation.srgbBlend = frame.srgbBlend
        preparation.surfaces = frame.surfaces
        preparation.elementShaders = frame.elementShaders
        preparation.filters = frame.filters
    }

    public func prepareScaled(_ paint: ScaledPaint, images: UploadedImages? = nil) {
        prepare(paint.frame, images: images)
    }

    /// Preserve list boundaries, including empty lists, as absolute ranges.
    /// The caller may submit them separately, in any order, to the same target.
    @discardableResult
    public func prepareLists(
        _ lists: [[RenderInstance]], viewport: (width: Int, height: Int),
        atlas: GlyphAtlas? = nil, images: UploadedImages? = nil
    ) throws -> [Range<UInt32>] {
        var ranges: [Range<UInt32>] = []
        ranges.reserveCapacity(lists.count)
        var end: UInt32 = 0
        for list in lists {
            guard let length = UInt32(exactly: list.count), length <= UInt32.max - end else {
                throw OffscreenRenderError.capture("Too many render instances")
            }
            ranges.append(end..<(end + length))
            end += length
        }
        try prepare(lists.count == 1 ? lists[0] : Array(lists.joined()), viewport: viewport,
                    atlas: atlas, images: images)
        return ranges
    }

    public func prepare(
        _ instances: [RenderInstance], viewport: (width: Int, height: Int),
        atlas: GlyphAtlas? = nil, images: UploadedImages? = nil
    ) throws {
        guard viewport.width > 0, viewport.height > 0,
              UInt32(exactly: instances.count) != nil else {
            throw OffscreenRenderError.capture("Invalid renderer viewport or instance list")
        }
        var frame = RenderFrame(width: viewport.width, height: viewport.height, srgbBlend: srgbBlend,
                                instances: instances, surfaces: preparation.surfaces, fadeStops: fadeStops)
        frame.elementShaders = preparation.elementShaders
        frame.filters = preparation.filters
        if let atlas {
            let pages = atlas.framePages()
            frame.glyphs = pages.bases[0]
            if pages.bases.count > 1 { frame.glyphPages = pages.bases }
            frame.glyphGeneration = pages.generation
            if atlas.hasOutlineRecords {
                frame.outlines = atlas.withOutlineStore { $0.snapshot(requestsLCD: false) }
            }
            frame.publishGlyphReceipts(pages, atlas: atlas)
        }
        prepare(frame, images: images)
        preparation.usesCurrentImages = images == nil
    }

    public func effectSites() -> [EffectSlot] {
        guard let frame = preparation.frame else { return [] }
        return effectSlotsIn(frame.instances, marks: frame.marks)
    }

    /// Release references to the prepared scene and any native imports. The
    /// renderer and its compiled pipelines remain available for later work.
    public func clearPreparedFrame() {
        preparation.frame = nil
        preparation.images = nil
        preparation.usesCurrentImages = false
        preparation.surfaces.removeAll()
        preparation.elementShaders.removeAll()
        preparation.filters = FrameFilters()
    }
}

extension OffscreenGPURenderer {
    /// Import into the submission that will consume the texture. Import and
    /// usage must occur on the same rendering device before submission.
    public func surfaceTexture(for surface: NativeSurface,
                               in commands: GpuFrameCommands) throws -> ImportedSurface? {
        guard commands.device.renderer === self else {
            throw OffscreenRenderError.capture("Surface import belongs to another GPU renderer")
        }
        return try commands.surfaceTexture(for: surface)
    }
}
