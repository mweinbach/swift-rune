import Foundation
import RuneRef
#if canImport(simd)
import simd
#endif

/// How a GPU's `rgba16Float` layer/blur texels round values below half precision (`cpu_boot::HalfRounding`).
public enum HalfRounding: Sendable, Equatable {
    case towardZero
    case nearestEven

    public static func ofVendor(_ vendor: UInt32) -> HalfRounding {
        // Measured toward zero on Intel (0x8086) and NVIDIA (0x10de); assumed toward zero for all others (`cpu_boot.rs`).
        switch vendor {
        case 0x8086, 0x10de: return .towardZero
        default: return .towardZero
        }
    }
}

/// Reasons `CpuBoot` defers rendering a `CpuBootScene` to the GPU (`cpu_boot::NeedsGpu`).
public enum NeedsGpu: Error, Sendable, Equatable, CustomStringConvertible {
    case target
    case linearBlend
    case nativeSurfaces
    case slugText
    case compositor
    case atlasResets
    case effect
    case rotatedLayer
    case filteredLayer
    case elementShader
    case layerMask
    case layerMotionBlur
    case scrollFadeBlur
    case layerDropShadow
    case layerBlurUnsupported
    case backdropInLayer
    case outlineGlyph
    case unbalancedLayer
    case unknownKind(UInt32)

    public var isCosmeticModifier: Bool {
        switch self {
        case .filteredLayer, .layerBlurUnsupported, .layerMotionBlur, .scrollFadeBlur, .layerDropShadow,
             .rotatedLayer, .backdropInLayer: return true
        default: return false
        }
    }

    public var name: String {
        switch self {
        case .target: return "Target"
        case .linearBlend: return "LinearBlend"
        case .nativeSurfaces: return "NativeSurface"
        case .slugText: return "SlugText"
        case .compositor: return "Compositor"
        case .atlasResets: return "AtlasResets"
        case .effect: return "Effect"
        case .elementShader: return "ElementShader"
        case .layerMask: return "LayerMask"
        case .layerMotionBlur: return "LayerMotionBlur"
        case .scrollFadeBlur: return "ScrollFadeBlur"
        case .layerDropShadow: return "LayerDropShadow"
        case .rotatedLayer: return "TurnedLayer"
        case .filteredLayer, .layerBlurUnsupported: return "LayerBlur"
        case .backdropInLayer: return "BackdropBlur"
        case .outlineGlyph: return "OutlineGlyph"
        case .unbalancedLayer: return "UnbalancedLayer"
        case .unknownKind: return "UnknownKind"
        }
    }

    public var description: String {
        switch self {
        case .target: return "Target buffer size/stride does not match scene dimensions"
        case .linearBlend: return "Scene blends in linear light (srgbBlend == false)"
        case .nativeSurfaces: return "Scene contains native video/surface layers"
        case .slugText: return "Scene uses Slug text coverage"
        case .compositor: return "Scene requires compositor-backed surfaces"
        case .atlasResets: return "Scene experienced glyph atlas resets"
        case .effect: return "Scene contains GPU-only KIND_EFFECT primitives"
        case .elementShader: return "Scene requires an element shader"
        case .layerMask: return "Scene contains a gradient alpha mask"
        case .layerMotionBlur: return "Scene contains a motion-blurred layer"
        case .scrollFadeBlur: return "Scene contains a progressive scroll blur"
        case .layerDropShadow: return "Scene contains a layer with alpha-cast shadows"
        case .rotatedLayer: return "Scene contains rotated layer scope"
        case .filteredLayer: return "Scene contains layer Gaussian blur scope"
        case .layerBlurUnsupported: return "Layer blur is unsupported on CPU boot"
        case .backdropInLayer: return "Scene contains backdrop blur inside an isolated layer"
        case .outlineGlyph: return "Scene contains GPU-only outline glyph"
        case .unbalancedLayer: return "Scene contains unbalanced KIND_LAYER / KIND_LAYER_END"
        case .unknownKind(let k): return "Unsupported primitive kind \(k)"
        }
    }
}

/// One RGBA8 image page borrowed/copied into a `CpuBootScene` (`cpu_boot::Image`).
public struct CpuBootImage: Sendable {
    public var width: Int
    public var height: Int
    public var data: [UInt8]
    public var dirty: (UInt32, UInt32)?

    public init(width: Int, height: Int? = nil, data: [UInt8], dirty: (UInt32, UInt32)? = nil) {
        self.width = max(0, width)
        if let height {
            self.height = max(0, height)
        } else {
            self.height = width > 0 && width <= Int.max / 4 ? data.count / (width * 4) : 0
        }
        self.data = data
        self.dirty = dirty
    }
}

/// Retained BGRA8 pixel buffer painted by `CpuBoot` (`cpu_boot::Target`).
public struct CpuBootTarget: Sendable {
    public let width: Int
    public let height: Int
    public let stride: Int
    public var pixels: [UInt8] {
        didSet {
            // Replacing or mutating the retained backing invalidates the
            // incremental painter's tile hashes, even at the same size.
            paintVersion = 0
        }
    }

    // Zero denotes a fresh backing. A caller-supplied buffer may retain
    // the previous paint across a resize over the same padded allocation.
    private var paintVersion: UInt64

    func retains(_ lastVersion: UInt64) -> Bool {
        paintVersion == .max || (paintVersion != 0 && paintVersion == lastVersion)
    }

    mutating func markPainted(_ version: UInt64) { paintVersion = version }

    public init(width: Int, height: Int, stride: Int? = nil, pixels: [UInt8]? = nil) {
        let w = max(0, width)
        let h = max(0, height)
        let s = max(stride ?? (w * 4), w * 4)
        self.width = w
        self.height = h
        self.stride = s
        self.pixels = pixels ?? Array(repeating: 0, count: h * s)
        self.paintVersion = pixels == nil ? 0 : .max
    }

    public static func withStride(width: Int, height: Int, stride: Int, pixels: [UInt8]? = nil) -> CpuBootTarget {
        CpuBootTarget(width: width, height: height, stride: stride, pixels: pixels)
    }

    /// Converts stored BGRA8 pixels to tightly packed straight/premultiplied RGBA8 for PNG/comparison.
    public func toRGBA8Tight() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let srcRow = y * stride
            let dstRow = y * width * 4
            for x in 0..<width {
                let s = srcRow + x * 4
                let d = dstRow + x * 4
                out[d + 0] = pixels[s + 2]
                out[d + 1] = pixels[s + 1]
                out[d + 2] = pixels[s + 0]
                out[d + 3] = pixels[s + 3]
            }
        }
        return out
    }
}

/// Per-frame timing and pixel statistics returned by `CpuBoot.paint` (`cpu_boot::Report`).
public struct CpuBootReport: Sendable, Equatable {
    public var threads: Int = 0
    public var binNs: UInt64 = 0
    public var rasterNs: UInt64 = 0
    public var totalNs: UInt64 = 0
    public var tiles: Int = 0
    public var binned: Int = 0
    public var culled: Int = 0
    public var isolatedLayers: Int = 0
    public var inlineCutoutLayers: Int = 0

    mutating func countLayers(_ bins: CpuBootBin.Bins) {
        isolatedLayers = bins.layers.reduce(0) { $0 + ($1.show == .render ? 1 : 0) }
        inlineCutoutLayers = bins.inlineCutouts.count
    }

    public var cleared: Int = 0
    public var spanPx: UInt64 = 0
    public var shadedPx: UInt64 = 0
    public var glyphPx: UInt64 = 0
    public var slowestTileNs: UInt64 = 0
    public var blurNs: UInt64 = 0

    public init() {}
}

/// Complete scene snapshot accepted by the CPU fallback rasterizer (`cpu_boot::Scene`).
public struct CpuBootScene: Sendable {
    public var backdropFilters: [BackdropFilterDraw] = [] {
        didSet { backdropFilterOffset = 0 }
    }
    internal private(set) var backdropFilterOffset: UInt32 = 0
    public private(set) var allowsDegraded = false

    /// Explicitly allow live, unfiltered content during a GPU handover.
    /// `needsGpu()` continues to describe the exact rendering requirement.
    public func degraded(_ allow: Bool = true) -> Self {
        var scene = self
        scene.allowsDegraded = allow
        return scene
    }

    internal func backdropFilter(at index: UInt32) -> ColorMatrix? {
        guard !backdropFilters.isEmpty else { return nil }
        let (target, overflow) = backdropFilterOffset.addingReportingOverflow(index)
        guard !overflow else { return nil }
        var lo = 0, hi = backdropFilters.count
        while lo < hi {
            let middle = lo + (hi - lo) / 2
            if backdropFilters[middle].instance < target { lo = middle + 1 } else { hi = middle }
        }
        let filter = lo < backdropFilters.count && backdropFilters[lo].instance == target
            ? backdropFilters[lo] : backdropFilters.first { $0.instance == target }
        guard let matrix = filter?.matrix, matrix.isFinite, !matrix.isIdentity else { return nil }
        return matrix
    }

    public var instances: [RenderInstance]
    public var glyphPages: [[UInt8]] {
        didSet {
            glyphRevisions = []
            glyphPatches = []
        }
    }
    private var glyphSizes: [SIMD2<Int>] = []
    internal var glyphRevisions: [UInt64] = []
    internal var glyphPatches: [GlyphAtlasPatch?] = []
    internal func glyphSize(at page: Int) -> SIMD2<Int> {
        glyphSizes.indices.contains(page) ? glyphSizes[page] : SIMD2(glyphPageWidth, glyphPageHeight)
    }
    public var glyphPageWidth: Int {
        didSet { glyphSizes = [] }
    }
    public var glyphPageHeight: Int {
        didSet { glyphSizes = [] }
    }
    public var images: [CpuBootImage] {
        didSet {
            imageRevisions = []
            imagePatches = []
        }
    }
    internal var imageRevisions: [UInt64] = []
    internal var imagePatches: [ImageAtlasPatch?] = []
    public var size: (Int, Int)
    public var clear: SIMD4<Float>
    public var lcd: Bool
    public var srgbBlend: Bool
    public var nativeSurfaces: Bool
    public var compositor: Bool
    public var smoothing: FontSmoothing?
    public var outlines: OutlineStore? {
        didSet { frameOutlineVersion = nil }
    }
    internal struct OutlineVersion: Equatable, Sendable {
        let id: UUID
        let generation: UInt64
        let subpixelGeometry: RenderSubpixelGeometry
        init(id: UUID, generation: UInt64, subpixelGeometry: RenderSubpixelGeometry = .none) {
            self.id = id
            self.generation = generation
            self.subpixelGeometry = subpixelGeometry
        }
        init(_ snapshot: RenderOutlineAtlas, subpixelGeometry: RenderSubpixelGeometry = .none) {
            id = snapshot.storeID
            generation = snapshot.generation
            self.subpixelGeometry = subpixelGeometry
        }
    }
    private var frameOutlineVersion: OutlineVersion?
    internal var outlineVersion: OutlineVersion? {
        frameOutlineVersion ?? outlines?.snapshot().map { OutlineVersion($0, subpixelGeometry: subpixelGeometry) }
    }
    public var atlasResets: Int
    internal var glyphGeneration: UInt64?
    public var half: HalfRounding
    public var fadeStops: SIMD2<Float>
    public var subpixelGeometry: RenderSubpixelGeometry {
        didSet {
            if let current = frameOutlineVersion {
                frameOutlineVersion = OutlineVersion(id: current.id, generation: current.generation, subpixelGeometry: subpixelGeometry)
            }
        }
    }

    public init(
        instances: [RenderInstance],
        glyphPages: [[UInt8]] = [],
        glyphPageWidth: Int = 512,
        glyphPageHeight: Int = 512,
        images: [CpuBootImage] = [],
        size: (Int, Int),
        clear: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1),
        lcd: Bool = false,
        srgbBlend: Bool = true,
        nativeSurfaces: Bool = false,
        compositor: Bool = false,
        smoothing: FontSmoothing? = nil,
        outlines: OutlineStore? = nil,
        atlasResets: Int = 0,
        half: HalfRounding = .towardZero,
        fadeStops: SIMD2<Float> = .zero,
        subpixelGeometry: RenderSubpixelGeometry = .none
    ) {
        self.instances = instances
        self.glyphPages = glyphPages
        self.glyphPageWidth = max(1, glyphPageWidth)
        self.glyphPageHeight = max(1, glyphPageHeight)
        self.images = images
        self.size = size
        self.clear = clear
        self.lcd = lcd
        self.srgbBlend = srgbBlend
        self.nativeSurfaces = nativeSurfaces
        self.compositor = compositor
        self.smoothing = smoothing
        self.outlines = outlines
        self.atlasResets = atlasResets
        self.half = half
        self.fadeStops = fadeStops
        self.subpixelGeometry = subpixelGeometry
    }

    /// Sub-scene sharing atlases and stops for prerendering a 90°-turned layer (`Scene::part`, `#2213`).
    public func part(instances: [RenderInstance], size: (Int, Int), indexOffset: UInt32 = 0) -> CpuBootScene {
        var copy = self
        copy.instances = instances
        copy.size = size
        copy.clear = .zero
        copy.lcd = false
        copy.nativeSurfaces = false
        copy.backdropFilterOffset = UInt32(clamping: UInt64(backdropFilterOffset) + UInt64(indexOffset))
        return copy
    }

    /// Adapts a `RenderFrame` for CPU fallback rasterization.
    public init(
        frame: RenderFrame,
        lcd: Bool? = nil,
        compositor: Bool = false,
        smoothing: FontSmoothing? = nil,
        outlines: OutlineStore? = nil,
        atlasResets: Int = 0,
        half: HalfRounding = .towardZero
    ) {
        let glyphPages = frame.glyphPages
        let glyphs = glyphPages.first ?? frame.glyphs
        let unusedGlyph = glyphPages.isEmpty && glyphs.width == 1 && glyphs.height == 1 && glyphs.texels == [0]
            && !frame.instances.contains { $0.params.y == KIND_GLYPH }
        let gPages = glyphPages.isEmpty ? (glyphs.texels.isEmpty || unusedGlyph ? [] : [glyphs.texels])
                                        : glyphPages.map(\.texels)
        let images = frame.imagePages.isEmpty ? [frame.images] : frame.imagePages
        let unusedImage = frame.imagePages.isEmpty && frame.images.width == 1 && frame.images.height == 1
            && frame.images.texels == [0, 0, 0, 0] && !frame.instances.contains { $0.params.y == KIND_IMAGE }
        let iPages = unusedImage ? [] : images.map { CpuBootImage(width: $0.width, height: $0.height, data: $0.texels) }
        self.init(
            instances: frame.instances,
            glyphPages: gPages,
            glyphPageWidth: glyphs.width,
            glyphPageHeight: glyphs.height,
            images: iPages,
            size: (frame.width, frame.height),
            clear: frame.clearColor,
            lcd: lcd ?? frame.requestsLCD,
            srgbBlend: frame.srgbBlend,
            nativeSurfaces: !frame.surfaces.isEmpty,
            compositor: compositor,
            smoothing: smoothing,
            outlines: outlines ?? frame.outlines?.makeStore(),
            atlasResets: atlasResets,
            half: half,
            fadeStops: frame.fadeStops,
            subpixelGeometry: frame.subpixelGeometry
        )
        if outlines == nil {
            frameOutlineVersion = frame.outlines.map { OutlineVersion($0, subpixelGeometry: frame.subpixelGeometry) }
        }
        self.backdropFilters = frame.backdropFilters
        self.glyphGeneration = frame.glyphGeneration
        glyphSizes = glyphPages.map { SIMD2($0.width, $0.height) }
        glyphRevisions = frame.glyphPageRevisions
        glyphPatches = frame.glyphPagePatches
        imageRevisions = frame.imagePageRevisions
        imagePatches = frame.imagePagePatches
    }

    /// Returns why the scene must be drawn by the GPU, or `nil` when CPU boot can rasterize it accurately (`cpu_boot.rs`).
    public func needsGpu() -> NeedsGpu? { needsGpuCause()?.reason }

    /// Diagnostic index into the original instance stream. The Swift painter
    /// also supports linear-light CPU rendering on the sRGB BGRA target.
    public func needsGpuCause() -> (reason: NeedsGpu, instance: Int?)? {
        gpuRequirement(allowDegraded: false)
    }

    /// Reasons that still prevent a safe CPU frame after applying the fallback policy.
    public func blockingNeedsGpu() -> NeedsGpu? { blockingNeedsGpuCause()?.reason }

    public func blockingNeedsGpuCause() -> (reason: NeedsGpu, instance: Int?)? {
        gpuRequirement(allowDegraded: allowsDegraded)
    }

    /// A blur can precede a mask, shader, or effect in the same stream.
    /// Preserve the offending index so diagnostics still name the right node.
    func hardNeedsGpuCause() -> (reason: NeedsGpu, instance: Int?)? {
        gpuRequirement(allowDegraded: false, hardOnly: true)
    }

    func desktopReason(_ reason: NeedsGpu) -> NeedsGpu {
        reason.isCosmeticModifier ? hardNeedsGpuCause()?.reason ?? reason : reason
    }

    /// A bitmap page has a variable height in Swift. Validate the declared
    /// extent, including the last row, before the tile loop forms any offsets.
    private func glyphNeedsGpu(_ glyph: RenderInstance) -> Bool {
        if glyph.radii.w > 0 { return outlines == nil || glyph.border.w == 1 }
        guard glyph.params.z >= 0, let index = Int(exactly: glyph.params.z.rounded(.towardZero)),
              glyphPages.indices.contains(index) else { return true }
        let size = glyphSize(at: index)
        return size.x <= 0 || size.y <= 0 || glyphPages[index].count / size.x < size.y
    }

    private func gpuRequirement(allowDegraded: Bool, hardOnly: Bool = false) -> (reason: NeedsGpu, instance: Int?)? {
        if !allowDegraded && nativeSurfaces { return (.nativeSurfaces, nil) }
        if smoothing == .slug { return (.slugText, nil) }
        var layerDepth = 0
        for (index, inst) in instances.enumerated() {
            let k = inst.params.y
            guard (0.0...13.0).contains(k), k.truncatingRemainder(dividingBy: 1) == 0 else {
                let raw = k.isFinite ? min(max(0, k.rounded(.towardZero)), Float(UInt32.max).nextDown) : 0
                return (.unknownKind(UInt32(raw)), index)
            }
            if k == KIND_GLYPH && glyphNeedsGpu(inst) {
                return (.outlineGlyph, index)
            }
            if allowDegraded { continue }
            if hardOnly {
                if k == KIND_LAYER && inst.params.w == layerShaderParam { return (.elementShader, index) }
                if k == KIND_LAYER && inst.params.w == layerMaskParam { return (.layerMask, index) }
                if k == KIND_EFFECT && compositor { return (.effect, index) }
                continue
            }
            if k == KIND_LAYER {
                if inst.params.z != 0 { return (.filteredLayer, index) }
                switch inst.params.w {
                case layerShaderParam: return (.elementShader, index)
                case layerMaskParam: return (.layerMask, index)
                case layerMotionBlurParam: return (.layerMotionBlur, index)
                case layerScrollFadeBlurParam: return (.scrollFadeBlur, index)
                case layerDropShadowParam: return (.layerDropShadow, index)
                default: break
                }
                if inst.isAffineLayer || inst.isPerspectiveLayer
                    || (inst.border.y != 0 && CpuBootBin.quarterTurn(inst) == nil) {
                    return (.rotatedLayer, index)
                }
                layerDepth += 1
            } else if k == KIND_LAYER_END {
                layerDepth = max(0, layerDepth - 1)
            } else if k == KIND_BACKDROP_BLUR && layerDepth > 0 {
                return (.backdropInLayer, index)
            } else if k == KIND_EFFECT && compositor {
                return (.effect, index)
            }
        }
        return nil
    }
}

/// Incremental damage paint summary (`cpu_boot::Painted`).
public struct CpuBootPainted: Sendable, Equatable {
    public var dirtyTiles: Int
    public var tiles: Int
    public var rects: [[UInt32]]
    /// Vertical pixel displacement and the first affected row.
    public var scrolled: (Int32, Int)?
    /// Half-open device pixel rectangle whose retained rows moved.
    public internal(set) var scrolledRect: [UInt32]? = nil
    public internal(set) var scrollDX: Int32 = 0
    public var scrollShift: SIMD2<Int32>? { scrolled.map { SIMD2(scrollDX, $0.0) } }
    /// Repainted tiles before adding the moved region for full-upload hosts.
    var dirtyRects: [[UInt32]]? = nil
    public var hashNs: UInt64
    public var planNs: UInt64
    public var moveNs: UInt64
    public var report: CpuBootReport

    public static func == (lhs: CpuBootPainted, rhs: CpuBootPainted) -> Bool {
        lhs.dirtyTiles == rhs.dirtyTiles
            && lhs.tiles == rhs.tiles
            && lhs.rects == rhs.rects
            && lhs.scrolled?.0 == rhs.scrolled?.0
            && lhs.scrolled?.1 == rhs.scrolled?.1
            && lhs.scrolledRect == rhs.scrolledRect
            && lhs.scrollDX == rhs.scrollDX
            && lhs.dirtyRects == rhs.dirtyRects
            && lhs.hashNs == rhs.hashNs
            && lhs.planNs == rhs.planNs
            && lhs.moveNs == rhs.moveNs
            && lhs.report == rhs.report
    }
}

// MARK: - Drift Comparison (`cpu_boot::drift`)

public enum CpuBootPixelFormat: Sendable, Equatable {
    case bgra
    case rgba
}

public struct CpuBootPixels: Sendable {
    public let bytes: [UInt8]
    public let width: Int
    public let height: Int
    public let stride: Int
    public let format: CpuBootPixelFormat

    public static func bgra(_ bytes: [UInt8], width: Int, height: Int, stride: Int? = nil) -> CpuBootPixels {
        CpuBootPixels(bytes: bytes, width: width, height: height, stride: stride ?? width * 4, format: .bgra)
    }

    public static func rgba(_ bytes: [UInt8], width: Int, height: Int, stride: Int? = nil) -> CpuBootPixels {
        CpuBootPixels(bytes: bytes, width: width, height: height, stride: stride ?? width * 4, format: .rgba)
    }
}

public struct CpuBootDrift: Sendable, Equatable {
    public var pixels: Int
    public var differ: Int
    public var overTwo: Int
    public var max: UInt8

    public init(pixels: Int = 0, differ: Int = 0, overTwo: Int = 0, max: UInt8 = 0) {
        self.pixels = pixels
        self.differ = differ
        self.overTwo = overTwo
        self.max = max
    }
}

public enum CpuBootDriftMeter {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var last: CpuBootDrift?
    }

    private static let state = State()

    public static func driftWanted() -> Int? {
        guard let raw = ProcessInfo.processInfo.environment["RUNE_CPU_BOOT_DRIFT"] else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespaces))
    }

    public static func lastDrift() -> CpuBootDrift? {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.last
    }

    public static func record(_ d: CpuBootDrift) {
        state.lock.lock()
        state.last = d
        state.lock.unlock()
    }

    /// Reads pixel `(x, y)` as `(B, G, R, A)`, returning zeros when `pixels.bytes` is shorter
    /// than its declared size or arithmetic overflows (`cpu_boot/drift.rs::bgra_at`, `b5d991dda`).
    @inline(__always)
    private static func bgraAt(_ pixels: CpuBootPixels, x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        guard x >= 0, y >= 0, pixels.stride >= 0 else { return (0, 0, 0, 0) }
        let (row, rowOF) = y.multipliedReportingOverflow(by: pixels.stride)
        if rowOF { return (0, 0, 0, 0) }
        let (col, colOF) = x.multipliedReportingOverflow(by: 4)
        if colOF { return (0, 0, 0, 0) }
        let (at, atOF) = row.addingReportingOverflow(col)
        if atOF { return (0, 0, 0, 0) }
        let (end, endOF) = at.addingReportingOverflow(4)
        guard !endOF, end <= pixels.bytes.count else { return (0, 0, 0, 0) }
        if pixels.format == .rgba {
            return (pixels.bytes[at + 2], pixels.bytes[at + 1], pixels.bytes[at + 0], pixels.bytes[at + 3])
        } else {
            return (pixels.bytes[at + 0], pixels.bytes[at + 1], pixels.bytes[at + 2], pixels.bytes[at + 3])
        }
    }

    /// Computes per-channel RGBA channel max-diff statistics between two pixel buffers (`cpu_boot::drift`).
    public static func drift(_ a: CpuBootPixels, _ b: CpuBootPixels) -> CpuBootDrift {
        let w = Swift.max(0, min(a.width, b.width))
        let h = Swift.max(0, min(a.height, b.height))
        var differ = 0
        var overTwo = 0
        var worst: UInt8 = 0

        for y in 0..<h {
            for x in 0..<w {
                let (aB, aG, aR, aA) = bgraAt(a, x: x, y: y)
                let (bB, bG, bR, bA) = bgraAt(b, x: x, y: y)

                let d = Swift.max(
                    Swift.max(aR >= bR ? aR - bR : bR - aR, aG >= bG ? aG - bG : bG - aG),
                    Swift.max(aB >= bB ? aB - bB : bB - aB, aA >= bA ? aA - bA : bA - aA)
                )
                if d > 0 { differ += 1 }
                if d > 2 { overTwo += 1 }
                if d > worst { worst = d }
            }
        }
        let result = CpuBootDrift(pixels: w * h, differ: differ, overTwo: overTwo, max: worst)
        record(result)
        return result
    }
}
