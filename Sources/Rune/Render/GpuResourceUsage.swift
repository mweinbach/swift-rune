/// Resource classes and diagnostic names follow Rune's render/residency/gpu_resources.rs.
public enum GpuResourceClass: String, Sendable {
    case texture, buffer
}

public enum GpuResourceKind: String, CaseIterable, Sendable {
    case layerTargetsLive = "layer_targets_live"
    case layerTargetsRetained = "layer_targets_retained"
    case layerTargetsSpare = "layer_targets_spare"
    case layerShaderScratch = "layer_shader_scratch"
    case layerBlurScratch = "layer_blur_scratch"
    case damageCopy = "damage_copy"
    case backdropCopies = "backdrop_copies"
    case backdropBlurPyramid = "backdrop_blur_pyramid"
    case glyphAtlas = "glyph_atlas"
    case glyphOutlines = "glyph_outlines"
    case imageAtlas = "image_atlas"
    case nativeSurfaces = "native_surfaces"
    case instanceBuffers = "instance_buffers"
    case uniformBuffers = "uniform_buffers"
    case stagingBuffers = "staging_buffers"

    public var resourceClass: GpuResourceClass {
        switch self {
        case .instanceBuffers, .uniformBuffers, .stagingBuffers: .buffer
        default: .texture
        }
    }

    // Keep the canonical ordering in one place, shared across snapshots.
    fileprivate static let ordered = allCases
    fileprivate var index: Int { Self.ordered.firstIndex(of: self)! }
}

/// Logical backing storage held by distinct GPU allocations.
public struct GpuResourceBytes: Sendable, Equatable {
    public private(set) var bytes: UInt64 = 0
    public private(set) var count: UInt32 = 0

    public init() {}

    public mutating func add(bytes: UInt64, count: UInt32 = 1) {
        self.bytes += min(bytes, .max - self.bytes)
        self.count += min(count, .max - self.count)
    }

    public var isEmpty: Bool { bytes == 0 && count == 0 }
    fileprivate var summary: String { "\(bytes)B(\(count))" }
}

/// Point-in-time logical usage of renderer-owned textures and buffers. Excludes drawable
/// and caller-owned targets, driver padding, and resources held solely by in-flight commands.
public struct GpuResourceUsage: Sendable, Equatable {
    public let deviceEpoch: UInt64
    public let windowID: UInt64
    // Fixed storage supports deployment targets predating InlineArray.
    private var sizes = SIMD16<UInt64>.zero
    private var counts = SIMD16<UInt32>.zero
    // Only renderer snapshots know which allocation corresponds to each image
    // page. Keep zero-size holes so the indices still match the CPU atlas.
    internal var imagePageBytes: [UInt64]?
    internal var glyphPageSizes: [SIMD2<Int>]?
    // Copies and pyramids can remain allocated for sixty idle submissions.
    // Track the subset the current frame still needs across secondary passes.
    internal var pinnedBackdrops = GpuResourceBytes()
    #if canImport(Metal)
    internal var stagingResidency: OwnerResidency?
    #endif

    public init(deviceEpoch: UInt64 = 0, windowID: UInt64 = 0) {
        self.deviceEpoch = deviceEpoch
        self.windowID = windowID
    }

    /// Secondary passes own distinct pools, but their page indices do not
    /// extend the application's main glyph and image page tables.
    internal mutating func includeSecondary(_ child: GpuResourceUsage) {
        for kind in GpuResourceKind.allCases {
            self[kind].add(bytes: child[kind].bytes, count: child[kind].count)
        }
        pinnedBackdrops.add(bytes: child.pinnedBackdrops.bytes, count: child.pinnedBackdrops.count)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        #if canImport(Metal)
        guard lhs.stagingResidency == rhs.stagingResidency else { return false }
        #endif
        return lhs.deviceEpoch == rhs.deviceEpoch && lhs.windowID == rhs.windowID &&
            lhs.sizes == rhs.sizes && lhs.counts == rhs.counts && lhs.imagePageBytes == rhs.imagePageBytes &&
            lhs.glyphPageSizes == rhs.glyphPageSizes && lhs.pinnedBackdrops == rhs.pinnedBackdrops
    }

    public internal(set) subscript(kind: GpuResourceKind) -> GpuResourceBytes {
        get {
            let index = kind.index
            var slot = GpuResourceBytes()
            slot.add(bytes: sizes[index], count: counts[index])
            return slot
        }
        set {
            let index = kind.index
            if kind == .imageAtlas { imagePageBytes = nil }
            if kind == .glyphAtlas { glyphPageSizes = nil }
            #if canImport(Metal)
            if kind == .stagingBuffers { stagingResidency = nil }
            #endif
            sizes[index] = newValue.bytes
            counts[index] = newValue.count
        }
    }

    public func bytes(_ kind: GpuResourceKind) -> UInt64 { self[kind].bytes }
    public func count(_ kind: GpuResourceKind) -> UInt32 { self[kind].count }

    private func sum(_ include: (GpuResourceKind) -> Bool) -> GpuResourceBytes {
        var result = GpuResourceBytes()
        for kind in GpuResourceKind.ordered where include(kind) {
            let slot = self[kind]
            result.add(bytes: slot.bytes, count: slot.count)
        }
        return result
    }

    public var textureTotals: GpuResourceBytes { sum { $0.resourceClass == .texture } }
    public var bufferTotals: GpuResourceBytes { sum { $0.resourceClass == .buffer } }
    public var layerTargetTotals: GpuResourceBytes {
        sum { $0 == .layerTargetsLive || $0 == .layerTargetsRetained || $0 == .layerTargetsSpare }
    }
    public var total: GpuResourceBytes { sum { _ in true } }

    public func formatSummary() -> String {
        var result = "total=\(total.summary) textures=\(textureTotals.summary) buffers=\(bufferTotals.summary)"
        for kind in GpuResourceKind.ordered where !self[kind].isEmpty {
            result += " \(kind.rawValue)=\(self[kind].summary)"
        }
        return result
    }
}

#if canImport(Metal)
@preconcurrency import Metal

extension GpuResourceUsage {
    /// The renderer creates uncompressed 2D textures with these formats.
    mutating func add(_ texture: MTLTexture?, to kind: GpuResourceKind, pinnedBackdrop: Bool = false) {
        guard let texture else { return }
        let stride: UInt64
        switch texture.pixelFormat {
        case .r8Unorm: stride = 1
        case .rg8Unorm, .r16Unorm, .r16Float: stride = 2
        case .rgba16Float, .rgba16Unorm, .rg32Float: stride = 8
        case .rgba32Uint, .rgba32Float: stride = 16
        case .rgba8Unorm, .rgba8Unorm_srgb, .bgra8Unorm, .bgra8Unorm_srgb,
             .rgb10a2Unorm, .bgr10a2Unorm, .rg16Unorm, .rg16Float, .r32Float: stride = 4
        default: return
        }
        var bytes: UInt64 = 0
        for level in 0..<texture.mipmapLevelCount {
            let w = max(1, texture.width >> level), h = max(1, texture.height >> level)
            bytes += UInt64(w * h) * stride
        }
        let allocation = bytes * UInt64(texture.arrayLength * texture.sampleCount)
        self[kind].add(bytes: allocation)
        if pinnedBackdrop { pinnedBackdrops.add(bytes: allocation) }
    }
}
#endif

#if canImport(CRuneGL)
import CRuneGL

extension PortableGLRenderer {
    func gpuResourceUsage(windowID: UInt64 = 0, device: DeviceKey? = nil) -> GpuResourceUsage {
        guard let handle else { return GpuResourceUsage(windowID: windowID) }
        let pools = rune_gl_resources(handle)
        var result = GpuResourceUsage(deviceEpoch: (device ?? compositorDeviceKey).rawValue, windowID: windowID)
        func record(_ slot: RuneGLAllocation, _ kind: GpuResourceKind) {
            result[kind].add(bytes: slot.bytes, count: slot.count)
        }
        record(pools.live, .layerTargetsLive)
        record(pools.retained, .layerTargetsRetained)
        record(pools.spare, .layerTargetsSpare)
        record(pools.shader, .layerShaderScratch)
        record(pools.blur, .layerBlurScratch)
        record(pools.damage, .damageCopy)
        record(pools.backdrop, .backdropCopies)
        record(pools.pyramid, .backdropBlurPyramid)
        let pinned = rune_gl_pinned_backdrops(handle)
        result.pinnedBackdrops.add(bytes: pinned.bytes, count: pinned.count)
        record(pools.glyphs, .glyphAtlas)
        result.glyphPageSizes = glyphTextureRows.pages.map { SIMD2($0.width, $0.height) }
        record(pools.outlines, .glyphOutlines)
        record(pools.images, .imageAtlas)
        if let pages = nativeImageBindings?.pageBytes {
            for bytes in pages.values where bytes != 0 { result[.imageAtlas].add(bytes: bytes, count: 1) }
        }
        result.imagePageBytes = residentImagePageBytes
        record(pools.surfaces, .nativeSurfaces)
        #if !canImport(Metal)
        if let planes = compositorImporter?.residency() {
            result[.nativeSurfaces].add(bytes: planes.allocatedBytes, count: planes.allocations)
        }
        #endif
        record(pools.instances, .instanceBuffers)
        if let scaledRenderer { result.includeSecondary(scaledRenderer.gpuResourceUsage(windowID: windowID)) }
        return result
    }
}
#endif

extension OffscreenGPURenderer {
    /// Snapshot the underlying renderer on its owning thread. The output target is excluded.
    public func gpuResourceUsage(windowID: UInt64 = 0) -> GpuResourceUsage {
        #if canImport(Metal)
        return metal.gpuResourceUsage(windowID: windowID)
        #elseif canImport(CRuneOffscreenGL)
        return gl.gpuResourceUsage(windowID: windowID, device: deviceKey)
        #else
        return GpuResourceUsage(windowID: windowID)
        #endif
    }
}

extension GpuResourceUsage {
    /// Classify the backend's distinct allocations. This snapshot excludes
    /// externally owned drawables and never counts a resource twice.
    public func windowResidency() -> WindowResidency {
        residencySample(detail: .owners).residency
    }

    public func residencySample(detail: ResidencyDetail) -> ResidencySample {
        residencySample(detail: detail, imagePages: nil)
    }

    /// Pair a renderer snapshot with the atlas that supplied its image pages.
    /// Without an atlas all image textures are conservatively pinned.
    public func residencySample(detail: ResidencyDetail, images: ImageAtlas) -> ResidencySample {
        residencySample(detail: detail, imagePages: images.pages.map(ImagePageResidency.init))
    }

    public func residencySample(detail: ResidencyDetail, glyphs: GlyphAtlas, images: ImageAtlas? = nil) -> ResidencySample {
        residencySample(detail: detail, imagePages: images?.pages.map(ImagePageResidency.init), glyphs: glyphs)
    }

    internal func residencySample(detail: ResidencyDetail, imagePages: [ImagePageResidency]?,
                                  glyphs: GlyphAtlas? = nil) -> ResidencySample {
        var result = WindowResidency(deviceEpoch: deviceEpoch, windowID: windowID)
        var pools: LayerSurfacePools? = detail == .layerPools ? LayerSurfacePools() : nil
        var backdrops = GpuResourceBytes()
        for kind in GpuResourceKind.allCases {
            let allocation = self[kind]
            guard !allocation.isEmpty else { continue }
            let bytes = allocation.bytes, count = allocation.count
            switch kind {
            case .glyphAtlas:
                // Match only a complete device sample. Public frames may
                // supply stand-ins or pages outside the runtime's atlas.
                if let glyphs, let sizes = glyphPageSizes, sizes.count == Int(count),
                   sizes.reduce(UInt64(0), { $0 + UInt64($1.x) * UInt64($1.y) }) == bytes {
                    for (index, size) in sizes.enumerated() {
                        let rows = min(size.y, glyphs.pageUsedRows(index))
                        let allocated = UInt64(size.x) * UInt64(size.y)
                        let used = UInt64(size.x) * UInt64(rows)
                        if glyphs.gpuPageEvictable(index) {
                            result[.gpuGlyphAtlas].addEvictable(allocated, used)
                        } else {
                            result[.gpuGlyphAtlas].addPinned(allocated, used)
                        }
                    }
                } else {
                    result[.gpuGlyphAtlas].addPinned(bytes, bytes, count)
                }
            case .glyphOutlines:
                result[.gpuGlyphAtlas].addPinned(bytes, min(bytes, glyphs?.usedOutlineBytes ?? bytes), count)
            case .imageAtlas:
                result[.imageAtlas] = imageResidency(allocation, pages: imagePages)
            case .layerTargetsLive:
                result[.layerSurfaces].addPinned(bytes, bytes, count)
                pools?[.activeMonolithic].addPinned(bytes, bytes, count)
            case .layerTargetsRetained, .damageCopy:
                let pool: LayerSurfaceClass = kind == .damageCopy ? .retainedDamage : .retainedMonolithic
                result[.layerSurfaces].addEvictable(bytes, bytes, count)
                pools?[pool].addEvictable(bytes, bytes, count)
            case .layerTargetsSpare, .layerShaderScratch:
                let pool: LayerSurfaceClass = kind == .layerTargetsSpare ? .spare : .shaderScratch
                result[.layerSurfaces].addEvictable(bytes, 0, count)
                pools?[pool].addEvictable(bytes, 0, count)
            case .layerBlurScratch:
                result[.blurSurfaces].addEvictable(bytes, 0, count)
            case .backdropCopies, .backdropBlurPyramid:
                backdrops.add(bytes: bytes, count: count)
            case .nativeSurfaces:
                result[.nativeSurfaceImports].addPinned(bytes, bytes, count)
            case .stagingBuffers:
                #if canImport(Metal)
                if let stagingResidency, stagingResidency.allocatedBytes == bytes,
                   stagingResidency.allocations == count {
                    result[.stagingRings] += stagingResidency
                    break
                }
                #endif
                result[.stagingRings].addInFlight(bytes, bytes, count)
            case .instanceBuffers, .uniformBuffers:
                result[.instanceBuffers].addPinned(bytes, bytes, count)
            }
        }
        let live = min(pinnedBackdrops.bytes, backdrops.bytes)
        let count = min(pinnedBackdrops.count, backdrops.count)
        result[.blurSurfaces].addPinned(live, live, count)
        result[.blurSurfaces].addEvictable(backdrops.bytes - live, 0, backdrops.count - count)
        return ResidencySample(residency: result, layerPools: pools)
    }
}

extension OffscreenGPURenderer {
    public func windowResidency(windowID: UInt64 = 0) -> WindowResidency {
        gpuResourceUsage(windowID: windowID).windowResidency()
    }

    public func residencySample(windowID: UInt64 = 0, detail: ResidencyDetail = .owners) -> ResidencySample {
        gpuResourceUsage(windowID: windowID).residencySample(detail: detail)
    }
}

#if canImport(Metal)
extension MetalRenderer {
    public func windowResidency(windowID: UInt64 = 0) -> WindowResidency {
        gpuResourceUsage(windowID: windowID).windowResidency()
    }

    public func residencySample(windowID: UInt64 = 0, detail: ResidencyDetail = .owners) -> ResidencySample {
        gpuResourceUsage(windowID: windowID).residencySample(detail: detail)
    }

    public func releaseDamageCopy() { releaseDamageRetained() }
}
#endif

#if canImport(CRuneGL)
extension PortableGLRenderer {
    func windowResidency(windowID: UInt64 = 0) -> WindowResidency {
        gpuResourceUsage(windowID: windowID).windowResidency()
    }

    func residencySample(windowID: UInt64 = 0, detail: ResidencyDetail = .owners) -> ResidencySample {
        gpuResourceUsage(windowID: windowID).residencySample(detail: detail)
    }

    /// Last successful presentation in top-left XYWH coordinates. A whole
    /// presentation returns nil and an unchanged retained frame returns [].
    func presentedDamageRects() -> [SIMD4<UInt32>]? {
        guard let handle else { return nil }
        let count = Int(rune_gl_last_frame_damage(handle))
        if count == 0 { return [] }
        guard count > 0, let rects = rune_gl_last_damage_rects(handle) else { return nil }
        var damage: [SIMD4<UInt32>] = []
        damage.reserveCapacity(count)
        for i in 0..<count {
            let p = rects.advanced(by: 4 * i)
            // A malformed result is conservatively reported as whole.
            guard p[0] >= 0, p[1] >= 0, p[2] >= p[0], p[3] >= p[1] else { return nil }
            damage.append(SIMD4(UInt32(p[0]), UInt32(p[1]), UInt32(p[2] - p[0]), UInt32(p[3] - p[1])))
        }
        return damage
    }

    func releaseDamageCopy() {
        loopPixelCheck?.release(current: handle)
        forgetFrameDamage()
        if let handle { rune_gl_release_damage_copy(handle) }
    }
}
#endif
