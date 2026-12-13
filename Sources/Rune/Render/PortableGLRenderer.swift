#if canImport(CRuneGL)
import CRuneGL
import Foundation
import RuneRef
#if os(Windows)
import CRuneWin32
#endif

private protocol GLAtlasPage {
    var width: Int { get }
    var height: Int { get }
    var texels: [UInt8] { get }
    var texelCount: Int { get }
}
extension RGBA8Atlas: GLAtlasPage {}
extension R8Atlas: GLAtlasPage {}

private struct GLPageMeta {
    var width: Int
    var height: Int
    var empty: Bool
    var revision: UInt64?
}

private struct GLPage0Meta {
    var width: Int
    var height: Int
    var revision: UInt64?
    var srgb: Bool
}

/// Retains lightweight metadata for revision-tracked pages so producer atlases keep
/// unique Swift CoW ownership and edit in-place. Retains `[Page]` byte snapshots only
/// for untracked/legacy callers without revisions.
private struct GLResidentPages<Page: GLAtlasPage> {
    var pages: [Page]?
    var meta: [GLPageMeta] = []
    var srgb: Bool?
}

/// Renders Rune primitives into the bound framebuffer of a host-owned GL context.
/// Construct, draw and close on the context's thread while that context is current.
internal final class PortableGLRenderer {
    private(set) var retainCPUForHandover = false

    func setRetainCPUForHandover(_ enabled: Bool) {
        retainCPUForHandover = enabled
    }

    struct RenderError: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    let adapter: DisplayGpuAdapter
    let adapterLimits: GpuDeviceLimits
    let gpuLimits: GpuDeviceLimits
    let shaderSource: (String) throws -> String
    private(set) var handle: OpaquePointer?
    let resolver: RuneGLResolve
    #if canImport(CRuneOffscreenGL)
    var subtreeReadbacks: GLSubtreeReadbackQueue?
    #endif

    var scaledRenderer: PortableGLRenderer?
    var scaledCrop: GLScaledBackdropCrop?
    func newSubtreeRenderer() throws -> PortableGLRenderer {
        try PortableGLRenderer(resolve: resolver, isGLES: adapter.backend == .openGLES,
                               bundledShaderAssets: usesBundledShaders, shaderSource: shaderSource, registerUploader: false)
    }
    let compositorDeviceKey = DeviceKey.next()
    let gpuTracker = GpuDeviceTracker()
    let gpuPose = PoseGpuState()
    private var preparingPose = false
    private let uploadMemory = InstanceUploadMemory()
    var uploadGaugeBytes: Int { uploadMemory.bytes }

    private func syncUploadGauge() {
        var bytes = instanceBaseline?.retainedBytes ?? 0
        bytes += instanceBatches.heapBytes
        bytes += DamageMemory.bytes(imagePromotions.spans) + DamageMemory.bytes(imagePromotions.copies)
        uploadMemory.set(bytes)
    }

    private var instanceBaseline: InstanceUploadBaseline?
    private var instanceStats = InstanceUploadStats()
    private var frameDamage = HardwareFrameDamage()
    private var targetAge = RetainedDamageState.cold
    private var expiresOnTrim = false
    var layersCpuGaugeBytes: Int { layerCache.cpuGaugeBytes }
    // GL writes directly into orphaned native buffers. There is no staging
    // ring with its own host-side vectors in the portable backend.
    var stagingCpuGaugeBytes: Int { 0 }
    var frameGpuTelemetry: WindowGpuTelemetry?
    var gpuFrameTimer: GLFrameTimer?
    var gpuTimerUnsupported = false
    let extraFrameDraws = FrameDrawCounters()
    // nil outside a compositor callback. Only the first opt-in UI draw can
    // rely on the retained root, and effect stability is asserted per frame.
    var compositorAllowsDamage: Bool?
    var compositorEffectsUnchanged = false
    var compositorEffectPass = false

    private func resetManagedDamage() {
        frameDamage.reset()
        replayGate.reset()
    }

    func invalidateCompositorDamage() { resetManagedDamage() }
    private(set) var lastDamageRestore: DamageRestorePath?
    var lastScrollBlit: ScrollBlit? {
        var copy = RuneGLScrollBlit()
        guard let handle, rune_gl_last_scroll_blit(handle, &copy) != 0 else { return nil }
        return ScrollBlit(srcX: copy.src_x, srcY: copy.src_y, dstX: copy.dst_x, dstY: copy.dst_y,
                          width: copy.width, height: copy.height)
    }
    private var instanceBatches = InstanceBatchTables(glBindings: true)
    let compactGlyphs = CompactGlyphGL()
    private var imagePromotions = ImagePromotionScratch()
    private var promotedBaseline = false
    var promoteUnitImages = true
    private(set) var promotedUploadItems = 0
    var culledInstanceCount: Int { usesBundledShaders ? instanceBaseline?.occlusion.culledCount ?? 0 : 0 }

    public func uploadFastPathSnapshot() -> UploadFastPathSnapshot? {
        instanceStats.snapshot(device: compositorDeviceKey.rawValue)
    }

    func lastInstances() -> [RenderInstance]? { instanceBaseline?.shadow }
    func heldInstances(paint: UInt64, length: Int) -> [RenderInstance]? {
        instanceBaseline?.heldInstances(paint: paint, length: length)
    }

    func setStrictUploadPrefixCheck(_ strict: Bool) { instanceStats.strictCheck = strict }
    func resetUploadPrefixStats() { instanceStats.reset() }
    func takeUploadPrefixStats() -> UploadFastPathSnapshot {
        defer { resetUploadPrefixStats() }
        return instanceStats.snapshot(device: compositorDeviceKey.rawValue)
    }
    var previousCompositorTime: Double?
    private var nativeSurfaces: PortableGLSurfaces?
    #if DEBUG
    var byteSurfacePool: ByteSurfacePool<UInt64>? { nativeSurfaces?.bytePool }
    #endif

    func trimUnusedSurfaces() {
        nativeSurfaces?.trimUnused()
        #if !canImport(Metal)
        compositorImporter?.trimUnused()
        #endif
    }

    func firstChangedSurfaceBefore() -> Int? {
        nativeSurfaces?.changedBeforeInstances.min().map { Int(clamping: $0) }
    }

    func planSurfaceDamage(_ instances: [RenderInstance], size: (UInt32, UInt32)) -> SurfaceDamagePlan {
        guard let source = nativeSurfaces else { return .unchanged }
        return PreparedSurfaceDamage.prepare(instances: instances, size: size,
                                             before: source.surfaceDamage.beforeInstances, source: source).plan
    }

    #if !canImport(Metal)
    var compositorImporter: SurfaceImporter?
    #endif
    /// Per-window DirectComposition underlays, set only for the current draw.
    var punchedSurfaces: Set<UInt> = []
    var supportsSurfacePunch: Bool { usesBundledShaders }
    private var frameProgramReady = false
    // The reference shader samples sRGB storage in linear mode. Keep the
    // physical transfer format in the page receipts even when both renderers
    // are alternating between snapshots of the same atlas.
    private var plainImagePages: Bool { rune_gl_frame_plain_images(handle) != 0 }
    private var maskPrograms: [Bool: Bool] = [:]
    private var grayscaleOutlinesReady: Bool?
    private var lcdOutlinesReady: Bool?
    private(set) var outlineDiagnostic: String?

    var isWindfoil: Bool { grayscaleOutlinesReady == true }
    var uberShader: String {
        switch grayscaleOutlinesReady {
        case nil: "classic"
        case true: "windfoil (compiled)"
        case false: "unavailable"
        }
    }

    func attachText(_ atlas: GlyphAtlas) {
        let support: OutlineSupport
        if let handle, rune_gl_outline_eligible(handle) != 0 {
            switch grayscaleOutlinesReady {
            case nil: support = .untried
            case true: support = .drawn
            case false: support = .unavailable
            }
        } else { support = .unavailable }
        atlas.withOutlineStore {
            $0.setSupport(support.forHandover(retainCPUForHandover))
            $0.setMaxTextureRows(gpuLimits.maxTextureDimension2D)
        }
    }
    private var maskFillsRefused = false
    private(set) var isSoftwareAdapter = false
    private var filledPages: [Int: FilledPage] = [:]
    private(set) var gpuMaskFillCount = 0
    private struct FilledPage {
        let id: UUID
        let generation: UInt64
        let baseGeneration: UInt64
        let epoch: UInt64
        let subpixelGeometry: RenderSubpixelGeometry
        let width: Int
        let height: Int
        let count: Int

        init(_ plan: OutlineMaskPlan, subpixelGeometry: RenderSubpixelGeometry) {
            id = plan.curves.storeID
            generation = plan.curves.generation
            baseGeneration = plan.baseGeneration
            epoch = plan.epoch
            self.subpixelGeometry = subpixelGeometry
            width = plan.base.width
            height = plan.base.height
            count = plan.fills.count
        }

        func prefix(of plan: OutlineMaskPlan, subpixelGeometry: RenderSubpixelGeometry) -> Int? {
            guard id == plan.curves.storeID, generation == plan.curves.generation, epoch == plan.epoch,
                  self.subpixelGeometry == subpixelGeometry,
                  width == plan.base.width, height == plan.base.height,
                  count <= plan.fills.count else { return nil }
            return count
        }
    }
    private var uploadedOutline: (id: UUID, generation: UInt64, used: Int)?
    private let usesBundledShaders: Bool
    private var referenceProgramReady = false
    private var referenceBlurReady = false
    private let layerCache = PortableGLLayerCache()
    private let programMemory = GpuCpuMemory()
    private var linkedProgramCount: Int?
    var wgpuCpuLeasedBytes: Int { programMemory.bytes }

    private func syncProgramMemory() {
        guard let handle else {
            linkedProgramCount = nil
            programMemory.sync()
            return
        }
        let linked = Int(clamping: rune_gl_linked_program_count(handle))
        guard linkedProgramCount != linked else { return }
        linkedProgramCount = linked
        // GL discards shader objects when linking. Only the resulting
        // programs and context remain resident.
        programMemory.sync(device: true, pipelines: linked)
    }
    private var errorBuffer = [CChar](repeating: 0, count: 2048)
    private var previousGlyphs: R8Atlas?
    private var previousGlyphMeta: GLPage0Meta?
    private var imagePages = GLResidentPages<RGBA8Atlas>()
    private var glyphPages = GLResidentPages<R8Atlas>()
    private(set) var glyphTextureRows = GlyphTextureRows()
    private var sparseUploads: [Int: SparseMaskStamp] = [:]
    private var sparseUploadScratch: [UInt8] = []
    var glyphUploadScratchBytes: Int { sparseUploadScratch.capacity }
    private static let emptyImagePage = RGBA8Atlas()
    private static let emptyGlyphPage = R8Atlas()
    private static let singlePageTable = [RGBA8Atlas()]
    private var previousImages: RGBA8Atlas?
    private var previousImageMeta: GLPage0Meta?

    /// The first page uses the renderer's base binding. Empty named pages
    /// share a transparent stand-in and have no texture allocation of their own.
    var residentImagePageBytes: [UInt64] {
        var bytes: [UInt64] = []
        bytes.reserveCapacity(max(1, imagePages.meta.count))
        bytes.append(previousImageMeta.map { UInt64($0.width) * UInt64($0.height) * 4 } ?? 0)
        for page in imagePages.meta.dropFirst() {
            bytes.append(page.empty ? 0 : UInt64(page.width) * UInt64(page.height) * 4)
        }
        if let nativeImageBindings {
            for (index, count) in nativeImageBindings.pageBytes where bytes.indices.contains(index) {
                bytes[index] = count
            }
        }
        return bytes
    }
    private(set) var sparseMaskUploadBytes = 0
    let pinnedPrograms = PinnedGL()
    let imageUploads = ImagePageUploads()
    private(set) var imageWriter: GLImageWriter?
    private(set) var nativeImageBindings: ImageTextureBindings?
    private var imageUploadGuard: ImageUploadGuard?
    private var nativeImageViews: [RuneGLImageView] = []

    func setDisabledCompressionFeatures(_ disabled: GpuRequiredFeatures) {
        nativeImageBindings?.setDisabled(disabled)
        imageUploadGuard?.setDisabled(disabled)
    }

    func refreshNativeImageViews(incremental: Bool = false) {
        if let bindings = nativeImageBindings, let writer = imageWriter {
            writer.encodeViews(bindings, into: &nativeImageViews, incremental: incremental)
            writer.collect()
        }
    }

    private func closeImageWriter(current: Bool) {
        imageUploadGuard?.shutdownAndJoin()
        imageUploadGuard = nil
        nativeImageBindings = nil
        nativeImageViews = []
        if current { imageWriter?.collect(final: true) }
        imageWriter = nil
    }

    /// Host creation and surface warm-up publish GPU readiness. Ordinary
    /// offscreen renderers, capture helpers and test devices do not.
    static func forSurface(resolve: @escaping RuneGLResolve, isGLES: Bool,
                           signalStarting: Bool = true, bundledShaderAssets: Bool = false,
                           shaderSource: ((String) throws -> String)? = nil) throws -> PortableGLRenderer {
        if signalStarting { GpuEvents.starting() }
        let renderer = try PortableGLRenderer(resolve: resolve, isGLES: isGLES,
                                              bundledShaderAssets: bundledShaderAssets, shaderSource: shaderSource)
        GpuEvents.recordReady(backend: .gl)
        return renderer
    }

    init(resolve: @escaping RuneGLResolve, isGLES: Bool, bundledShaderAssets: Bool = false,
         shaderSource: ((String) throws -> String)? = nil, registerUploader: Bool = true) throws {
        let load = shaderSource ?? Self.bundledShader
        self.shaderSource = load
        usesBundledShaders = shaderSource == nil || bundledShaderAssets
        self.resolver = resolve
        let fullscreen = try load("fullscreen.vert")
        let layer = try load("layer.frag")
        var error = [CChar](repeating: 0, count: 2048)
        let capacity = error.count
        #if os(Windows)
        let deviceStart = rune_win_boot_clock()
        #endif
        #if os(Linux) || os(Android) || os(Windows)
        GLProgramCache.shared.install(resolve)
        #endif
        guard let handle = rune_gl_create_device(resolve, fullscreen, layer, &error, capacity) else {
            throw RenderError(Self.message(error))
        }
        if usesBundledShaders {
            // Compile the root clear and display transfer separately from layer effects.
            _ = rune_gl_configure_present(handle, fullscreen, "#define RUNE_ROOT_PASS 1\n" + layer, &error, capacity)
        }
        #if os(Windows)
        rune_win_shared_note_window()
        _ = rune_win_boot_end("gl_device_layer_shader", deviceStart)
        #endif
        self.handle = handle
        adapterLimits = GpuDeviceLimits.gl(rune_gl_device_limits(handle))
        gpuLimits = GpuLimits.required(adapter: adapterLimits)
        adapter = DisplayGpuAdapter(
            backend: isGLES ? .openGLES : .openGL,
            device: String(cString: rune_gl_renderer(handle)),
            vendor: String(cString: rune_gl_vendor(handle)),
            version: String(cString: rune_gl_version(handle))
        )
        adapter.reportIfRequested()
        var candidate = adapter.tierCandidate
        if GpuAdapterPicker.isSoftwareInfo(candidate, driver: adapter.version ?? "") {
            candidate.deviceType = .cpu
        }
        isSoftwareAdapter = candidate.deviceType == .cpu
        replayGate.policy = .forAdapterInfo(candidate)
        rune_gl_integrated_spares(handle, candidate.deviceType == .integratedGpu ? 1 : 0)
        if let writer = GLImageWriter(handle: handle, allowWorkers: registerUploader) {
            imageWriter = writer
            let limit = adapterLimits.maxTextureDimension2D
            nativeImageBindings = ImageTextureBindings(deviceKey: compositorDeviceKey.rawValue, writer: writer, limit: limit)
            if registerUploader {
                let guardToken = ImageUploadGuard(deviceKey: compositorDeviceKey.rawValue, maxTextureDim: limit,
                                                   tracker: gpuTracker, writer: writer)
                imageUploadGuard = guardToken
                gpuTracker.installImageOwner(guardToken)
            }
        }
        selectLayerFormat(handle, srgbBlend: true)
        syncProgramMemory()
    }

    static func bundledShader(_ name: String) throws -> String {
        guard let url = Bundle.runeModule.url(forResource: name, withExtension: nil, subdirectory: "GL") else {
            throw RenderError("Missing bundled Rune GL shader \(name)")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static let validInstanceLayout: Bool = {
        let slots: [PartialKeyPath<Primitive>] = [
            \.rect, \.radii, \.fill, \.border, \.params, \.uv, \.clip, \.fade, \.fadeOrigin
        ]
        return MemoryLayout<Primitive>.stride == 144
            && MemoryLayout<Primitive>.offset(of: \.turn) == 136
            && slots.enumerated().allSatisfy { MemoryLayout<Primitive>.offset(of: $1) == $0 * 16 }
    }()

    private static func message(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    func draw(_ scene: RefScene, surfaces: [SurfaceDraw] = []) throws {
        try observingDeviceLoss { try drawScene(scene, surfaces: surfaces) }
    }

    private func drawScene(_ scene: RefScene, surfaces: [SurfaceDraw]) throws {
        if gpuPose.armed != nil || gpuPose.staged != nil { disarmPose() }
        guard let handle else { throw RenderError("Rune GL renderer is closed") }
        try scene.validate()
        // The scalar-reference path uses linear floating layers independently
        // of the native production surface.
        selectLayerFormat(handle, srgbBlend: scene.srgbBlend, reference: true)
        forgetExternalImages(handle)
        if !referenceProgramReady {
            guard Self.validInstanceLayout else {
                throw RenderError("Rune Primitive is incompatible with the GL instance buffer layout")
            }
            let vertex = try shaderSource("rune.vert")
            let fragment = try shaderSource("rune.frag")
            var error = [CChar](repeating: 0, count: 2048)
            let capacity = error.count
            guard rune_gl_configure_reference(handle, vertex, fragment, &error, capacity) != 0 else {
                throw RenderError(Self.message(error))
            }
            referenceProgramReady = true
        }
        if !frameProgramReady && !referenceBlurReady && scene.primitives.contains(where: { $0.kind == .backdropBlur }) {
            let vertex = try shaderSource("fullscreen.vert")
            let fragment = try shaderSource("frame_blur.frag")
            var error = [CChar](repeating: 0, count: 2048)
            let capacity = error.count
            guard rune_gl_configure_reference_blur(handle, vertex, fragment, &error, capacity) != 0 else {
                throw RenderError(Self.message(error))
            }
            referenceBlurReady = true
        }
        if !filledPages.isEmpty || !sparseUploads.isEmpty { forgetMaskPages() }
        glyphTextureRows = GlyphTextureRows()
        try Self.preparePages(scene.glyphPages, channels: 1, on: handle, cache: &glyphPages, error: &errorBuffer)
        try Self.preparePages(scene.imagePages.isEmpty ? Self.singlePageTable : scene.imagePages,
                              channels: 4, srgb: !scene.srgbBlend, on: handle, cache: &imagePages, error: &errorBuffer)
        try submit(width: scene.width, height: scene.height, clear: scene.clearColor,
                   srgbBlend: scene.srgbBlend, glyphs: scene.glyphAtlas(forPage: 0), images: scene.imageAtlas(forPage: 0),
                   instances: scene.primitives, surfaces: surfaces, production: false)
    }

    /// Select this device before the painter decides which cache children it can omit.
    func frame<State>(_ runtime: Runtime<State>, at time: Double) -> RenderFrame {
        #if canImport(CRuneOffscreenGL)
        return frame(runtime, at: time, asynchronousSubtrees: false)
        #else
        withFrameOutlines(runtime) { runtime.renderFrame(at: time) }
        #endif
    }

    #if canImport(CRuneOffscreenGL)
    func frame<State>(_ runtime: Runtime<State>, at time: Double, asynchronousSubtrees: Bool) -> RenderFrame {
        if hasSubtreeReadbacks { pollSubtreeReadbacks() }
        let result = withFrameOutlines(runtime) { runtime.renderFrame(at: time, gpuSubtrees: true) }
        submitSubtreeCaptures(runtime, wait: !asynchronousSubtrees)
        return result
    }
    #endif

    func promotePassiveShapes<State>(_ runtime: Runtime<State>) -> RenderFrame? {
        withFrameOutlines(runtime) { runtime.repaintDirtyVersionedShapes() ? runtime.versionedShapeFrame : nil }
    }

    func repaintMaterials<State>(_ runtime: Runtime<State>) -> RenderFrame? {
        withFrameOutlines(runtime) { runtime.repaintWindowMaterials() }
    }

    private func withFrameOutlines<State, T>(_ runtime: Runtime<State>, _ body: () -> T) -> T {
        runtime.setImageGpuDeviceKey(imageUploadGuard?.deviceKey)
        if let handle {
            selectLayerFormat(handle, srgbBlend: runtime.srgbBlend)
            layerCache.bind(runtime.residentCacheTracker, handle: handle)
        }
        runtime.syncPrewarmShaders(self)
        _ = runtime.syncShaderStatusesFrom(syncElementShaderStatuses)
        defer {
            if runtime.hasPendingShaderPrewarm { runtime.syncPrewarmShaders(self) }
            // The view may have started watching a spec during this commit.
            if runtime.syncShaderStatusesFrom(syncElementShaderStatuses) { runtime.waker.wake() }
        }
        if elementShaderWake != nil {
            setSyncElementShaders(runtime.hasPendingFrameCaptures || runtime.hasPendingSubtreeCaptures)
        }
        let atlas = runtime.textSystem.glyphAtlas
        attachText(atlas)
        let previous = runtime.textSystem.outlineRendererSupport
        runtime.textSystem.outlineRendererSupport = { [unowned self] lcd in
            if self.retainCPUForHandover { return (false, false) }
            let first = self.grayscaleOutlinesReady == nil
            let ready = self.prepareOutlineText(lcd: lcd, wake: self.syncElementShaders ? nil : self.elementShaderWake)
            if first { self.attachText(atlas) }
            return ready
        }
        if isSoftwareAdapter {
            // Drain pending reservations before switching backing. Direct
            // outline glyphs can still be drawn by the main frame shader.
            atlas.flushAllFillsOnCPU()
            atlas.ensureCPUOutlines()
        }
        let wasDeferring = runtime.textSystem.glyphAtlas.defersOutlineMasks
        runtime.textSystem.glyphAtlas.defersOutlineMasks = !isSoftwareAdapter && !retainCPUForHandover && !maskFillsRefused
            && grayscaleOutlinesReady != false && rune_gl_outline_eligible(handle) != 0
        if runtime.textSystem.glyphAtlas.defersOutlineMasks {
            runtime.textSystem.glyphAtlas.releaseCPUPages()
            runtime.textSystem.glyphAtlas.prepareGPUOutlines()
        }
        defer {
            runtime.textSystem.outlineRendererSupport = previous
            runtime.textSystem.glyphAtlas.defersOutlineMasks = wasDeferring
        }
        return body()
    }

    /// Negotiate the optional shader while glyphs can still choose their atlas fallback.
    func prepareOutlineText(lcd: Bool) -> (outlines: Bool, lcd: Bool) {
        prepareOutlineText(lcd: lcd, wake: nil)
    }

    func prepareOutlineText(lcd: Bool, wake: Waker?) -> (outlines: Bool, lcd: Bool) {
        guard let handle, rune_gl_outline_eligible(handle) != 0 else { return (false, false) }
        func prepare(_ dual: Bool) -> Bool? {
            defer { syncProgramMemory() }
            do {
                var error = [CChar](repeating: 0, count: 2048)
                let capacity = error.count
                let status: Int32
                #if canImport(Dispatch) && !os(WASI)
                let wait: Int32 = wake == nil ? 1 : 0
                #else
                let wait: Int32 = 1
                #endif
                if dual && subpixelCheck != nil {
                    status = rune_gl_compile_subpixel(handle, nil, nil, wait, &error, capacity)
                } else {
                    let vertex = try shaderSource("frame.vert")
                    let source = try shaderSource("outline.frag") + "\n" + shaderSource("frame.frag")
                    #if DEBUG
                    let fragment = ShaderRefusal.windfoil ? ShaderRefusal.invalidGLSL : source
                    #else
                    let fragment = source
                    #endif
                    status = dual
                        ? rune_gl_compile_subpixel(handle, vertex, fragment, wait, &error, capacity)
                        : rune_gl_configure_outline(handle, vertex, fragment, 0, &error, capacity)
                }
                if status == 2, let wake {
                    let pending = subpixelCheck ?? OutlineDriverCheck()
                    subpixelCheck = pending
                    pending.schedule(wake)
                    return nil
                }
                subpixelCheck = nil
                if status == 0 { outlineDiagnostic = Self.message(error) }
                return status != 0
            } catch {
                outlineDiagnostic = String(describing: error)
                return false
            }
        }
        if grayscaleOutlinesReady == nil {
            grayscaleOutlinesReady = prepare(false)
            if grayscaleOutlinesReady == true {
                invalidatePoseBindings()
                // Textures are bound per draw on GL. Their texels survive
                // adoption, but the previous program's upload proof cannot.
                instanceBaseline = nil
                instanceBatches.invalidate()
                compactGlyphs.state = nil
                forgetFrameDamage()
                syncUploadGauge()
            }
        }
        guard grayscaleOutlinesReady == true else { return (false, false) }
        if lcd && lcdOutlinesReady == nil { lcdOutlinesReady = prepare(true) }
        return (true, lcd && lcdOutlinesReady == true)
    }

    private func bindOutlines(_ snapshot: RenderOutlineAtlas?, requestsLCD: Bool, on handle: OpaquePointer) throws {
        if let snapshot {
            let support = prepareOutlineText(lcd: snapshot.requestsLCD || requestsLCD)
            guard support.outlines else { throw RenderError(outlineDiagnostic ?? "GPU glyph outlines unavailable") }
            try uploadOutlines(snapshot, on: handle)
            rune_gl_select_outline(handle, 1, support.lcd ? 1 : 0)
            return
        }
        if requestsLCD {
            let support = prepareOutlineText(lcd: true)
            rune_gl_select_outline(handle, support.lcd ? 1 : 0, support.lcd ? 1 : 0)
            return
        }
        rune_gl_select_outline(handle, 0, 0)
    }

    private func uploadOutlines(_ snapshot: RenderOutlineAtlas, on handle: OpaquePointer) throws {
        let used = snapshot.usedTexels
        guard used > 0, used <= Int(OutlineStore.width * OutlineStore.maxRows) else {
            throw RenderError("Invalid GPU outline snapshot")
        }
        var prior = 0
        if let previous = uploadedOutline, previous.id == snapshot.storeID, previous.generation == snapshot.generation {
            prior = previous.used
        }
        if prior < used {
            var error = [CChar](repeating: 0, count: 512)
            let capacity = error.count
            func upload(after start: Int) -> Bool {
                guard let tail = snapshot.payload.uploadData(after: start) else { return false }
                return tail.values.withUnsafeBytes { bytes in
                    let first = bytes.bindMemory(to: UInt32.self).baseAddress?.advanced(by: (start - tail.base) * 4)
                    return rune_gl_upload_outline_delta(handle, Int32(start), Int32(used), first, &error, capacity) != 0
                }
            }
            // Devices without renderable RGBA32UI attachments can still
            // allocate and sample one. Recover the prefix if GPU growth fails.
            guard upload(after: prior) || (prior > 0 && upload(after: 0)) else {
                uploadedOutline = nil
                throw RenderError(error[0] == 0 ? "Invalid GPU outline delta" : Self.message(error))
            }
            uploadedOutline = (snapshot.storeID, snapshot.generation, used)
        }
        snapshot.acknowledgeUpload()
    }

    var layerPrecision: LayerPrecision { layerCache.precision }
    var layerFormat: GpuTextureFormat { layerCache.format }
    var layerCacheBudget: UInt64 { handle.map { rune_gl_layer_limits($0).budget } ?? 0 }

    func setLayerPrecision(_ precision: LayerPrecision) {
        layerCache.precision = precision
        if let handle { selectLayerFormat(handle, srgbBlend: layerCache.srgbBlend) }
    }

    private func selectLayerFormat(_ handle: OpaquePointer, srgbBlend: Bool, reference: Bool = false) {
        layerCache.srgbBlend = srgbBlend
        let match = !reference && layerCache.precision == .matchSurface
        if rune_gl_prepare_layer_format(handle, srgbBlend ? 1 : 0, match ? 1 : 0) != 0 {
            // Publish the invalidation before runtime paint may elide children.
            layerCache.synchronize(handle)
            resetManagedDamage()
            disarmPose()
        }
        layerCache.format = rune_gl_layer_limits(handle).bytes_per_pixel == 8
            ? .rgba16Float : (srgbBlend ? .rgba8Unorm : .rgba8UnormSrgb)
    }

    func setLayerCacheBudget(_ bytes: Int) {
        guard let handle else { return }
        rune_gl_layer_cache_budget(handle, UInt64(max(0, bytes)))
        layerCache.synchronize(handle)
    }

    private func uploadStorageReplaced() {
        disarmPose()
        layerCache.discardPlan()
        instanceBaseline = nil
        instanceBatches.invalidate()
        syncUploadGauge()
        resetManagedDamage()
    }

    @discardableResult
    func clearImages() throws -> Bool {
        let hadImages = try pruneImages(ImageAtlas())
        if let handle {
            rune_gl_reset_drawn_frame_buffers(handle)
            compactGlyphs.state = nil
            imagePromotions.trim()
            uploadStorageReplaced()
        }
        return hadImages
    }

    /// Return transient upload storage without evicting the texture caches.
    func trimUploads() {
        guard let handle, !gpuTracker.isLostOrTerminalFailed else { return }
        compactGlyphs.trim(handle: handle, now: nil)
        if rune_gl_trim_upload_buffers(handle) != 0 { uploadStorageReplaced() }
        sparseUploadScratch = []
        syncUploadGauge()
    }

    /// Keep resident layer identities in sync when the driver evicts an aged texture.
    func trimUnused() {
        guard let handle, !gpuTracker.isLostOrTerminalFailed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        instanceBaseline?.trimUnused(at: now)
        instanceBatches.trimUnused()
        frameDamage.trimUnused()
        trimUnusedSurfaces()
        compactGlyphs.trim(handle: handle, now: now)
        if rune_gl_trim_upload_buffers(handle) != 0 { uploadStorageReplaced() }
        imagePromotions.trim()
        sparseUploadScratch = []
        syncUploadGauge()
        // GL links discard source modules immediately. The persistent
        // program archive survives active trim until the window rests.
        trimUnfocusedResources()
        trimDamageActive()
        trimGlyphTextures(on: handle)
        rune_gl_trim_unused(handle)
        layerCache.synchronize(handle)
    }

    /// Releases per-window scratch while keeping the cached textures named by the last frame.
    func forgetFrameDamage() {
        targetAge.step(.release, policy: replayGate.policy)
        expiresOnTrim = false
        resetManagedDamage()
        lastDamageRestore = nil
    }

    func retainedDamageResidency() -> (bytes: UInt64, current: Bool)? {
        guard let handle else { return nil }
        let bytes = rune_gl_resources(handle).damage.bytes
        guard bytes > 0 else { return nil }
        return (bytes, rune_gl_damage_current(handle) != 0)
    }

    @discardableResult
    func trimSpareToWarm() -> Bool {
        guard let handle else { return false }
        return rune_gl_trim_spares(handle, 0) != 0
    }

    @discardableResult
    func onWindowFocus(_ focused: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        targetAge.step(.windowFocus(focused), policy: replayGate.policy, now: now)
        return !focused && trimUnfocusedResources(at: now)
    }

    func isDamageSustainedUnfocused(at now: ContinuousClock.Instant = .now) -> Bool {
        targetAge.sustainedUnfocus(at: now)
    }

    @discardableResult
    func trimUnfocusedResources(at now: @autoclosure () -> ContinuousClock.Instant = .now) -> Bool {
        guard let handle, targetAge.sustainedUnfocus(at: now()) else { return false }
        let released = trimDamageIdle()
        return rune_gl_trim_spares(handle, 1) != 0 || released
    }

    @discardableResult
    func trimDamageIdle() -> Bool {
        let hadTarget = retainedDamageResidency() != nil
        releaseDamageCopy()
        return hadTarget
    }

    @discardableResult
    func trimDamageActive() -> Bool {
        guard let handle else { return false }
        let hadCopy = targetAge.allocated != nil
        targetAge.step(.activeTrim, policy: replayGate.policy)
        if expiresOnTrim || (hadCopy && targetAge.allocated == nil) {
            let allocated = retainedDamageResidency() != nil
            releaseDamageCopy()
            return allocated
        }
        guard rune_gl_trim_damage_active(handle) != 0 else { return false }
        loopPixelCheck?.release(current: handle)
        forgetFrameDamage()
        return true
    }
    // Keep the mandatory display target alive through presentation, even
    // when the retention policy would release an optional offscreen copy.
    private func recordTargetUse(width: Int, height: Int, srgbBlend: Bool, handle: OpaquePointer) {
        let spec = RetainedDamageSpec(size: [UInt32(clamping: width), UInt32(clamping: height)],
            format: 0, viewFormat: srgbBlend ? 1 : 0, bytesPerPixel: 4, needsBlit: false)
        let current = rune_gl_damage_current(handle) != 0
        if expiresOnTrim && !current { return }
        expiresOnTrim = false
        if targetAge.allocated != spec { targetAge.install(spec) }
        if current {
            targetAge.step(.begin, policy: replayGate.policy)
            targetAge.step(.finish(partial: rune_gl_last_frame_damage(handle) > 0), policy: replayGate.policy)
        } else {
            targetAge.step(.missed, policy: replayGate.policy)
            expiresOnTrim = targetAge.allocated == nil
        }
    }

    var damageGaugeBytes: Int { frameDamage.gaugeBytes }
    var layerGaugeBytes: Int { layerCache.cpuGaugeBytes }

    /// Surface-specific native textures, scratch and receipts cannot
    /// survive an unmap. The shader programs and device identity can.
    func clearForPark() {
        releaseGpuTimer()
        frameGpuTelemetry = nil
        #if canImport(CRuneOffscreenGL)
        finishSubtreeReadbacks(current: true, reason: "window closed")
        #endif
        clearStagedPose()
        giveBackForWindowRest(all: true)
        resetUploadPrefixStats()
        nativeSurfaces?.close()
        nativeSurfaces = nil
        #if !canImport(Metal)
        compositorImporter = nil
        #endif
        layerCache.unbind()
        elementShaderWake = nil
    }

    func giveBackForWindowRest(all: Bool) {
        giveBackForWindowRest(all: all, keepingImages: false)
    }

    func giveBackForWindowRest(all: Bool, keepingImages: Bool) {
        scaledCrop?.release(current: true)
        scaledCrop = nil
        scaledRenderer?.close()
        scaledRenderer = nil
        forgetFrameDamage()
        if all { disarmPose() }
        guard let handle else { return }
        loopPixelCheck?.release(current: handle)
        if all {
            instanceBaseline = nil
            instanceBatches = InstanceBatchTables(glBindings: true)
            compactGlyphs.state = nil
        } else if !gpuTracker.isLostOrTerminalFailed {
            instanceBaseline?.trimUnused(at: nil)
            instanceBatches.trimUnused()
            compactGlyphs.trim(handle: handle, now: nil)
            trimGlyphTextures(on: handle)
            if rune_gl_trim_upload_buffers(handle) != 0 { uploadStorageReplaced() }
        }
        imagePromotions.trim()
        sparseUploadScratch = []
        syncUploadGauge()
        layerCache.discardPlan()
        #if os(Linux) || os(Android) || os(Windows)
        GLProgramCache.shared.releaseIdle()
        #endif
        if all && keepingImages { rune_gl_window_rest_keeping_images(handle) }
        else { rune_gl_window_rest(handle, all ? 1 : 0) }
        layerCache.synchronize(handle)
        if all {
            _ = rune_gl_atlas_page_count(handle, 1, 0, nil, 0)
            if !keepingImages { _ = rune_gl_atlas_page_count(handle, 4, 0, nil, 0) }
            forgetAtlasSnapshots(keepingImages: keepingImages)
        }
    }

    var layerBlurStats: RuneGLLayerBlurStats { rune_gl_layer_blur_stats(handle) }
    var keptLayerFrames: UInt64 { layerCache.keptFrames }
    var keptNativePlans: UInt64 { handle.map(rune_gl_layer_plan_hits) ?? 0 }

    func layerStats() -> LayerStats {
        guard let handle else { return LayerStats() }
        let s = rune_gl_layer_cache_stats(handle)
        return LayerStats(targets: Int(s.active_count), bytes: s.active_bytes, extraPasses: Int(s.passes),
                          allocations: s.target_allocations, cachedLayers: Int(s.count), cachedBytes: s.bytes,
                          hits: s.hits, misses: s.misses, evictions: s.evictions)
    }

    /// The host can compile the first frame's shaders on the thread preparing its GL context.
    func prepareFrameProgram() throws {
        guard !frameProgramReady else { return }
        guard let handle else { throw RenderError("Rune GL renderer is closed") }
        let vertex = try shaderSource("frame.vert")
        let source = try shaderSource("frame.frag")
        #if DEBUG
        let fragment = ShaderRefusal.classic ? ShaderRefusal.invalidGLSL : source
        #else
        let fragment = source
        #endif
        let fullscreen = try shaderSource("fullscreen.vert")
        let blur = try shaderSource("frame_blur.frag")
        var error = [CChar](repeating: 0, count: 2048)
        let capacity = error.count
        #if os(Windows)
        let shaderStart = rune_win_boot_clock()
        #endif
        let configured = rune_gl_configure_frame(handle, vertex, fragment, fullscreen, blur, &error, capacity)
        guard configured != 0 else { throw RenderError(Self.message(error)) }
        if configured == 2 {
            RuneStandardIO.error("Rune GPU refused the blur pipeline on \(adapter): \(Self.message(error))\n")
        }
        #if os(Windows)
        _ = rune_win_boot_end("gl_frame_blur_shaders", shaderStart)
        #endif
        rune_gl_enable_frame_damage(handle, usesBundledShaders && wholeFramesReason == nil ? 1 : 0)
        if usesBundledShaders, let common = try? shaderSource("common_frame.frag") {
            _ = rune_gl_configure_common_frame(handle, vertex, common, &error, capacity)
        }
        frameProgramReady = true
        syncProgramMemory()
        #if os(Linux) && canImport(Glibc) && canImport(Dispatch)
        if usesBundledShaders { WindowHeapTrim.shared.postCompile() }
        #endif
    }

    func preparePinned(_ mask: RenderPipelinePins, cancelled: () -> Bool = { false }) {
        guard let handle, frameProgramReady, usesBundledShaders,
              ShaderSourceRegistry.shared.override(named: "frame.vert") == nil,
              ShaderSourceRegistry.shared.override(named: "frame.frag") == nil,
              ShaderSourceRegistry.shared.override(named: "outline.frag") == nil else { return }
        #if os(Windows)
        let order = PinnedPipelineSlot.windows + [.rectOpaque, .rectFast, .imageFast]
        #else
        let order = PinnedPipelineSlot.allCases
        #endif
        let slots = order.filter { slot in
            guard mask.contains(slot.mask) else { return false }
            if slot != .layer { return true }
            return ShaderSourceRegistry.shared.override(named: "layer.frag") == nil
                && ShaderSourceRegistry.shared.override(named: "fullscreen.vert") == nil
        }
        pinnedPrograms.compile(slots, handle: handle, cancelled: cancelled, load: shaderSource)
        syncProgramMemory()
    }

    func draw(_ frame: RenderFrame) throws {
        try observingDeviceLoss { try drawWithPose(frame) }
    }

    private func observingDeviceLoss(_ draw: () throws -> Void) throws {
        if gpuTracker.isLost {
            throw RenderError(gpuTracker.lossReason ?? "OpenGL context lost")
        }
        defer { syncProgramMemory() }
        do { try draw() }
        catch {
            if let failure = error as? RenderError { gpuTracker.noteOpenGLFailure(failure.description) }
            throw error
        }
    }

    private func drawWithPose(_ frame: RenderFrame) throws {
        guard let ordinary = ordinaryFrameAfterPose(frame, encode: {
            let viewport = SIMD2(UInt32(clamping: frame.width), UInt32(clamping: frame.height))
            return consumeStagedPose(frame: frame, viewport: viewport, encode: { plan, clear in
                drawPoseOnlyWithStats(plan, clear: clear)
            })
        }) else { return }
        try drawFrameContents(ordinary)
    }

    /// The GL layer stack allocates a one-level root exactly matching the
    /// viewport on each resize. Only bundled shaders have known coverage.
    private func canSkipGround(_ frame: RenderFrame, clear: SIMD4<Float>, handle: OpaquePointer) -> Bool {
        guard usesBundledShaders, frame.surfaces.isEmpty, rune_gl_compact_allowed(handle) != 0,
              let w = UInt32(exactly: frame.width), let h = UInt32(exactly: frame.height),
              let ground = groundOf(frame.instances.first, viewport: SIMD2(w, h), srgbBlend: frame.srgbBlend),
              clearMatchesGround(SIMD4<Double>(clear), ground: ground.fill),
              ShaderSourceRegistry.shared.override(named: "frame.vert") == nil,
              ShaderSourceRegistry.shared.override(named: "frame.frag") == nil else { return false }
        return true
    }

    private func drawFrameContents(_ frame: RenderFrame) throws {
        let upload = FrameStageEmitter.isActive ? FrameStageEmitter.enter(.upload) : nil
        defer { upload?.end() }
        let pin = frame.pinImagesForSubmit()
        defer { withExtendedLifetime(pin) {} }
        let frame = usesBundledShaders ? frame.encodingScrollFadeStrips() : frame
        guard let handle else { throw RenderError("Rune GL renderer is closed") }
        defer { loopPixelCheck?.frameEnded(handle: handle) }
        var submitted = false
        lastDamageRestore = nil
        defer {
            if !submitted {
                resetManagedDamage()
                rune_gl_end_damage_plan(handle, 0)
            }
        }
        if !imageUploads.binding { forgetExternalImages(handle) }
        selectLayerFormat(handle, srgbBlend: frame.srgbBlend)
        layerCache.bind(frame.residentTracker, handle: handle)
        if !imageUploads.binding { layerCache.validateImages(in: frame, handle: handle) }
        for required in frame.elidedLayers {
            let layer = RuneGLCachedLayer(key: required.node, signature: required.signature)
            guard rune_gl_layer_cache_contains(handle, layer) != 0 ||
                    layerCache.hasTileSet(node: required.node, signature: required.signature) else {
                throw RenderError("Rune layer \(required.node) was evicted. Rebuild the frame on its drawing context.")
            }
        }
        let needsImageFallback = try frame.validateForGL(recoverLayerMarkers: true)
        try prepareFrameProgram()
        // The production painter stores a premultiplied clear. The GL pass accepts straight RGBA.
        var clear = frame.clearColor
        if clear.w > 0 {
            clear = SIMD4(clear.x / clear.w, clear.y / clear.w, clear.z / clear.w, clear.w)
        }
        defer { layerCache.synchronize(handle, frame: submitted ? frame : nil, direct: imageUploads.binding) }
        // Apply 2D subpixel geometry BEFORE prepareGlyphs so GPU R8 atlas mask fills
        // (modes 10/11/12) and direct outlines both read the current frame's geometry.
        withUnsafeBytes(of: frame.subpixelGeometry) { bytes in
            rune_gl_frame_subpixel_geom(handle, bytes.bindMemory(to: Float.self).baseAddress)
        }
        // Direct vector text does not sample pending glyph masks. Leave the resident
        // R8 textures and their revision receipts available to the next resting frame.
        let canDeferGlyphs = frame.outlines != nil || frame.maskFills != nil || !frame.glyphPageFills.isEmpty
        let samplesGlyphs = !canDeferGlyphs || frame.usesGlyphAtlasMasks
        let glyphPrep: PreparedGlyphPage0
        if samplesGlyphs {
            glyphPrep = try prepareGlyphs(frame, on: handle)
        } else if let meta = previousGlyphMeta {
            glyphPrep = PreparedGlyphPage0(atlas: Self.emptyGlyphPage, width: meta.width, height: meta.height,
                                           alreadyResidentOnGPU: true, revision: meta.revision, patch: nil)
        } else {
            glyphPrep = PreparedGlyphPage0(atlas: Self.emptyGlyphPage, width: Self.emptyGlyphPage.width,
                                           height: Self.emptyGlyphPage.height, alreadyResidentOnGPU: false,
                                           revision: nil, patch: nil)
        }
        let lcd = frame.requestsLCD
        try bindOutlines(frame.outlines, requestsLCD: lcd, on: handle)
        var first = frame.imagePages.first ?? frame.images
        if !imageUploads.binding {
            let prepared = nativeImageBindings?.resolve(
                pages: frame.imagePages, fallback: frame.images, revision: frame.imageRevision,
                pageRevisions: frame.imagePageRevisions, retainingCPU: retainCPUForHandover)
            if let changes = nativeImageBindings?.changed, !changes.isEmpty {
                releaseDamageCopy()
                layerCache.invalidateImages(changes, handle: handle)
            }
            if prepared != nil || !nativeImageViews.isEmpty { refreshNativeImageViews() }
            first = prepared?.first ?? first
            // A slot upload needs a page-zero binding before the draw call.
            let pages = prepared ?? (!frame.imagePages.isEmpty ? frame.imagePages
                : first.sparseImages != nil ? [first] : needsImageFallback ? Self.singlePageTable : [])
            try Self.preparePages(pages, channels: 4, revisions: frame.imagePageRevisions, patches: frame.imagePagePatches,
                                  srgb: !plainImagePages, on: handle, cache: &imagePages, error: &errorBuffer)
        }
        let tailRead = DeviceTailRead(nativeImageBindings)
        defer { imageWriter?.submitted(tailRead) }
        rune_gl_frame_fade_stops(handle, frame.fadeStops.x, frame.fadeStops.y)
        let firstEmpty = first.texelCount == 0
        let cleared = canSkipGround(frame, clear: clear, handle: handle)
        if cleared { rune_gl_frame_ground(handle, 1) }
        defer { if cleared { rune_gl_frame_ground(handle, 0) } }
        let placements = try prepareSurfaces(frame.surfaces, width: frame.width, height: frame.height,
                                             srgbBlend: frame.srgbBlend, on: handle)
        let surfaces = PreparedSurfaceDamage.prepare(
            instances: frame.instances, size: (UInt32(clamping: frame.width), UInt32(clamping: frame.height)),
            before: placements.map(\.before_instance), source: nativeSurfaces)
        try withElementShaders(frame, on: handle) {
            try withInstanceWrites(frame, handle: handle, lcd: lcd, surfaces: surfaces) {
                try frame.filters.packedWords(instances: frame.instances).withUnsafeBufferPointer { filters in
                    rune_gl_frame_filters(handle, filters.baseAddress, filters.count / FrameFilters.recordWords)
                    defer { rune_gl_frame_filters(handle, nil, 0) }
                    upload?.end()
                    try submit(width: frame.width, height: frame.height, clear: clear, srgbBlend: frame.srgbBlend,
                               glyphs: glyphPrep.atlas, glyphWidthOverride: glyphPrep.width, glyphHeightOverride: glyphPrep.height,
                               glyphAlreadyResident: glyphPrep.alreadyResidentOnGPU,
                               images: firstEmpty ? Self.emptyImagePage : first,
                               instances: frame.instances,
                               surfaces: frame.surfaces, production: true, preparedSurfaces: placements,
                               glyphRevision: glyphPrep.revision,
                               glyphPatch: glyphPrep.patch,
                               imageRevision: firstEmpty ? nil : frame.imagePageRevisions.first,
                               imagePatch: firstEmpty ? nil : (frame.imagePagePatches.first ?? frame.imagePatch))
                }
            }
        }
        if elementShaderWake != nil { warmElementShaders() }
        if !retainCPUForHandover && !imageUploads.binding {
            ImageTextureBindings.finishTails(in: frame.imagePages, fallback: frame.images, native: nativeImageBindings)
        }
        submitted = true
        // GL presents the retained root through the color-space conversion
        // shader even when the destination also permits framebuffer copies.
        if !preparingPose { lastDamageRestore = .blit }
    }

    private func withHardwareDamage(_ frame: RenderFrame, handle: OpaquePointer,
                                    surfaces: PreparedSurfaceDamage,
                                    flat: Bool, skipPrefix: Int, packing: BackdropBlurPacking?,
                                    draw: () throws -> Void) rethrows {
        if targetAge.sustainedUnfocus() {
            // A background animation still needs the GL root for display.
            // Retire any old copy once, discard optional targets after each
            // submission, and leave the display root invalid for replay.
            if targetAge.allocated != nil { releaseDamageCopy() }
            frameGpuTelemetry?.wholeReason = "damage gate"
            rune_gl_frame_damage_plan(handle, nil, -1, nil, 0, 0)
            defer {
                rune_gl_end_damage_plan(handle, 0)
                forgetFrameDamage()
                _ = rune_gl_trim_spares(handle, 1)
            }
            try draw()
            return
        }
        let previous = lastInstances()
        if compositorAllowsDamage == false {
            frameGpuTelemetry?.wholeReason = "compositor"
            resetManagedDamage()
            rune_gl_frame_damage_plan(handle, nil, -1, nil, 0, 0)
            defer { rune_gl_end_damage_plan(handle, 0) }
            try draw()
            return
        }
        guard usesBundledShaders, wholeFramesReason == nil, let request = frameDamage.plan(
            frame, previous: previous, flat: flat, skipPrefix: skipPrefix, swap: compositorDeviceKey.rawValue,
            spatial: true, packing: packing, pyramid: flat ? 0 : backdropStats.epoch,
            unchangedEffects: compositorEffectPass,
            allowScroll: compositorAllowsDamage == nil && !compositorEffectPass &&
                scrollBlitFits((UInt32(clamping: frame.width), UInt32(clamping: frame.height)), .rgba8Unorm),
            surfaceDamage: surfaces, surfaceSource: nativeSurfaces,
            shaderStatus: frame.elementShaders.isEmpty ? nil : shaderStatusByHash
        ) else {
            frameGpuTelemetry?.wholeReason = wholeFramesReason ?? (FrameDamage.wholeFrames ? "whole frames" : "not in place")
            replayGate.reset()
            try draw()
            return
        }
        var edges: [SIMD4<Int32>]
        // Seed a full redraw for newly changed slots. Its resulting image
        // can still be kept on a later frame with an unchanged promise.
        if compositorEffectPass && !compositorEffectsUnchanged && !flat &&
            frame.instances.contains(where: { $0.params.y == KIND_EFFECT }) {
            edges = []
        } else {
            switch request.plan {
            case .all(let why):
                frameGpuTelemetry?.wholeReason = why
                edges = []
            case let .part(_, present):
                frameGpuTelemetry?.syntheticPresent = request.syntheticPresent
                edges = present
            case let .scrollBlit(_, draw, _): edges = draw.map(DamageCull.edges)
            }
        }
        let size = SIMD2(UInt32(clamping: frame.width), UInt32(clamping: frame.height))
        let scroll: Bool
        if case .scrollBlit = request.plan { scroll = true } else { scroll = false }
        if !replayGate.arm(size: size, srgbBlend: frame.srgbBlend, edges: edges, scroll: scroll),
           !edges.isEmpty {
            let oversized = replayGate.policy.exceedsCapFor((size.x, size.y), format: .rgba8Unorm)
            frameGpuTelemetry?.wholeReason = replayGate.policy.rejectReason(exceededCap: oversized)
            edges = []
        }
        try (previous ?? []).withUnsafeBytes { prior in
            try edges.withUnsafeBytes { bytes in
                rune_gl_frame_damage_plan(handle, bytes.bindMemory(to: Int32.self).baseAddress,
                                          edges.isEmpty ? -1 : Int32(edges.count),
                                          prior.baseAddress, previous?.count ?? 0,
                                          request.verifiedImagePatches ? 1 : 0)
                if request.verifiedGlyphPatches { rune_gl_frame_damage_glyphs(handle) }
                if surfaces.hasDraws {
                    rune_gl_frame_damage_surfaces(handle, request.replaySurfaces ? 1 : 0)
                    if request.replaySurfaces && !flat { rune_gl_frame_damage_layers(handle) }
                }
                if case let .scrollBlit(blit, _, present) = request.plan, !edges.isEmpty {
                    let copy = RuneGLScrollBlit(src_x: blit.srcX, src_y: blit.srcY,
                                                dst_x: blit.dstX, dst_y: blit.dstY,
                                                width: blit.width, height: blit.height)
                    present.withUnsafeBytes { bytes in
                        rune_gl_frame_damage_scroll(handle, copy, bytes.bindMemory(to: Int32.self).baseAddress,
                                                    Int32(present.count))
                    }
                }
                if request.replayEpoch != 0 { rune_gl_frame_damage_backdrop(handle, request.replayEpoch) }
                var table: [RuneGLDamageRun] = []
                var runClips: [SIMD4<Int32>] = []
                if let cull = request.runs {
                    if cull.layersReached { rune_gl_frame_damage_layers(handle) }
                    for (index, row) in cull.runs.enumerated() {
                        for run in row {
                            table.append(RuneGLDamageRun(rect: UInt32(index), first: UInt32(run.lowerBound),
                                                         count: UInt32(run.count)))
                            if !cull.inlineClips.isEmpty {
                                runClips.append(cull.inlineClips[run.lowerBound] ?? SIMD4(0, 0, .max, .max))
                            }
                        }
                    }
                }
                try table.withUnsafeBufferPointer { ranges in
                    var success = false
                    let checking = !edges.isEmpty && frame.instanceStream?.patchBase != nil &&
                        loopPixelCheck?.arm(handle: handle, resolver: resolver,
                                            width: frame.width, height: frame.height) == true
                    defer {
                        if checking { loopPixelCheck?.submitted(handle: handle, rects: edges, success: success) }
                        replayGate.finish(success: success, partial: rune_gl_last_frame_damage(handle) >= 0)
                        if !success { resetManagedDamage() }
                        else if !flat {
                            let stats = backdropStats
                            let whole = rune_gl_last_frame_damage(handle) < 0
                            frameDamage.finish(whole: whole, pyramid: whole && stats.batches != 1 ? 0 : stats.epoch)
                        }
                        rune_gl_end_damage_plan(handle, success ? 1 : 0)
                    }
                    if request.runs != nil {
                        _ = rune_gl_frame_damage_runs(handle, ranges.baseAddress, ranges.count, frame.instances.count)
                    }
                    try runClips.withUnsafeBytes { bytes in
                        if !bytes.isEmpty {
                            rune_gl_frame_damage_run_clips(handle, bytes.bindMemory(to: Int32.self).baseAddress, ranges.count)
                        }
                        try draw()
                    }
                    success = true
                }
            }
        }
    }

    /// Keep the offer and its borrowed ranges alive only across this draw.
    /// A replay, failed pass, rest, or host-side buffer replacement invalidates
    /// the receipt. The C driver independently checks the generation and ranges.
    private func withInstanceWrites(_ frame: RenderFrame, handle: OpaquePointer, lcd: Bool,
                                    surfaces: PreparedSurfaceDamage,
                                    draw: () throws -> Void) throws {
        reportPinned()
        guard !preparingPose, !frame.instances.isEmpty, frame.instances.count <= Int(Int32.max) else {
            resetManagedDamage()
            layerCache.discardPlan()
            try draw()
            return
        }
        if RenderFrameProfile.shared.pinned == true, !pinnedPrograms.forcedPreparationAttempted {
            pinnedPrograms.forcedPreparationAttempted = true
            preparePinned([.draw, .layer])
        }
        if rune_gl_prepare_instance_capacity(handle, frame.instances.count) != 0 {
            uploadStorageReplaced()
        }
        let receipt = rune_gl_instance_receipt(handle)
        let env = UploadEnvironment(frame, device: compositorDeviceKey.rawValue,
                                    bufferGen: receipt.generation, bufferSize: receipt.capacity, lcd: lcd,
                                    glyphTextureRows: glyphTextureRows)
        let promote = promoteUnitImages && usesBundledShaders && rune_gl_compact_allowed(handle) != 0
            && ShaderSourceRegistry.shared.override(named: "frame.frag") == nil
            && ShaderSourceRegistry.shared.override(named: "frame.vert") == nil
        let replaced = receipt.capacity / InstanceBytes.stride < frame.instances.count
            || (instanceBaseline != nil && (promote != promotedBaseline
                || instanceBaseline?.environment.matchesBuffer(env) != true))
        let keepShadow = compactGlyphs.recorder.isEnabled && (instanceBaseline == nil || instanceBaseline?.shadow != nil)
        var plan = InstanceWritePlan(previous: instanceBaseline, instances: frame.instances, stream: frame.instanceStream,
                                     environment: env, deviceChanged: replaced, strict: instanceStats.verify,
                                     keepShadow: keepShadow)
        let counts = SIMD2(max(1, glyphPages.meta.count), max(1, imagePages.meta.count))
        let rebatched = instanceBatches.prepare(frame.instances, counts: counts,
                                                diff: instanceBaseline == nil ? nil : plan.outcome)
        var accepted = false
        defer {
            if !accepted { instanceBatches.invalidate(); layerCache.discardPlan() }
            syncUploadGauge()
        }
        let ranges = instanceBatches.packed
        func drawBatched() throws {
            try ranges.withUnsafeBytes { bytes in
                _ = rune_gl_instance_batches(handle, bytes.bindMemory(to: UInt32.self).baseAddress,
                                             ranges.count, frame.instances.count)
                defer { _ = rune_gl_instance_batches(handle, nil, 0, 0) }
                try pinnedPrograms.withPrograms(handle: handle, kinds: instanceBatches.kinds,
                                                rebatched: rebatched, lcd: lcd) {
                    try withBackdropSchedule(frame, handle: handle, enabled: usesBundledShaders && !plan.baseline.flat) { packing in
                        let reuse = usesBundledShaders && instanceBatches.firstLayer != nil
                            && ShaderSourceRegistry.shared.override(named: "frame.frag") == nil
                            && ShaderSourceRegistry.shared.override(named: "frame.vert") == nil
                            && ShaderSourceRegistry.shared.override(named: "layer.frag") == nil
                        try layerCache.withTiles(frame, firstLayer: instanceBatches.firstLayer, handle: handle,
                                                 directImages: imageUploads.binding, reuse: reuse,
                                                 unchanged: surfaces.plan == .unchanged &&
                                                    plan.keepsLayerGeometry(previousCount: instanceBaseline?.count),
                                                 errorGeneration: gpuTracker.errorGeneration, shaderSource: shaderSource) {
                            try withHardwareDamage(frame, handle: handle, surfaces: surfaces, flat: plan.baseline.flat,
                                                   skipPrefix: plan.decision.skipped, packing: packing, draw: draw)
                        }
                    }
                }
            }
        }
        let covers = usesBundledShaders ? plan.baseline.occlusion.occludedBy : []
        let compact = try compactGlyphs.submit(
            handle: handle, instances: frame.instances, baseline: instanceBaseline, plan: plan,
            replaced: replaced || instanceBaseline == nil, bundled: usesBundledShaders,
            lcd: lcd && lcdOutlinesReady == true && frame.clearColor.w >= 1 && punchedSurfaces.isEmpty,
            wake: syncElementShaders ? nil : elementShaderWake,
            shaderSource: shaderSource
        ) { transfer in
            let spans = transfer.dirtyWithRepairs
            let full = spans.count == 1 && spans[0].count == frame.instances.count
            var pairs: [UInt32] = []
            if !full {
                pairs.reserveCapacity(spans.count * 2)
                for span in spans {
                    pairs.append(UInt32(span.lowerBound))
                    pairs.append(UInt32(span.count))
                }
            }
            try covers.withUnsafeBufferPointer { entries in
                rune_gl_instance_occlusion(handle, entries.baseAddress, entries.count)
                defer { rune_gl_instance_occlusion(handle, nil, 0) }
                try pairs.withUnsafeBufferPointer { words in
                    rune_gl_instance_spans(handle, full ? 0 : receipt.generation, words.baseAddress, words.count / 2)
                    defer { rune_gl_instance_spans(handle, 0, nil, 0) }
                    promotedUploadItems = 0
                    if promote && !transfer.wideWrites.isEmpty {
                        let hints = plan.scans(for: transfer.wideWrites)
                        imagePromotions.prepare(frame.instances, spans: transfer.wideWrites, scans: hints)
                        defer { imagePromotions.clear() }
                        if !imagePromotions.copies.isEmpty {
                            try imagePromotions.spans.withUnsafeBufferPointer { triples in
                                try imagePromotions.copies.withUnsafeBytes { bytes in
                                    let count = bytes.count / InstanceBytes.stride
                                    if rune_gl_image_promotions(handle, triples.baseAddress, triples.count / 3,
                                                                bytes.baseAddress, count, frame.instances.count) != 0 {
                                        promotedUploadItems = count
                                    }
                                    defer { _ = rune_gl_image_promotions(handle, nil, 0, nil, 0, 0) }
                                    try drawBatched()
                                }
                            }
                            return
                        }
                    }
                    try drawBatched()
                }
            }
        }
        let after = rune_gl_instance_receipt(handle)
        plan.spans = compact.wideWrites
        if after.generation == receipt.generation {
            // A present-only draw may have skipped uploads even when CPU bytes
            // changed under a clip. Publish only data already held by the GPU.
            guard compact.dirtyWithRepairs.isEmpty, compact.glyphWrites.isEmpty,
                  compact.styleWrites.isEmpty else { return }
        } else if after.partial == 0 && compact.dirtyWithRepairs != [frame.instances.indices] {
            plan.spans.removeAll(keepingCapacity: true)
            forEachWideWrite(frame.instances.indices, excluded: compact.next.wideSkipped) { plan.spans.append($0) }
            if plan.skippedTotal > 0 { plan.decision = .rejected(.deviceOrBufferChanged, checked: 0) }
        }
        plan.baseline.environment.bufferGen = after.generation
        plan.baseline.environment.bufferSize = after.capacity
        instanceBaseline = plan.baseline
        accepted = true
        promotedBaseline = promote
        compactGlyphs.state = compact.next
        compactGlyphs.recorder.recordUpload(instances: frame.instances, plan: plan, compact: compact)
        instanceStats.record(plan)
    }

    private struct PreparedGlyphPage0 {
        var atlas: R8Atlas
        var width: Int
        var height: Int
        var alreadyResidentOnGPU: Bool
        var revision: UInt64?
        var patch: GlyphAtlasPatch?
    }

    private func trimGlyphTextures(on handle: OpaquePointer) {
        for index in glyphTextureRows.pages.indices {
            let page = glyphTextureRows.pages[index]
            guard page.trimCandidate else { continue }
            let capacity = errorBuffer.count
            guard rune_gl_trim_glyph_page(handle, index, Int32(page.target), Int32(page.used),
                                           &errorBuffer, capacity) != 0 else { continue }
            // Only the unused tail was dropped. Preserve all sparse stamps,
            // fill prefixes and dense revisions for the shared prefix.
            glyphTextureRows.trimmed(index)
            if index == 0 { previousGlyphMeta?.height = page.target }
            if glyphPages.meta.indices.contains(index) { glyphPages.meta[index].height = page.target }
        }
    }

    /// The GL upload reads the row prefix directly from the original bytes.
    /// Keep the complete snapshot available to other renderers and captures.
    private func physicalPages(_ pages: [R8Atlas]) -> [R8Atlas] {
        var result = pages
        for index in pages.indices {
            let height = glyphTextureRows.height(index, limit: pages[index].height)
            if height != pages[index].height { result[index].height = height }
        }
        return result
    }

    private func forgetMaskPages() {
        sparseUploads.removeAll(keepingCapacity: true)
        filledPages.removeAll(keepingCapacity: true)
        glyphPages = GLResidentPages()
        previousGlyphs = nil
        previousGlyphMeta = nil
    }

    /// Direct draws can use outlines while resting glyphs sample this device's filled R8 pages.
    /// A different store, page recycle or replay of an older snapshot reloads the page.
    private func prepareGlyphs(_ frame: RenderFrame, on handle: OpaquePointer) throws -> PreparedGlyphPage0 {
        let prior = glyphTextureRows.pages
        glyphTextureRows.prepare(frame)
        for index in glyphTextureRows.pages.indices where prior.indices.contains(index) {
            let page = glyphTextureRows.pages[index]
            if prior[index].height != page.height || prior[index].width != page.width {
                // A larger page requires re-uploading bitmap slots and
                // replaying all analytic fills on this page only.
                sparseUploads.removeValue(forKey: index)
                filledPages.removeValue(forKey: index)
            }
        }
        let plans: [OutlineMaskPlan?] = frame.glyphPageFills.isEmpty ? frame.maskFills.map { [$0] } ?? [] : frame.glyphPageFills
        let hasFills = plans.contains(where: { $0 != nil })
        var sparse: [Int: SparseMaskSnapshot] = [:]
        if frame.baseGlyphPages.isEmpty {
            sparse[0] = frame.baseGlyphAtlas.sparseMasks
        } else {
            for (page, base) in frame.baseGlyphPages.enumerated() {
                if let source = base.sparseMasks { sparse[page] = source }
            }
        }
        if !maskFillsRefused, hasFills || !sparse.isEmpty, !hasFills || rune_gl_outline_eligible(handle) != 0 {
            do {
                // A promoted shelf already contains these masks. Discard its
                // old curve prefix without resetting the texture or its peers.
                for (page, source) in sparse where source.preserves(sparseUploads[page]) {
                    filledPages.removeValue(forKey: page)
                }
                if filledPages.keys.contains(where: { !plans.indices.contains($0) || plans[$0] == nil })
                    || sparseUploads.keys.contains(where: { sparse[$0] == nil }) {
                    forgetMaskPages()
                }
                try Self.preparePages(physicalPages(frame.baseGlyphPages), channels: 1, revisions: frame.rawGlyphPageRevisions,
                                      patches: frame.rawGlyphPagePatches, maskFills: plans, sparse: sparse,
                                      on: handle, cache: &glyphPages, error: &errorBuffer)
                for (page, source) in sparse {
                    let plan = plans.indices.contains(page) ? plans[page] : nil
                    try prepareSparseGlyphs(source, page: page, plan: plan,
                                            subpixelGeometry: frame.subpixelGeometry, on: handle)
                }
                var residentPage0 = sparse[0].map { SIMD2($0.width, $0.height) }
                for (page, plan) in plans.enumerated() {
                    guard let plan else { continue }
                    var patch: GlyphAtlasPatch?
                    if frame.rawGlyphPageRevisions.indices.contains(page), frame.rawGlyphPageRevisions[page] == plan.baseGeneration,
                       frame.rawGlyphPagePatches.indices.contains(page) {
                        patch = frame.rawGlyphPagePatches[page]
                    }
                    try fillMasks(plan, page: page, patch: patch, subpixelGeometry: frame.subpixelGeometry, on: handle)
                    if !retainCPUForHandover { plan.receipt.acknowledge() }
                    sparseUploads[page]?.promoted = plan.receipt
                    if page == 0 { residentPage0 = SIMD2(plan.base.width, plan.base.height) }
                }
                if let size = residentPage0 {
                    // Only the dimensions are needed after a direct texture write.
                    previousGlyphs = nil
                    let height = glyphTextureRows.height(0, limit: size.y)
                    previousGlyphMeta = GLPage0Meta(width: size.x, height: height, revision: nil, srgb: false)
                    return PreparedGlyphPage0(atlas: Self.emptyGlyphPage, width: size.x,
                                              height: height, alreadyResidentOnGPU: true,
                                              revision: nil, patch: nil)
                }
                let base0 = frame.baseGlyphPages.first ?? frame.baseGlyphAtlas
                let empty = base0.texelCount == 0
                let resolved = empty ? Self.emptyGlyphPage : base0
                return PreparedGlyphPage0(atlas: resolved, width: resolved.width, height: glyphTextureRows.height(0, limit: resolved.height),
                                          alreadyResidentOnGPU: false,
                                          revision: empty ? nil : frame.rawGlyphPageRevisions.first,
                                          patch: empty ? nil : (frame.rawGlyphPagePatches.first ?? nil))
            } catch {
                maskFillsRefused = true
                forgetMaskPages()
                RuneStandardIO.error("Rune GPU glyph masks use the CPU fallback on \(adapter): \(error)\n")
            }
        }
        if !filledPages.isEmpty || !sparseUploads.isEmpty { forgetMaskPages() }
        let materialized = physicalPages(frame.glyphPages)
        try Self.preparePages(materialized, channels: 1, revisions: frame.glyphPageRevisions,
                              patches: frame.glyphPagePatches, on: handle, cache: &glyphPages, error: &errorBuffer)
        let mat0 = materialized.first ?? frame.glyphs
        let empty = mat0.texelCount == 0
        let resolved = empty ? Self.emptyGlyphPage : mat0
        return PreparedGlyphPage0(atlas: resolved, width: resolved.width, height: glyphTextureRows.height(0, limit: resolved.height),
                                  alreadyResidentOnGPU: false,
                                  revision: empty ? nil : frame.glyphPageRevisions.first,
                                  patch: empty ? nil : (frame.glyphPagePatches.first ?? nil))
    }

    private func prepareMaskProgram(unitWindfoil: Bool, on handle: OpaquePointer) -> Bool {
        if usesBundledShaders && maskPrograms[unitWindfoil] == nil {
            maskPrograms[unitWindfoil] = false
            if let vertex = try? shaderSource("frame.vert"), let curves = try? shaderSource("outline.frag"),
               let mask = try? shaderSource("outline_mask.frag") {
                var error = [CChar](repeating: 0, count: 512)
                let capacity = error.count
                let profile = unitWindfoil ? "#define RUNE_UNIT_WINFOIL 1\n" : ""
                maskPrograms[unitWindfoil] = rune_gl_configure_mask_fill(handle, vertex, profile + curves + "\n" + mask,
                                                                       unitWindfoil ? 1 : 0, &error, capacity) != 0
            }
        }
        return maskPrograms[unitWindfoil] == true || (!unitWindfoil && prepareOutlineText(lcd: false).outlines)
    }

    /// A sparse frame owns the packed CPU masks. Analytic fills occupy other
    /// slots on the same R8 surface. Reset both together when rewinding a frame.
    private func prepareSparseGlyphs(_ source: SparseMaskSnapshot, page: Int, plan: OutlineMaskPlan?,
                                     subpixelGeometry: RenderSubpixelGeometry, on handle: OpaquePointer) throws {
        var previous = sparseUploads[page]
        if let plan, let filled = filledPages[page],
           filled.prefix(of: plan, subpixelGeometry: subpixelGeometry) == nil {
            previous = nil
        }
        if previous == source.stamp { return }
        let capacity = errorBuffer.count
        if source.needsReset(since: previous) {
            filledPages.removeValue(forKey: page)
            let height = glyphTextureRows.height(page, limit: source.height)
            guard rune_gl_reset_glyph_page(handle, page, Int32(source.width), Int32(height),
                                           &errorBuffer, capacity) != 0 else {
                throw RenderError(Self.message(errorBuffer))
            }
        }
        defer {
            if sparseUploadScratch.capacity > 1 << 20 { sparseUploadScratch = [] }
        }
        try source.upload(since: previous, scratch: &sparseUploadScratch) { rect, bytes in
            guard rune_gl_upload_glyph_slot(handle, page, Int32(rect.x), Int32(rect.y), Int32(rect.z), Int32(rect.w),
                                            bytes.bindMemory(to: UInt8.self).baseAddress, &errorBuffer, capacity) != 0 else {
                throw RenderError(Self.message(errorBuffer))
            }
            sparseMaskUploadBytes &+= bytes.count
        }
        sparseUploads[page] = source.stamp
        if !retainCPUForHandover { source.stamp.acknowledge() }
    }

    private func fillMasks(_ plan: OutlineMaskPlan, page: Int, patch: GlyphAtlasPatch?,
                           subpixelGeometry: RenderSubpixelGeometry, on handle: OpaquePointer) throws {
        let resident = filledPages[page]
        var prefix = resident?.prefix(of: plan, subpixelGeometry: subpixelGeometry)
        let sameBase = resident?.baseGeneration == plan.baseGeneration
        if sameBase, prefix == plan.fills.count { return }
        var jobs: [RenderInstance] = []
        var unitWindfoil = usesBundledShaders
        func enqueue(_ item: QueuedOutlineFill) {
            if unitWindfoil { unitWindfoil = item.isUnitWindfoil(in: plan.curves) }
            jobs.append(item.instance)
        }
        var error = [CChar](repeating: 0, count: 512)
        let width = Int32(plan.base.width), height = Int32(glyphTextureRows.height(page, limit: plan.base.height))
        let sparse = sparseUploads[page] != nil
        if !sameBase && !sparse {
            if let retained = prefix, let patch, patch.fromRevision == resident?.baseGeneration {
                // An upload may replace already-filled masks inside its bounding rectangle.
                let ok = plan.base.texels.withUnsafeBufferPointer {
                    Self.patchRegion(on: handle, channels: 1, page: page, width: width, height: height,
                                     patch: patch, current: $0, error: &error)
                }
                guard ok else { throw RenderError(Self.message(error)) }
                for item in plan.fills.prefix(retained) where item.overlaps(patch.edges, in: plan.base) { enqueue(item) }
            } else {
                prefix = nil
            }
        }
        for item in plan.fills.dropFirst(prefix ?? 0) { enqueue(item) }
        if prefix == nil || !jobs.isEmpty {
            let simple = unitWindfoil && prepareMaskProgram(unitWindfoil: true, on: handle)
            guard simple || prepareMaskProgram(unitWindfoil: false, on: handle) else {
                throw RenderError("GPU glyph mask pipeline unavailable")
            }
            try uploadOutlines(plan.curves, on: handle)
            let capacity = error.count
            let ok = jobs.withUnsafeBytes { instances in
                func submit(_ base: UnsafePointer<UInt8>?) -> Int32 {
                    rune_gl_fill_outline_masks_for_profile(handle, page, width, height, base,
                                                           instances.baseAddress, jobs.count, simple ? 1 : 0, &error, capacity)
                }
                if sparse || prefix != nil { return submit(nil) }
                return plan.base.texels.withUnsafeBufferPointer { submit($0.baseAddress) }
            }
            guard ok != 0 else { throw RenderError(Self.message(error)) }
            gpuMaskFillCount += jobs.count
        }
        filledPages[page] = FilledPage(plan, subpixelGeometry: subpixelGeometry)
    }

    /// Retain lightweight metadata for revision-tracked frames (preserving unique CoW
    /// storage in the producer atlas) and retain immutable snapshots only for untracked callers.
    private static func preparePages<Page: GLAtlasPage>(
        _ pages: [Page], channels: Int32, revisions: [UInt64] = [], patches: [ImageAtlasPatch?] = [],
        maskFills: [OutlineMaskPlan?] = [], sparse: [Int: SparseMaskSnapshot] = [:],
        srgb: Bool = true, on handle: OpaquePointer, cache: inout GLResidentPages<Page>,
        error: inout [CChar]
    ) throws {
        let tracked = !revisions.isEmpty && revisions.count == pages.count
        if cache.srgb == srgb {
            if tracked, cache.meta.count == pages.count {
                var allMatch = true
                for index in pages.indices.dropFirst() {
                    if sparse[index] != nil || (maskFills.indices.contains(index) && maskFills[index] != nil) { continue }
                    let page = pages[index]
                    let resident = cache.meta[index]
                    if resident.empty != (page.texelCount == 0) || resident.width != page.width ||
                       resident.height != page.height || resident.revision != revisions[index] {
                        allMatch = false
                        break
                    }
                }
                if allMatch {
                    cache.pages = nil
                    if !pages.isEmpty {
                        cache.meta[0] = GLPageMeta(width: pages[0].width, height: pages[0].height,
                                                   empty: pages[0].texelCount == 0, revision: revisions[0])
                    }
                    return
                }
            } else if !tracked, let previous = cache.pages, previous.count == pages.count,
                      previous.withUnsafeBufferPointer({ old in
                          pages.withUnsafeBufferPointer { old.baseAddress == $0.baseAddress }
                      }) {
                return
            }
        }
        let capacity = error.count
        error[0] = 0
        let oldPages = cache.srgb == srgb ? cache.pages : nil
        let oldMeta = cache.srgb == srgb ? cache.meta : []
        let oldCount = cache.srgb == srgb ? (oldPages?.count ?? oldMeta.count) : -1
        // A failed later page must cause a full retry, including any pages already uploaded.
        cache.pages = nil
        cache.meta.removeAll(keepingCapacity: true)
        cache.srgb = nil
        if oldCount != pages.count {
            guard rune_gl_atlas_page_count(handle, channels, pages.count, &error, capacity) != 0 else {
                throw RenderError(Self.message(error))
            }
        }
        for index in pages.indices.dropFirst() {
            if sparse[index] != nil || (maskFills.indices.contains(index) && maskFills[index] != nil) { continue }
            let page = pages[index]
            let prevMeta: GLPageMeta? = oldMeta.indices.contains(index) ? oldMeta[index] : nil
            let prevPage: Page? = oldPages.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            let prevEmpty = prevMeta?.empty ?? prevPage.map({ $0.texelCount == 0 }) ?? false
            if (page.texelCount == 0) {
                if prevEmpty { continue }
                guard rune_gl_upload_atlas_page(handle, channels, index, 0, 0, srgb ? 1 : 0, nil, nil, &error, capacity) != 0 else {
                    throw RenderError(Self.message(error))
                }
                continue
            }
            let rev: UInt64? = tracked ? revisions[index] : nil
            let prevWidth = prevMeta?.width ?? prevPage?.width ?? 0
            let prevHeight = prevMeta?.height ?? prevPage?.height ?? 0
            let sameResident = (prevMeta != nil || prevPage != nil) && !prevEmpty &&
                prevWidth == page.width && prevHeight == page.height
            if sameResident, let rev, let prevRev = prevMeta?.revision, prevRev == rev {
                continue
            }
            if channels == 4, srgb, let source = (page as? RGBA8Atlas)?.sparseImages {
                let incremental = sameResident && patches.indices.contains(index) && patches[index] != nil
                    && patches[index]?.fromRevision == prevMeta?.revision
                try ImagePageGL(handle).upload(source, page: index, incremental: incremental)
                continue
            }
            let result = page.texels.withUnsafeBufferPointer { pixels in
                if sameResident {
                    if patches.indices.contains(index), let patch = patches[index],
                       let prevRev = prevMeta?.revision, patch.fromRevision == prevRev {
                        return Self.patchRegion(on: handle, channels: channels, page: index, width: Int32(page.width), height: Int32(page.height),
                                                patch: patch, current: pixels, error: &error)
                    }
                    if let prevPage, prevPage.texelCount > 0 {
                        return prevPage.texels.withUnsafeBufferPointer { before in
                            if before.baseAddress == pixels.baseAddress { return true }
                            return rune_gl_upload_atlas_page(handle, channels, index, Int32(page.width), Int32(page.height), srgb ? 1 : 0,
                                                             before.baseAddress, pixels.baseAddress, &error, capacity) != 0
                        }
                    }
                }
                return rune_gl_upload_atlas_page(handle, channels, index, Int32(page.width), Int32(page.height), srgb ? 1 : 0,
                                                 nil, pixels.baseAddress, &error, capacity) != 0
            }
            guard result else { throw RenderError(Self.message(error)) }
        }
        cache.meta.reserveCapacity(pages.count)
        for index in pages.indices {
            let page = pages[index]
            let isMasked = sparse[index] != nil || (maskFills.indices.contains(index) && maskFills[index] != nil)
            cache.meta.append(GLPageMeta(width: page.width, height: page.height,
                                         empty: (page.texelCount == 0),
                                         revision: (tracked && !isMasked) ? revisions[index] : nil))
        }
        cache.pages = tracked ? nil : pages
        cache.srgb = srgb
    }

    private static func patchRegion(on handle: OpaquePointer, channels: Int32, page: Int, width: Int32, height: Int32,
                                    patch: ImageAtlasPatch, current: UnsafeBufferPointer<UInt8>, error: inout [CChar]) -> Bool {
        var rect = patch.edges
        // A full atlas resend names the logical page, including its clear
        // tail. Keep an existing texture when only the prefix is allocated.
        if channels == 1 { rect.w = min(rect.w, Int(height)) }
        guard rect.x >= 0, rect.y >= 0, rect.z <= Int(width), rect.w <= Int(height),
              rect.x < rect.z, rect.y < rect.w else { return false }
        let capacity = error.count
        return rune_gl_patch_atlas_region(handle, channels, page, width, height, Int32(rect.x), Int32(rect.y),
                                          Int32(rect.z), Int32(rect.w), current.baseAddress, &error, capacity) != 0
    }

    private static func patchAtlas(
        on handle: OpaquePointer, channels: Int32, width: Int32, height: Int32,
        previous: [UInt8]?, current: UnsafeBufferPointer<UInt8>, patch: ImageAtlasPatch? = nil, error: inout [CChar]
    ) -> Bool {
        if let patch {
            return patchRegion(on: handle, channels: channels, page: 0, width: width, height: height, patch: patch, current: current, error: &error)
        }
        guard let previous else { return true } // Allocated or resized in the render call, or revision-matched.
        let capacity = error.count
        return previous.withUnsafeBufferPointer { old in
            if old.baseAddress == current.baseAddress { return true }
            return rune_gl_patch_atlas(handle, channels, width, height, old.baseAddress,
                                       current.baseAddress, &error, capacity) != 0
        }
    }

    private func prepareSurfaces(_ surfaces: [SurfaceDraw], width: Int, height: Int,
                                 srgbBlend: Bool, on handle: OpaquePointer) throws -> [RuneGLSurfaceDraw] {
        if nativeSurfaces == nil, !surfaces.isEmpty {
            nativeSurfaces = try PortableGLSurfaces(handle: handle, resolver: resolver, shaderSource: shaderSource)
        }
        return try nativeSurfaces?.prepare(surfaces, srgbBlend: srgbBlend,
                                                     punched: supportsSurfacePunch ? punchedSurfaces : [],
                                                     viewport: (UInt32(clamping: width), UInt32(clamping: height))) ?? []
    }

    private func submit<Instance>(width: Int, height: Int, clear: SIMD4<Float>, srgbBlend: Bool,
                                  glyphs glyphAtlas: R8Atlas, glyphWidthOverride: Int? = nil,
                                  glyphHeightOverride: Int? = nil, glyphAlreadyResident: Bool = false,
                                  images imageAtlas: RGBA8Atlas,
                                  instances: [Instance], surfaces: [SurfaceDraw], production: Bool,
                                  preparedSurfaces: [RuneGLSurfaceDraw]? = nil,
                                  glyphRevision: UInt64? = nil, glyphPatch: ImageAtlasPatch? = nil,
                                  imageRevision: UInt64? = nil, imagePatch: ImageAtlasPatch? = nil) throws {
        guard let handle else { throw RenderError("Rune GL renderer is closed") }
        let gWidth = glyphWidthOverride ?? glyphAtlas.width
        let gHeight = glyphHeightOverride ?? glyphAtlas.height
        let resident = production && imageUploads.binding
        let imageSize = resident ? imageUploads.firstSize : SIMD2(imageAtlas.width, imageAtlas.height)
        guard let glyphWidth = Int32(exactly: gWidth),
              let glyphHeight = Int32(exactly: gHeight),
              let imageWidth = Int32(exactly: imageSize.x),
              let imageHeight = Int32(exactly: imageSize.y) else {
            throw RenderError("Rune atlas dimensions exceed the GL texture dimensions")
        }

        let placements = try preparedSurfaces ?? prepareSurfaces(surfaces, width: width, height: height,
                                                                  srgbBlend: srgbBlend, on: handle)
        let imageSRGB = production ? !plainImagePages : !srgbBlend

        let glyphFullUpload: Bool
        let trustedGlyphPatch: ImageAtlasPatch?
        let oldGlyphs: [UInt8]?
        if glyphAlreadyResident {
            glyphFullUpload = false
            trustedGlyphPatch = nil
            oldGlyphs = nil
        } else if let prev = previousGlyphMeta, prev.width == gWidth, prev.height == gHeight, !prev.srgb {
            if let rev = glyphRevision, let prevRev = prev.revision, rev == prevRev {
                glyphFullUpload = false
                trustedGlyphPatch = nil
                oldGlyphs = nil
            } else if let patch = glyphPatch, let prevRev = prev.revision, patch.fromRevision == prevRev {
                glyphFullUpload = false
                trustedGlyphPatch = patch
                oldGlyphs = nil
            } else if let old = previousGlyphs, old.width == gWidth, old.height == gHeight {
                glyphFullUpload = false
                trustedGlyphPatch = nil
                oldGlyphs = old.texels
            } else {
                glyphFullUpload = true
                trustedGlyphPatch = nil
                oldGlyphs = nil
            }
        } else {
            glyphFullUpload = true
            trustedGlyphPatch = nil
            oldGlyphs = nil
        }

        let imageFullUpload: Bool
        let trustedPatch: ImageAtlasPatch?
        let oldImages: [UInt8]?
        if resident {
            imageFullUpload = false
            trustedPatch = nil
            oldImages = nil
        } else if let prev = previousImageMeta, prev.width == imageAtlas.width, prev.height == imageAtlas.height, prev.srgb == imageSRGB {
            if let rev = imageRevision, let prevRev = prev.revision, rev == prevRev {
                imageFullUpload = false
                trustedPatch = nil
                oldImages = nil
            } else if let patch = imagePatch, let prevRev = prev.revision, patch.fromRevision == prevRev {
                imageFullUpload = false
                trustedPatch = patch
                oldImages = nil
            } else if let old = previousImages, old.width == imageAtlas.width, old.height == imageAtlas.height {
                imageFullUpload = false
                trustedPatch = nil
                oldImages = old.texels
            } else {
                imageFullUpload = true
                trustedPatch = nil
                oldImages = nil
            }
        } else {
            imageFullUpload = true
            trustedPatch = nil
            oldImages = nil
        }

        let sparseImage = production && !resident ? imageAtlas.sparseImages : nil
        let changes = imageFullUpload || trustedPatch != nil || oldImages != nil
        if let sparseImage, changes {
            do {
                try ImagePageGL(handle).upload(sparseImage, page: 0, incremental: trustedPatch != nil)
            } catch {
                forgetAtlasSnapshots()
                throw error
            }
        }
        let staged = sparseImage == nil && changes ? imageAtlas.texels : []
        let capacity = errorBuffer.count
        errorBuffer[0] = 0
        let render = production ? rune_gl_render_frame : rune_gl_render_surfaces
        let result = instances.withUnsafeBytes { raw in
            placements.withUnsafeBufferPointer { draws in
                glyphAtlas.texels.withUnsafeBufferPointer { glyphs in
                    staged.withUnsafeBufferPointer { images in
                        guard Self.patchAtlas(on: handle, channels: 1, width: glyphWidth, height: glyphHeight,
                                              previous: oldGlyphs, current: glyphs, patch: trustedGlyphPatch, error: &errorBuffer),
                              sparseImage != nil || Self.patchAtlas(on: handle, channels: 4, width: imageWidth, height: imageHeight,
                                              previous: oldImages, current: images, patch: trustedPatch, error: &errorBuffer) else { return Int32(0) }
                        return withUnsafeBytes(of: clear) { color in
                            nativeImageViews.withUnsafeBufferPointer { views in
                                if production && !views.isEmpty {
                                    rune_gl_frame_image_views(handle, views.baseAddress, views.count)
                                }
                                defer {
                                    if production && !views.isEmpty { rune_gl_frame_image_views(handle, nil, 0) }
                                }
                                return render(handle, Int32(width), Int32(height),
                                              color.bindMemory(to: Float.self).baseAddress, srgbBlend ? 1 : 0,
                                              raw.baseAddress, instances.count,
                                              glyphFullUpload ? glyphs.baseAddress : nil, glyphWidth, glyphHeight,
                                              imageFullUpload && sparseImage == nil ? images.baseAddress : nil,
                                              imageWidth, imageHeight, draws.baseAddress, draws.count, &errorBuffer, capacity)
                            }
                        }
                    }
                }
            }
        }
        guard result != 0 else {
            forgetAtlasSnapshots()
            throw RenderError(Self.message(errorBuffer))
        }
        recordTargetUse(width: width, height: height, srgbBlend: srgbBlend, handle: handle)
        nativeSurfaces?.didSubmit()
        nativeSurfaces?.markFrameCommitted()
        if !glyphAlreadyResident {
            previousGlyphMeta = GLPage0Meta(width: gWidth, height: gHeight, revision: glyphRevision, srgb: false)
            previousGlyphs = glyphRevision == nil ? glyphAtlas : nil
        }
        if !resident {
            previousImageMeta = GLPage0Meta(width: imageAtlas.width, height: imageAtlas.height, revision: imageRevision, srgb: imageSRGB)
            previousImages = imageRevision == nil ? imageAtlas : nil
        }
    }

    #if os(Linux) || os(Android)
    var needsSurfaceCompletionPoll: Bool {
        #if !canImport(Metal)
        if compositorImporter?.hasPendingCompletions == true { return true }
        #endif
        return nativeSurfaces?.needsCompletionPoll == true
    }
    func pollSurfaceCompletions() -> Bool {
        let native = nativeSurfaces?.pollCompletions() == true
        #if !canImport(Metal)
        if compositorImporter?.pollCompletions() == true { return true }
        #endif
        return native
    }
    #endif

    #if os(Windows) || os(Linux)
    /// Retain pipeline, buffer and texture capacities, but no warm image
    /// may satisfy a residency, atlas or damage query on the first swap.
    func finishWarmFrame() {
        resetManagedDamage()
        releaseDamageCopy()
        forgetAtlasSnapshots()
        if let handle { rune_gl_layer_cache_clear(handle) }
    }
    #endif

    private func forgetExternalImages(_ handle: OpaquePointer) {
        guard imageUploads.populated else { return }
        imageUploads.forget()
        publishImagePages(handle, changed: true)
    }

    /// Invalidate cached layers sampling a rewritten page. Only a verified,
    /// same-layout sparse update may reuse the retained root.
    func publishImagePages(_ handle: OpaquePointer, changed: Bool, resetting: Bool = false) {
        if changed {
            if resetting || !imageUploads.mayRetainTarget { releaseDamageCopy() }
            let pages = resetting || !imageUploads.populated ? nil : imageUploads.changedPages
            layerCache.invalidateImages(pages, handle: handle)
        }
        previousImages = nil
        guard imageUploads.populated else {
            previousImageMeta = nil
            imagePages = GLResidentPages()
            return
        }
        let size = imageUploads.firstSize
        previousImageMeta = GLPage0Meta(width: size.x, height: size.y, revision: nil, srgb: true)
        imagePages.srgb = true
        imagePages.pages = nil
        func meta(_ size: SIMD2<Int>?) -> GLPageMeta {
            GLPageMeta(width: size?.x ?? 1, height: size?.y ?? 1, empty: size == nil, revision: nil)
        }
        if resetting || imagePages.meta.count != imageUploads.pages.count {
            imagePages.meta = imageUploads.pages.map(meta)
        } else {
            for i in imageUploads.changedPages where imagePages.meta.indices.contains(i) {
                imagePages.meta[i] = meta(imageUploads.pages[i])
            }
        }
    }

    private func forgetAtlasSnapshots(keepingImages: Bool = false) {
        if !keepingImages {
            imageUploads.forget()
            nativeImageBindings?.clear()
            nativeImageViews = []
            imagePages = GLResidentPages()
            previousImages = nil
            previousImageMeta = nil
        }
        gpuPose.disarm()
        instanceBaseline = nil
        instanceBatches = InstanceBatchTables(glBindings: true)
        imagePromotions.trim()
        sparseUploadScratch = []
        syncUploadGauge()
        compactGlyphs.state = nil
        glyphTextureRows = GlyphTextureRows()
        sparseUploads.removeAll()
        sparseUploadScratch.removeAll()
        filledPages.removeAll()
        glyphPages = GLResidentPages()
        previousGlyphs = nil
        previousGlyphMeta = nil
    }

    /// Re-reads GLSL shaders via `shaderSource` (falling back to `ShaderSourceRegistry.shared`
    /// overrides if present) and atomically replaces active GL programs, flushing cached layers
    /// and mask pages. Active programs remain intact if any shader fails to compile.
    func reloadShaders() throws {
        defer { syncProgramMemory() }
        disarmPose()
        guard let handle else { throw RenderError("Rune GL renderer is closed") }
        func load(_ name: String) throws -> String {
            if let override = ShaderSourceRegistry.shared.override(named: name) {
                return override
            }
            return try shaderSource(name)
        }
        var error = [CChar](repeating: 0, count: 2048)
        let capacity = error.count
        if frameProgramReady {
            let vert = try load("frame.vert")
            let frag = try load("frame.frag")
            let fullscreen = try load("fullscreen.vert")
            let blur = try load("frame_blur.frag")
            guard rune_gl_configure_frame(handle, vert, frag, fullscreen, blur, &error, capacity) != 0 else {
                throw RenderError(Self.message(error))
            }
            compactGlyphs.forgetProgram()
            pinnedPrograms.forgetPrograms()
            instanceBaseline = nil
            syncUploadGauge()
            if let common = try? load("common_frame.frag") {
                _ = rune_gl_configure_common_frame(handle, vert, common, &error, capacity)
            }
        }
        if usesBundledShaders, let fullscreen = try? load("fullscreen.vert"), let layer = try? load("layer.frag") {
            _ = rune_gl_configure_present(handle, fullscreen, "#define RUNE_ROOT_PASS 1\n" + layer, &error, capacity)
        }
        if referenceProgramReady {
            let vert = try load("rune.vert")
            let frag = try load("rune.frag")
            guard rune_gl_configure_reference(handle, vert, frag, &error, capacity) != 0 else {
                throw RenderError(Self.message(error))
            }
        }
        maskPrograms.removeAll(keepingCapacity: true)
        rune_gl_cancel_subpixel(handle)
        subpixelCheck = nil
        grayscaleOutlinesReady = nil
        lcdOutlinesReady = nil
        maskFillsRefused = false
        uploadedOutline = nil
        forgetMaskPages()
        rune_gl_layer_cache_clear(handle)
        layerCache.synchronize(handle)
    }

    #if !canImport(Metal)
    private(set) lazy var deviceAccess = OpenGLDeviceAccess(self)
    #endif

    func close() {
        releaseGpuTimer()
        loopPixelCheck?.release(current: handle)
        scaledCrop?.release(current: true)
        scaledCrop = nil
        scaledRenderer?.close()
        scaledRenderer = nil
        #if canImport(CRuneOffscreenGL)
        finishSubtreeReadbacks(current: true, reason: "window closed")
        #endif
        if let handle {
            gpuTracker.markCleanDrop()
            closeImageWriter(current: true)
            #if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
            OpenGLWarmup.shared.detach(compositorDeviceKey)
            #endif
            layerCache.unbind()
            elementShaderCache?.close(on: handle)
            elementShaderCache = nil
            elementShaderWake = nil
            subpixelCheck = nil
            compactGlyphs.forgetProgram()
            nativeSurfaces?.close()
            nativeSurfaces = nil
            #if !canImport(Metal)
            compositorImporter = nil
            #endif
            forgetAtlasSnapshots()
            forgetFrameDamage()
            rune_gl_destroy(handle)
            #if os(Linux) || os(Android) || os(Windows)
            GLProgramCache.shared.releaseIdle()
            #endif
            self.handle = nil
            syncProgramMemory()
        }
    }

    /// Releases host allocations when the owning context has been lost and cannot be made current.
    func abandon() {
        gpuFrameTimer?.close(current: false)
        gpuFrameTimer = nil
        loopPixelCheck?.release(current: nil)
        scaledCrop?.release(current: false)
        scaledCrop = nil
        scaledRenderer?.abandon()
        scaledRenderer = nil
        #if canImport(CRuneOffscreenGL)
        finishSubtreeReadbacks(current: false, reason: "GPU device lost")
        #endif
        if handle != nil { gpuTracker.markLost(reason: "OpenGL context unavailable") }
        closeImageWriter(current: false)
        if let handle {
            #if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
            OpenGLWarmup.shared.detach(compositorDeviceKey)
            #endif
            layerCache.unbind()
            elementShaderCache?.close(on: nil)
            elementShaderCache = nil
            elementShaderWake = nil
            subpixelCheck = nil
            compactGlyphs.forgetProgram()
            nativeSurfaces?.abandon()
            nativeSurfaces = nil
            #if !canImport(Metal)
            compositorImporter?.abandon()
            compositorImporter = nil
            #endif
            forgetAtlasSnapshots()
            forgetFrameDamage()
            rune_gl_abandon(handle)
            #if os(Linux) || os(Android) || os(Windows)
            GLProgramCache.shared.releaseIdle()
            #endif
            self.handle = nil
            syncProgramMemory()
        }
    }

    var elementShaderCache: PortableGLElementShaders?
    var elementShaderWake: Waker?
    var syncElementShaders = false
    private(set) var subpixelCheck: OutlineDriverCheck?
    private(set) var wholeFramesReason: String?

    /// A new adapter can change whether the host accepts partial redraws.
    /// Never reuse damage history from the previous presentation policy.
    func setWholeFramesReason(_ reason: String?) {
        guard wholeFramesReason != reason else { return }
        wholeFramesReason = reason
        forgetFrameDamage()
        if frameProgramReady, let handle {
            rune_gl_enable_frame_damage(handle, usesBundledShaders && reason == nil ? 1 : 0)
        }
    }

    deinit { close() }

    var loopPixelCheck = LoopPixelMonitor.configured().map(GLLoopPixelCheck.init)

    var replayGate = RetainedReplayGate()
}

extension PortableGLRenderer: PoseRenderer {
    func poseResourcesMatch(_ layout: ArmedGpuLayout) -> Bool {
        guard let handle else { return false }
        return rune_gl_pose_armed(handle, Int32(layout.viewport.x), Int32(layout.viewport.y),
                                  layout.srgbBlend ? 1 : 0) != 0
    }

    func preparePoseResources(_ input: PoseArmInput) -> UInt64? {
        guard let handle, usesBundledShaders else { return nil }
        do {
            try prepareFrameProgram()
            guard rune_gl_prepare_pose(handle, input.plan.prefixEnd, input.plan.retainedEnd,
                                       input.plan.totalInstances) != 0 else { return nil }
            preparingPose = true
            defer { preparingPose = false; syncUploadGauge() }
            instanceBaseline = nil
            compactGlyphs.state = nil
            try drawFrameContents(input.frame)
            guard rune_gl_pose_armed(handle, Int32(input.viewport.x), Int32(input.viewport.y),
                                     input.frame.srgbBlend ? 1 : 0) != 0 else { return nil }
            return input.frame.srgbBlend ? 1 : 2
        } catch {
            return nil
        }
    }

    func releasePoseResources() {
        if let handle { rune_gl_disarm_pose(handle) }
        instanceBaseline = nil
        syncUploadGauge()
    }

    func drawPoseOnlyWithStats(_ plan: PosePlan, clear: SIMD4<Float>? = nil) -> PoseSubmit? {
        guard let handle, let frame = gpuPose.frame, isPoseArmed(),
              let writes = gpuPose.writes(plan) else { return nil }
        let pin = frame.pinImagesForSubmit()
        defer { withExtendedLifetime(pin) {} }
        var color = clear ?? frame.clearColor
        if color.w > 0 { color = SIMD4(color.x / color.w, color.y / color.w, color.z / color.w, color.w) }
        let cleared = writes.maySkipGround && canSkipGround(frame, clear: color, handle: handle)
        if cleared { rune_gl_frame_ground(handle, 1) }
        defer { if cleared { rune_gl_frame_ground(handle, 0) } }
        var slots = SIMD2<UInt32>.zero
        var patches = (RenderInstance.zero, RenderInstance.zero)
        var count = 0
        writes.forEachChrome { chrome in
            slots[count] = chrome.slot
            if count == 0 { patches.0 = chrome.instance } else { patches.1 = chrome.instance }
            count += 1
        }
        let capacity = errorBuffer.count
        let success = withUnsafeBytes(of: color) { clearBytes in
            withUnsafeBytes(of: plan.projection) { projection in
                withUnsafeBytes(of: plan.scissorPx) { scissor in
                    withUnsafeBytes(of: slots) { slotBytes in
                        withUnsafeBytes(of: patches) { patchBytes in
                            rune_gl_draw_pose(
                                handle, clearBytes.bindMemory(to: Float.self).baseAddress,
                                projection.bindMemory(to: Float.self).baseAddress,
                                scissor.bindMemory(to: UInt32.self).baseAddress,
                                slotBytes.bindMemory(to: UInt32.self).baseAddress,
                                patchBytes.baseAddress, count, &errorBuffer, capacity)
                        }
                    }
                }
            }
        }
        guard success != 0 else { disarmPose(); return nil }
        layerCache.synchronize(handle)
        return gpuPose.didSubmit(writes)
    }

    @discardableResult
    func drawPoseOnly(_ plan: PosePlan, clear: SIMD4<Float>? = nil) -> Bool {
        drawPoseOnlyWithStats(plan, clear: clear) != nil
    }

    func tryDrawStagedPoseOnlyWithStats(_ plan: PosePlan, clear: SIMD4<Float>? = nil) -> PoseSubmit? {
        guard let submit = drawPoseOnlyWithStats(plan, clear: clear) else { disarmPose(); return nil }
        return submit
    }

    func armAndDrawPose(_ input: PoseArmInput, clear: SIMD4<Float>? = nil) -> ArmedPoseDraw? {
        guard armPoseUI(input), drawPoseOnly(input.plan, clear: clear) else { disarmPose(); return nil }
        return ArmedPoseDraw(atlasEpoch: gpuPose.atlasEpoch, bindingEpoch: gpuPose.bindingEpoch)
    }
}
#endif
