import Foundation
#if os(Android)
import Android
#endif

// =============================================================================
// Wayland Behind-Window Blur & Per-Element Material Region Policy
// (`platform/wayland/backdrop/{policy,region}.rs`)
// =============================================================================

/// Surface composite alpha mode relevant to Wayland / Win32 backdrop eligibility.
public enum SurfaceCompositeAlphaMode: String, Sendable, Equatable, Hashable {
    case auto
    case opaque
    case preMultiplied
    case postMultiplied
    case inherit

    public var isTranslucent: Bool {
        switch self {
        case .preMultiplied, .postMultiplied, .inherit: return true
        case .auto, .opaque: return false
        }
    }
}

/// Per-element Wayland blur record extracted from paint output (`WaylandMaterialBlur`).
public struct WaylandMaterialBlur: Sendable, Equatable {
    /// Physical pixel rectangle `[x, y, width, height]`.
    public var rect: [Float]
    /// Physical corner radius in pixels.
    public var radius: Float
    /// Physical ancestor clip rectangle `[x0, y0, x1, y1]` (non-finite means unclipped).
    public var clip: [Float]
    /// Effective opacity `0.0...1.0`.
    public var opacity: Float

    public init(rect: [Float], radius: Float = 0, clip: [Float] = [.nan, .nan, .nan, .nan], opacity: Float = 1.0) {
        self.rect = rect
        self.radius = radius
        self.clip = clip
        self.opacity = opacity
    }
}

/// Surface-local logical region geometry for Wayland behind-window blur.
public enum WaylandBlurRegionMath {
    /// Upper bound on rectangles emitted into a single `wl_region` per surface.
    public static let maxBlurRegionRects: Int = 512

    /// Minimum effective opacity required for an `El.systemMaterial` element to emit a blur region.
    public static let minMaterialOpacity: Float = 0.10

    private static let inwardEps: Double = 1e-4

    /// One `wl_region.add(x, y, width, height)` rectangle in surface-local logical coordinates.
    public struct RegionRect: Sendable, Equatable, Hashable {
        public var x: Int32
        public var y: Int32
        public var width: Int32
        public var height: Int32

        public init(x: Int32, y: Int32, width: Int32, height: Int32) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    /// Cached logical geometry key for a whole-surface blur region (`WindowBackdrop.blur`).
    public struct RegionSpec: Sendable, Equatable, Hashable {
        public var logicalWidth: Int32
        public var logicalHeight: Int32
        public var bottomCornerRadius: Int32

        public init(logicalSize: (Int32, Int32), bottomCornerRadius: Int32 = 0) {
            self.logicalWidth = logicalSize.0
            self.logicalHeight = logicalSize.1
            self.bottomCornerRadius = bottomCornerRadius
        }

        public var logicalSize: (Int32, Int32) { (logicalWidth, logicalHeight) }

        /// Builds a normalized `RegionSpec` from physical drawable dimensions, backing scale,
        /// and any CSD bottom corner radius in logical window points.
        public static func fromSurface(
            physicalSize: (UInt32, UInt32),
            windowScale: Float,
            bottomCornerRadiusPoints: Float
        ) -> RegionSpec {
            let logical = logicalSurfaceSize(physicalSize: physicalSize, windowScale: windowScale)
            let radius = normalizeBottomCornerRadius(
                radiusPoints: bottomCornerRadiusPoints,
                logicalSize: logical
            )
            return RegionSpec(logicalSize: logical, bottomCornerRadius: radius)
        }

        public var isEmpty: Bool { logicalWidth <= 0 || logicalHeight <= 0 }
        public var isSquare: Bool { bottomCornerRadius <= 0 }
    }

    /// Quantized surface-local logical geometry for one `El.systemMaterial` blur element.
    public struct ElementRegion: Sendable, Equatable, Hashable {
        public var x: Int32
        public var y: Int32
        public var width: Int32
        public var height: Int32
        public var radius: Int32
        /// Effective clip rectangle `[x0, y0, x1, y1]` in surface-local logical coordinates.
        public var clip: [Int32]

        public init(x: Int32, y: Int32, width: Int32, height: Int32, radius: Int32, clip: [Int32]) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.radius = radius
            self.clip = clip
        }

        /// Converts an element's physical rect, corner radius, and ancestor clip into a
        /// conservatively inward quantized logical `ElementRegion`.
        public static func fromPhysical(
            rectPx: [Float],
            radiusPx: Float,
            clipPx: [Float],
            windowScale: Float,
            surfaceLogical: (Int32, Int32)
        ) -> ElementRegion? {
            let (sw, sh) = surfaceLogical
            guard sw > 0, sh > 0,
                  windowScale.isFinite, windowScale > 0,
                  rectPx.count == 4,
                  rectPx.allSatisfy(\.isFinite),
                  rectPx[2] > 0, rectPx[3] > 0
            else {
                return nil
            }
            let scale = Double(windowScale)
            let lx0 = Double(rectPx[0]) / scale
            let ly0 = Double(rectPx[1]) / scale
            let lx1 = Double(rectPx[0] + rectPx[2]) / scale
            let ly1 = Double(rectPx[1] + rectPx[3]) / scale

            let minI32 = Double(Int32.min)
            let maxI32 = Double(Int32.max)
            let x0 = Int32(min(max(ceil(lx0 - inwardEps), minI32), maxI32))
            let y0 = Int32(min(max(ceil(ly0 - inwardEps), minI32), maxI32))
            let x1 = Int32(min(max(floor(lx1 + inwardEps), minI32), maxI32))
            let y1 = Int32(min(max(floor(ly1 + inwardEps), minI32), maxI32))
            let width = saturatingSub(x1, x0)
            let height = saturatingSub(y1, y0)
            guard width > 0, height > 0 else { return nil }

            let maxR = min(width / 2, height / 2)
            let radius: Int32
            if radiusPx.isFinite && radiusPx > 0 {
                let raw = max(0.0, ceil(Double(radiusPx) / scale - inwardEps))
                radius = min(Int32(min(raw, maxI32)), maxR)
            } else {
                radius = 0
            }

            let cx0F: Double
            let cy0F: Double
            let cx1F: Double
            let cy1F: Double
            if clipPx.count == 4 && clipPx.allSatisfy(\.isFinite) {
                if clipPx[2] <= clipPx[0] || clipPx[3] <= clipPx[1] {
                    return nil
                }
                cx0F = ceil(Double(clipPx[0]) / scale - inwardEps)
                cy0F = ceil(Double(clipPx[1]) / scale - inwardEps)
                cx1F = floor(Double(clipPx[2]) / scale + inwardEps)
                cy1F = floor(Double(clipPx[3]) / scale + inwardEps)
            } else {
                cx0F = 0.0
                cy0F = 0.0
                cx1F = Double(sw)
                cy1F = Double(sh)
            }
            let clipX0 = max(Int32(min(max(cx0F, 0.0), Double(sw))), x0)
            let clipY0 = max(Int32(min(max(cy0F, 0.0), Double(sh))), y0)
            let clipX1 = min(Int32(min(max(cx1F, 0.0), Double(sw))), x1)
            let clipY1 = min(Int32(min(max(cy1F, 0.0), Double(sh))), y1)
            guard clipX1 > clipX0, clipY1 > clipY0 else { return nil }

            return ElementRegion(
                x: x0,
                y: y0,
                width: width,
                height: height,
                radius: radius,
                clip: [clipX0, clipY0, clipX1, clipY1]
            )
        }

        /// True when at least one clipped horizontal span inside this element's rounded corner
        /// arcs has positive area.
        public var emitsAnyRect: Bool {
            guard clip.count == 4 else { return false }
            let (cx0, cy0, cx1, cy1) = (clip[0], clip[1], clip[2], clip[3])
            guard width > 0, height > 0, cx1 > cx0, cy1 > cy0 else { return false }
            let r = min(max(radius, 0), min(width / 2, height / 2))
            if r == 0 { return true }
            if height > r * 2 && cy0 < y + height - r && cy1 > y + r {
                return true
            }
            let radiusF = Double(r)
            let radiusSq = radiusF * radiusF
            func spanHits(_ dy: Double) -> Bool {
                let dx = sqrt(max(0.0, radiusSq - dy * dy))
                let inset = min(max(Int32(ceil(radiusF - dx)), 0), width / 2)
                let spanW = width - inset * 2
                return spanW > 0 && max(x + inset, cx0) < min(x + inset + spanW, cx1)
            }
            let topY0 = max(cy0, y)
            let topY1 = min(cy1, y + r)
            if topY1 > topY0 {
                let widestRow = topY1 - 1 - y
                if spanHits(Double(r - widestRow)) { return true }
            }
            let bottomY = y + height - r
            let botY0 = max(cy0, bottomY)
            let botY1 = min(cy1, y + height)
            if botY1 > botY0 {
                let widestRow = botY0 - bottomY
                if spanHits(Double(widestRow + 1)) { return true }
            }
            return false
        }
    }

    /// Unified Wayland blur region specification cached per surface.
    public enum BlurRegion: Sendable, Equatable {
        case empty
        case wholeSurface(RegionSpec)
        case elements([ElementRegion])

        /// True when `org_kde_kwin_blur::set_region(None)` (whole square surface) applies.
        public var isKdeFullSurface: Bool {
            if case .wholeSurface(let spec) = self {
                return !spec.isEmpty && spec.isSquare
            }
            return false
        }
    }

    /// Converts physical pixel size and display backing scale into surface-local logical coordinates.
    public static func logicalSurfaceSize(
        physicalSize: (UInt32, UInt32),
        windowScale: Float
    ) -> (Int32, Int32) {
        guard physicalSize.0 > 0, physicalSize.1 > 0,
              windowScale.isFinite, windowScale > 0
        else {
            return (0, 0)
        }
        let scale = Double(windowScale)
        let maxI32 = Double(Int32.max)
        let w = Int32(min(max((Double(physicalSize.0) / scale).rounded(), 1.0), maxI32))
        let h = Int32(min(max((Double(physicalSize.1) / scale).rounded(), 1.0), maxI32))
        return (w, h)
    }

    /// Normalizes a Wayland CSD bottom corner radius (in logical points) against `logicalSize`.
    public static func normalizeBottomCornerRadius(
        radiusPoints: Float,
        logicalSize: (Int32, Int32)
    ) -> Int32 {
        guard radiusPoints.isFinite, radiusPoints > 0,
              logicalSize.0 > 0, logicalSize.1 > 0
        else {
            return 0
        }
        let maxRadius = min(logicalSize.0 / 2, logicalSize.1)
        guard maxRadius > 0 else { return 0 }
        let rounded = Int32(min(max(ceil(radiusPoints), 0), Float(maxRadius)))
        return min(rounded, maxRadius)
    }

    /// Builds the list of surface-local logical rectangles covering a whole-surface `RegionSpec`.
    public static func buildBlurRects(_ spec: RegionSpec) -> [RegionRect] {
        let (w, h) = spec.logicalSize
        guard w > 0, h > 0 else { return [] }
        let r = min(max(spec.bottomCornerRadius, 0), min(w / 2, h))
        if r == 0 {
            return [RegionRect(x: 0, y: 0, width: w, height: h)]
        }

        var rects: [RegionRect] = []
        rects.reserveCapacity(Int(r) + 1)
        if h > r {
            rects.append(RegionRect(x: 0, y: 0, width: w, height: h - r))
        }

        let radiusF = Double(r)
        let radiusSq = radiusF * radiusF
        let yStart = h - r
        for row in 0..<r {
            let dy = Double(row + 1)
            let dx = sqrt(max(0.0, radiusSq - dy * dy))
            let inset = min(max(Int32(ceil(radiusF - dx)), 0), w / 2)
            let spanW = w - inset * 2
            if spanW > 0 {
                rects.append(RegionRect(x: inset, y: yStart + row, width: spanW, height: 1))
            }
        }

        if rects.isEmpty {
            rects.append(RegionRect(x: 0, y: 0, width: w, height: h))
        }
        return rects
    }

    /// Builds a `BlurRegion` from the frame's eligible `El.systemMaterial` blurs.
    public static func buildElementsRegion(
        materials: [WaylandMaterialBlur],
        hasMaterials: Bool,
        windowScale: Float,
        surfaceLogical: (Int32, Int32)
    ) -> BlurRegion {
        if !hasMaterials && materials.isEmpty {
            return .empty
        }
        if materials.isEmpty || surfaceLogical.0 <= 0 || surfaceLogical.1 <= 0 {
            return .elements([])
        }
        var elems: [ElementRegion] = []
        elems.reserveCapacity(materials.count)
        for m in materials {
            if m.opacity < minMaterialOpacity { continue }
            if let elem = ElementRegion.fromPhysical(
                rectPx: m.rect,
                radiusPx: m.radius,
                clipPx: m.clip,
                windowScale: windowScale,
                surfaceLogical: surfaceLogical
            ), elem.emitsAnyRect {
                elems.append(elem)
            }
        }
        return .elements(elems)
    }

    /// Builds the `wl_region` rectangle union for `region`, capped at `maxBlurRegionRects`.
    public static func buildBlurRegionRects(_ region: BlurRegion) -> [RegionRect] {
        switch region {
        case .empty:
            return []
        case .wholeSurface(let spec):
            var rects = buildBlurRects(spec)
            if rects.count > maxBlurRegionRects {
                rects.removeLast(rects.count - maxBlurRegionRects)
            }
            return rects
        case .elements(let elems):
            guard !elems.isEmpty else { return [] }
            var worstTotal = 0
            var roundedCount = 0
            for elem in elems {
                let r = min(max(elem.radius, 0), min(elem.width / 2, elem.height / 2))
                if r > 0 {
                    worstTotal = worstTotal.addingReportingOverflow(2 * Int(r) + 1).overflow ? Int.max : worstTotal + 2 * Int(r) + 1
                    roundedCount += 1
                } else {
                    worstTotal = worstTotal == Int.max ? Int.max : worstTotal + 1
                }
            }
            let overBudget = worstTotal > maxBlurRegionRects
            let perElemBudget: Int
            if overBudget && roundedCount > 0 {
                perElemBudget = max((max(0, maxBlurRegionRects - elems.count)) / roundedCount, 2)
            } else {
                perElemBudget = Int.max
            }
            var out: [RegionRect] = []
            out.reserveCapacity(min(worstTotal, maxBlurRegionRects))
            for elem in elems {
                if out.count >= maxBlurRegionRects { break }
                let r = min(max(elem.radius, 0), min(elem.width / 2, elem.height / 2))
                let step: Int32
                if overBudget && r > 0 {
                    let twoR = 2 * Int(r)
                    let divCeil = (twoR + perElemBudget - 1) / perElemBudget
                    step = Int32(min(max(divCeil, 1), Int(r)))
                } else {
                    step = 1
                }
                emitElementRects(elem, step: step, out: &out)
            }
            return out
        }
    }

    private static func pushClipped(
        _ out: inout [RegionRect],
        x: Int32,
        y: Int32,
        w: Int32,
        h: Int32,
        clip: [Int32]
    ) {
        guard out.count < maxBlurRegionRects, w > 0, h > 0, clip.count == 4 else { return }
        let ix0 = max(x, clip[0])
        let iy0 = max(y, clip[1])
        let ix1 = min(saturatingAdd(x, w), clip[2])
        let iy1 = min(saturatingAdd(y, h), clip[3])
        if ix1 > ix0 && iy1 > iy0 {
            out.append(RegionRect(x: ix0, y: iy0, width: ix1 - ix0, height: iy1 - iy0))
        }
    }

    private static func emitElementRects(_ elem: ElementRegion, step rawStep: Int32, out: inout [RegionRect]) {
        let step = max(rawStep, 1)
        let (x0, y0, w, h) = (elem.x, elem.y, elem.width, elem.height)
        guard w > 0, h > 0 else { return }
        let r = min(max(elem.radius, 0), min(w / 2, h / 2))
        if r == 0 {
            pushClipped(&out, x: x0, y: y0, w: w, h: h, clip: elem.clip)
            return
        }

        let radiusF = Double(r)
        let radiusSq = radiusF * radiusF

        var row: Int32 = 0
        while row < r {
            let stripH = min(r - row, step)
            let dy = Double(r - row)
            let dx = sqrt(max(0.0, radiusSq - dy * dy))
            let inset = min(max(Int32(ceil(radiusF - dx)), 0), w / 2)
            let spanW = w - inset * 2
            if spanW > 0 {
                pushClipped(&out, x: x0 + inset, y: y0 + row, w: spanW, h: stripH, clip: elem.clip)
            }
            row += stripH
        }

        if h > r * 2 {
            pushClipped(&out, x: x0, y: y0 + r, w: w, h: h - r * 2, clip: elem.clip)
        }

        let bottomY = y0 + h - r
        row = 0
        while row < r {
            let stripH = min(r - row, step)
            let dy = Double(row + stripH)
            let dx = sqrt(max(0.0, radiusSq - dy * dy))
            let inset = min(max(Int32(ceil(radiusF - dx)), 0), w / 2)
            let spanW = w - inset * 2
            if spanW > 0 {
                pushClipped(&out, x: x0 + inset, y: bottomY + row, w: spanW, h: stripH, clip: elem.clip)
            }
            row += stripH
        }
    }

    private static func saturatingAdd(_ a: Int32, _ b: Int32) -> Int32 {
        let (res, overflow) = a.addingReportingOverflow(b)
        if !overflow { return res }
        return b >= 0 ? Int32.max : Int32.min
    }

    private static func saturatingSub(_ a: Int32, _ b: Int32) -> Int32 {
        let (res, overflow) = a.subtractingReportingOverflow(b)
        if !overflow { return res }
        return b >= 0 ? Int32.min : Int32.max
    }
}

/// Narrow atomic Wayland blur protocol seam for off-screen unit testing of wire request order.
public protocol WaylandBlurSeam {
    associatedtype Region

    mutating func createRegion() -> Region?
    mutating func regionAdd(_ region: Region, rect: WaylandBlurRegionMath.RegionRect)
    mutating func regionDestroy(_ region: Region)

    mutating func extGetBackgroundEffect() -> Bool
    mutating func extSetBlurRegion(_ region: Region?)
    mutating func extDestroyEffect()

    mutating func kdeCreate() -> Bool
    mutating func kdeSetRegion(_ region: Region?)
    mutating func kdeCommit()
    mutating func kdeUnset()
    mutating func kdeRelease()
}

/// Pure eligibility policy and state machine for Wayland behind-window blur.
public enum WaylandBackdropPolicy {
    /// `ext_background_effect_manager_v1::capability::blur` bit (value 1).
    public static let extCapabilityBlur: UInt32 = 1

    /// Support bit matching upstream `WindowBackdrop::Blur.support_bit()`.
    public static let blurSupportBit: UInt8 = 1 << 3

    /// Which Wayland blur protocol is bound on the active display connection.
    public enum CompositorProtocol: Sendable, Equatable, Hashable {
        case none
        case extBackgroundEffect(blurCapable: Bool)
        case kdeKwinBlur

        public var supportsBlur: Bool {
            switch self {
            case .extBackgroundEffect(let capable): return capable
            case .kdeKwinBlur: return true
            case .none: return false
            }
        }
    }

    /// Runtime facts deciding whether Wayland compositor blur is supported and eligible.
    public struct Inputs: Sendable, Equatable {
        public var requested: WindowBackdrop
        public var isWayland: Bool
        public var transparent: Bool
        public var alphaMode: SurfaceCompositeAlphaMode?
        public var cpuPainter: Bool
        public var `protocol`: CompositorProtocol

        public init(
            requested: WindowBackdrop = .none,
            isWayland: Bool = true,
            transparent: Bool = true,
            alphaMode: SurfaceCompositeAlphaMode? = .preMultiplied,
            cpuPainter: Bool = false,
            protocol proto: CompositorProtocol = .none
        ) {
            self.requested = requested
            self.isWayland = isWayland
            self.transparent = transparent
            self.alphaMode = alphaMode
            self.cpuPainter = cpuPainter
            self.`protocol` = proto
        }
    }

    /// Explicit per-surface Wayland blur state.
    public enum BlurState: Sendable, Equatable {
        case inactive
        case activeExt(applied: WaylandBlurRegionMath.BlurRegion)
        case activeKde(applied: WaylandBlurRegionMath.BlurRegion)
        case closed
    }

    /// Lifecycle phase of a `wl_surface` with respect to per-element material blur.
    public enum SurfacePhase: Sendable, Equatable {
        case awaitingFirstFrame
        case presented
    }

    /// Outcome of syncing `SurfaceBlurTracker` for one surface.
    public struct BlurSync: Sendable, Equatable {
        public var active: WindowBackdrop
        public var supportedMask: UInt8
        public var materialBlurEnabled: Bool
        public var opaqueFallback: Bool
        public var needsCommit: Bool

        public init(
            active: WindowBackdrop,
            supportedMask: UInt8,
            materialBlurEnabled: Bool,
            opaqueFallback: Bool,
            needsCommit: Bool
        ) {
            self.active = active
            self.supportedMask = supportedMask
            self.materialBlurEnabled = materialBlurEnabled
            self.opaqueFallback = opaqueFallback
            self.needsCommit = needsCommit
        }
    }

    /// Decodes the raw `ext_background_effect_manager_v1::capabilities` bitfield.
    public static func extCapabilitiesHasBlur(_ rawBits: UInt32) -> Bool {
        (rawBits & extCapabilityBlur) != 0
    }

    /// Prefers `ext_background_effect_manager_v1` whenever present, falling back to KDE only when absent.
    public static func chooseProtocol(
        hasExt: Bool,
        extBlurCapable: Bool,
        hasKde: Bool
    ) -> CompositorProtocol {
        if hasExt {
            return .extBackgroundEffect(blurCapable: extBlurCapable)
        } else if hasKde {
            return .kdeKwinBlur
        } else {
            return .none
        }
    }

    /// An opaque configured surface can switch to translucent compositing.
    /// Activation still requires an actual translucent buffer.
    public static func hostSupportsBlur(_ inputs: Inputs) -> Bool {
        guard inputs.isWayland, !inputs.cpuPainter, inputs.`protocol`.supportsBlur,
              let alpha = inputs.alphaMode else { return false }
        return !inputs.transparent || alpha.isTranslucent
    }

    public static func surfaceSupportsBlur(_ inputs: Inputs) -> Bool {
        inputs.transparent && hostSupportsBlur(inputs)
    }

    /// Returns the `WindowBackdrop` support bitmask for `inputs`.
    public static func supportedMask(_ inputs: Inputs) -> UInt8 {
        hostSupportsBlur(inputs) ? blurSupportBit : 0
    }

    /// Only `WindowBackdrop.blur` activates on Wayland.
    public static func eligibleBackdrop(_ inputs: Inputs) -> WindowBackdrop? {
        if inputs.requested == .blur && surfaceSupportsBlur(inputs) {
            return .blur
        }
        return nil
    }

    /// Whether per-element `El.systemMaterial` shaped Wayland blur mode should be enabled.
    public static func shouldEnableWaylandBlurMaterials(
        inputs: Inputs,
        activeWindowBackdrop: WindowBackdrop,
        envMode: MaterialMode
    ) -> Bool {
        envMode != .fallback
            && inputs.requested == .none
            && activeWindowBackdrop == .none
            && surfaceSupportsBlur(inputs)
    }

    /// Whether a Linux transparent window whose requested backdrop could not activate must clear
    /// its surface to an opaque theme-matched fallback.
    public static func needsOpaqueFallback(
        isOverlay: Bool,
        transparent: Bool,
        requested: WindowBackdrop,
        active: WindowBackdrop
    ) -> Bool {
        !isOverlay && transparent && requested != .none && active == .none
    }

    /// Per-`wl_surface` state machine driving `ext_background_effect_v1` and `org_kde_kwin_blur_manager`.
    public struct SurfaceBlurTracker: Sendable, Equatable {
        public private(set) var state: BlurState = .inactive
        public private(set) var phase: SurfacePhase = .awaitingFirstFrame

        public init() {}

        public var isActive: Bool {
            switch state {
            case .activeExt, .activeKde: return true
            case .inactive, .closed: return false
            }
        }

        public var acceptsBackdropMaterials: Bool {
            phase == .presented
        }

        public mutating func noteFramePresented() {
            phase = .presented
        }

        /// Synchronizes whole-surface blur protocol state without per-element materials.
        public mutating func sync<S: WaylandBlurSeam>(
            inputs: Inputs,
            regionSpec: WaylandBlurRegionMath.RegionSpec,
            isOverlay: Bool,
            forceReapply: Bool,
            seam: inout S
        ) -> BlurSync {
            syncWithMaterials(
                inputs: inputs,
                wholeSurfaceSpec: regionSpec,
                materialRegion: .empty,
                envMode: .auto,
                isOverlay: isOverlay,
                forceReapply: forceReapply,
                seam: &seam
            )
        }

        /// Synchronizes capability, whole-surface blur, and (once presented) per-element materials.
        public mutating func syncBackdrop<S: WaylandBlurSeam>(
            inputs: Inputs,
            wholeSurfaceSpec: WaylandBlurRegionMath.RegionSpec,
            materialRegion: WaylandBlurRegionMath.BlurRegion,
            envMode: MaterialMode,
            isOverlay: Bool,
            forceReapply: Bool,
            seam: inout S
        ) -> BlurSync {
            let materials: WaylandBlurRegionMath.BlurRegion = (phase == .awaitingFirstFrame) ? .empty : materialRegion
            return syncWithMaterials(
                inputs: inputs,
                wholeSurfaceSpec: wholeSurfaceSpec,
                materialRegion: materials,
                envMode: envMode,
                isOverlay: isOverlay,
                forceReapply: forceReapply,
                seam: &seam
            )
        }

        /// Pre-present frame sync on this surface: marks the surface `presented` and applies
        /// `materialRegion` when `WindowBackdrop.none` is active.
        public mutating func syncFrameMaterials<S: WaylandBlurSeam>(
            inputs: Inputs,
            wholeSurfaceSpec: WaylandBlurRegionMath.RegionSpec,
            materialRegion: WaylandBlurRegionMath.BlurRegion,
            envMode: MaterialMode,
            isOverlay: Bool,
            seam: inout S
        ) -> BlurSync {
            noteFramePresented()
            return syncWithMaterials(
                inputs: inputs,
                wholeSurfaceSpec: wholeSurfaceSpec,
                materialRegion: materialRegion,
                envMode: envMode,
                isOverlay: isOverlay,
                forceReapply: false,
                seam: &seam
            )
        }

        /// Synchronizes blur protocol state against whole-surface `inputs` and per-element `materialRegion`.
        public mutating func syncWithMaterials<S: WaylandBlurSeam>(
            inputs: Inputs,
            wholeSurfaceSpec: WaylandBlurRegionMath.RegionSpec,
            materialRegion: WaylandBlurRegionMath.BlurRegion,
            envMode: MaterialMode,
            isOverlay: Bool,
            forceReapply: Bool,
            seam: inout S
        ) -> BlurSync {
            let supported = WaylandBackdropPolicy.supportedMask(inputs)
            if state == .closed {
                return BlurSync(
                    active: .none,
                    supportedMask: 0,
                    materialBlurEnabled: false,
                    opaqueFallback: WaylandBackdropPolicy.needsOpaqueFallback(
                        isOverlay: isOverlay,
                        transparent: inputs.transparent,
                        requested: inputs.requested,
                        active: .none
                    ),
                    needsCommit: false
                )
            }

            let wholeTarget = WaylandBackdropPolicy.eligibleBackdrop(inputs)
            var needsCommit = false
            let active: WindowBackdrop

            if wholeTarget == .blur {
                if wholeSurfaceSpec.isEmpty {
                    switch state {
                    case .activeExt(applied: .wholeSurface), .activeKde(applied: .wholeSurface):
                        active = .blur
                    default:
                        active = .none
                    }
                } else {
                    let applied = applyRegion(
                        protocol: inputs.`protocol`,
                        region: .wholeSurface(wholeSurfaceSpec),
                        forceReapply: forceReapply,
                        seam: &seam,
                        needsCommit: &needsCommit
                    )
                    active = applied ? .blur : .none
                }
            } else {
                let matEnabled = WaylandBackdropPolicy.shouldEnableWaylandBlurMaterials(
                    inputs: inputs,
                    activeWindowBackdrop: .none,
                    envMode: envMode
                )
                if matEnabled && materialRegion != .empty {
                    _ = applyRegion(
                        protocol: inputs.`protocol`,
                        region: materialRegion,
                        forceReapply: forceReapply,
                        seam: &seam,
                        needsCommit: &needsCommit
                    )
                } else {
                    needsCommit = deactivate(seam: &seam)
                }
                active = .none
            }

            let materialBlurEnabled = WaylandBackdropPolicy.shouldEnableWaylandBlurMaterials(
                inputs: inputs,
                activeWindowBackdrop: active,
                envMode: envMode
            )
            let opaqueFallback = WaylandBackdropPolicy.needsOpaqueFallback(
                isOverlay: isOverlay,
                transparent: inputs.transparent,
                requested: inputs.requested,
                active: active
            )
            return BlurSync(
                active: active,
                supportedMask: supported,
                materialBlurEnabled: materialBlurEnabled,
                opaqueFallback: opaqueFallback,
                needsCommit: needsCommit
            )
        }

        /// Destroys any active per-surface blur object and marks the surface closed.
        @discardableResult
        public mutating func close<S: WaylandBlurSeam>(seam: inout S) -> Bool {
            if state == .closed { return false }
            let sent = deactivate(seam: &seam)
            state = .closed
            return sent
        }

        private mutating func applyRegion<S: WaylandBlurSeam>(
            protocol proto: CompositorProtocol,
            region: WaylandBlurRegionMath.BlurRegion,
            forceReapply: Bool,
            seam: inout S,
            needsCommit: inout Bool
        ) -> Bool {
            switch proto {
            case .extBackgroundEffect(blurCapable: true):
                return syncExt(desired: region, forceReapply: forceReapply, seam: &seam, needsCommit: &needsCommit)
            case .kdeKwinBlur:
                return syncKde(desired: region, forceReapply: forceReapply, seam: &seam, needsCommit: &needsCommit)
            case .extBackgroundEffect(blurCapable: false), .none:
                needsCommit = deactivate(seam: &seam) || needsCommit
                return false
            }
        }

        private mutating func deactivate<S: WaylandBlurSeam>(seam: inout S) -> Bool {
            switch state {
            case .activeExt:
                seam.extDestroyEffect()
                state = .inactive
                return true
            case .activeKde:
                seam.kdeUnset()
                seam.kdeRelease()
                state = .inactive
                return true
            case .inactive, .closed:
                return false
            }
        }

        private mutating func syncExt<S: WaylandBlurSeam>(
            desired: WaylandBlurRegionMath.BlurRegion,
            forceReapply: Bool,
            seam: inout S,
            needsCommit: inout Bool
        ) -> Bool {
            switch state {
            case .activeExt(let applied) where !forceReapply && applied == desired:
                return true
            case .activeKde:
                needsCommit = deactivate(seam: &seam) || needsCommit
            case .inactive, .activeExt, .closed:
                break
            }

            let rects = WaylandBlurRegionMath.buildBlurRegionRects(desired)
            let effective: WaylandBlurRegionMath.BlurRegion
            switch desired {
            case .elements where rects.isEmpty:
                effective = .elements([])
            case .wholeSurface where rects.isEmpty, .empty where rects.isEmpty:
                needsCommit = deactivate(seam: &seam) || needsCommit
                return false
            default:
                effective = desired
            }

            if !forceReapply, case .activeExt(let applied) = state, applied == effective {
                return true
            }
            guard let region = seam.createRegion() else {
                if case .activeExt = state { return true }
                return false
            }
            for rect in rects {
                seam.regionAdd(region, rect: rect)
            }
            if state == .inactive && !seam.extGetBackgroundEffect() {
                seam.regionDestroy(region)
                return false
            }
            seam.extSetBlurRegion(region)
            seam.regionDestroy(region)
            state = .activeExt(applied: effective)
            needsCommit = true
            return true
        }

        private mutating func syncKde<S: WaylandBlurSeam>(
            desired: WaylandBlurRegionMath.BlurRegion,
            forceReapply: Bool,
            seam: inout S,
            needsCommit: inout Bool
        ) -> Bool {
            switch state {
            case .activeKde(let applied):
                if !forceReapply && applied == desired {
                    return true
                }
                if !forceReapply && applied.isKdeFullSurface && desired.isKdeFullSurface {
                    state = .activeKde(applied: desired)
                    return true
                }
            case .activeExt:
                needsCommit = deactivate(seam: &seam) || needsCommit
            case .inactive, .closed:
                break
            }

            if desired.isKdeFullSurface {
                let creating = (state == .inactive)
                if creating && !seam.kdeCreate() {
                    return false
                }
                seam.kdeSetRegion(nil)
                seam.kdeCommit()
                state = .activeKde(applied: desired)
                needsCommit = true
                return true
            }

            let rects = WaylandBlurRegionMath.buildBlurRegionRects(desired)
            if rects.isEmpty {
                needsCommit = deactivate(seam: &seam) || needsCommit
                return false
            }
            let creating = (state == .inactive)
            if creating && !seam.kdeCreate() {
                return false
            }
            guard let region = seam.createRegion() else {
                if creating {
                    seam.kdeUnset()
                    seam.kdeRelease()
                    state = .inactive
                    needsCommit = true
                    return false
                }
                return true
            }
            for rect in rects {
                seam.regionAdd(region, rect: rect)
            }
            seam.kdeSetRegion(region)
            seam.kdeCommit()
            seam.regionDestroy(region)
            state = .activeKde(applied: desired)
            needsCommit = true
            return true
        }
    }

    /// Per-surface Wayland blur holder backed by `LayerShellSharedGlobals` instead of a separate
    /// thread-local display controller, supporting draining capability updates while an overlay is
    /// hidden (`platform/wayland/backdrop/wire.rs::SurfaceBlur`, `9fd4eb80a`).
    public struct SharedSurfaceBlur: Sendable {
        public let globals: LayerShellSharedGlobals
        public private(set) var tracker = SurfaceBlurTracker()
        public private(set) var lastCapabilityGen: UInt64
        public private(set) var isClosed: Bool = false

        public init(
            globals: LayerShellSharedGlobals,
            initialExtCapabilities: UInt32 = 0
        ) {
            self.globals = globals
            self.lastCapabilityGen = globals.ensureBlurBound(initialExtCapabilities: initialExtCapabilities)
        }

        /// Returns a lightweight handle that keeps this display's shared Wayland globals alive
        /// across overlay hide/show cycles without retaining per-surface proxies.
        public func globalsHandle() -> LayerShellSharedGlobalsHandle {
            globals.handle()
        }

        /// Dispatches queued events on `globals` and returns `true` if blur capability changed
        /// since this surface last synced (`SurfaceBlur::poll_capability_change`, `9fd4eb80a`).
        @discardableResult
        public mutating func pollCapabilityChange() -> Bool {
            let (_, capabilityGen) = globals.dispatchBlur()
            return capabilityGen != lastCapabilityGen
        }

        /// Drains blur capability updates while an overlay or window is hidden (`overlay/draw/mod.rs`
        /// calling `poll_wayland_backdrop` while hidden, `9fd4eb80a`), returning `true` if capability
        /// changed and advancing `lastCapabilityGen` when `acknowledge` is true.
        @discardableResult
        public mutating func drainWhileHidden(acknowledge: Bool = true) -> Bool {
            let (_, capabilityGen) = globals.dispatchBlur()
            let changed = capabilityGen != lastCapabilityGen
            if acknowledge {
                lastCapabilityGen = capabilityGen
            }
            return changed
        }

        public var needsWakeOnRead: Bool {
            !isClosed && globals.blurNeedsWakeOnRead()
        }

        public var hasPendingEvents: Bool {
            !isClosed && globals.blurHasPendingEvents(lastCapabilityGen: lastCapabilityGen)
        }

        /// Synchronizes blur state against `globals` and `seam`, flushing `globals` when needed.
        public mutating func sync<S: WaylandBlurSeam>(
            requested: WindowBackdrop,
            transparent: Bool,
            alphaMode: SurfaceCompositeAlphaMode?,
            cpuPainter: Bool,
            regionSpec: WaylandBlurRegionMath.RegionSpec,
            materialRegion: WaylandBlurRegionMath.BlurRegion = .empty,
            envMode: MaterialMode = .auto,
            isOverlay: Bool = false,
            forceReapply: Bool = false,
            presentingFrame: Bool = false,
            seam: inout S
        ) -> BlurSync {
            if isClosed {
                return BlurSync(
                    active: .none,
                    supportedMask: 0,
                    materialBlurEnabled: false,
                    opaqueFallback: WaylandBackdropPolicy.needsOpaqueFallback(
                        isOverlay: isOverlay,
                        transparent: transparent,
                        requested: requested,
                        active: .none
                    ),
                    needsCommit: false
                )
            }
            let (proto, capabilityGen) = globals.dispatchBlur()
            lastCapabilityGen = capabilityGen
            let inputs = Inputs(
                requested: requested,
                isWayland: true,
                transparent: transparent,
                alphaMode: alphaMode,
                cpuPainter: cpuPainter,
                protocol: proto
            )
            let effectiveMaterials: WaylandBlurRegionMath.BlurRegion =
                (presentingFrame || tracker.acceptsBackdropMaterials) ? materialRegion : .empty
            let outcome: BlurSync
            if presentingFrame {
                outcome = tracker.syncFrameMaterials(
                    inputs: inputs,
                    wholeSurfaceSpec: regionSpec,
                    materialRegion: effectiveMaterials,
                    envMode: envMode,
                    isOverlay: isOverlay,
                    seam: &seam
                )
            } else {
                outcome = tracker.syncBackdrop(
                    inputs: inputs,
                    wholeSurfaceSpec: regionSpec,
                    materialRegion: effectiveMaterials,
                    envMode: envMode,
                    isOverlay: isOverlay,
                    forceReapply: forceReapply,
                    seam: &seam
                )
            }
            if outcome.needsCommit {
                globals.flushBlur()
            }
            return outcome
        }

        /// Destroys any active blur proxies before `wl_surface.destroy()` and flushes `globals`.
        public mutating func markClosed<S: WaylandBlurSeam>(seam: inout S) {
            guard !isClosed else { return }
            isClosed = true
            if tracker.close(seam: &seam) {
                globals.flushBlur()
            }
        }

        /// Kept for teardown call sites; blur managers live on `LayerShellSharedGlobals` and tear
        /// down automatically when the last holder drops (`backdrop/wire.rs::shutdown`, `9fd4eb80a`).
        public static func shutdown() {}
    }
}
