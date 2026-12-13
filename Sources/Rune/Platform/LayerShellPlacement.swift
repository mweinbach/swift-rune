import Foundation
import RuneMotion

// =============================================================================
// Wayland `zwlr_layer_shell_v1` bars, docks & pointer placement
// (`overlay/wayland_layer.rs`, `platform/layer_shell_machine/placement.rs`,
//  `overlay/options.rs::clamp_at_pointer`, `overlay/placement.rs::pointer_in_work_area`;
//  upstream `68ec9b5e6`, `ae992b12f`)
// =============================================================================

// MARK: - Layer choice & exclusive zone (`overlay/wayland_layer.rs`)

/// Which `zwlr_layer_shell_v1` layer a Wayland layer-shell overlay sits on (`WaylandLayer`).
///
/// Raw values match `zwlr_layer_shell_v1::layer` and `GtkLayerShellLayer`. Ignored on
/// non-Wayland platforms and on compositors without `zwlr_layer_shell_v1`.
public enum WaylandLayer: Int32, Sendable, Hashable, CaseIterable {
    /// Below the desktop wallpaper.
    case background = 0
    /// Above the wallpaper, below normal tiled and floating windows.
    case bottom = 1
    /// Above normal windows, below fullscreen windows: the usual layer for bars, panels and docks.
    case top = 2
    /// Above fullscreen windows: Rune's default for HUDs and capsules.
    case overlay = 3

    public static let `default`: WaylandLayer = .overlay
}

/// How a Wayland layer-shell overlay interacts with compositor exclusive zones
/// (`zwlr_layer_surface_v1.set_exclusive_zone`, `ExclusiveZone`).
public enum ExclusiveZone: Sendable, Hashable {
    /// `-1` for `.fullDisplay`, `0` for every other placement.
    case auto
    /// Reserve no space (`0`) and stay clear of other surfaces' exclusive zones.
    case none
    /// Reserve `points` logical pixels along the anchored edge. Clamped to `0...Int32.max`.
    case reserve(UInt32)
    /// Ignore other surfaces' exclusive zones (`-1`).
    case ignore

    public static let `default`: ExclusiveZone = .auto

    /// Converts a raw `set_exclusive_zone` integer: negative → `.ignore`, `0` → `.none`,
    /// positive → `.reserve` (`ExclusiveZone::from_raw`).
    public static func fromRaw(_ zone: Int32) -> ExclusiveZone {
        if zone < 0 { return .ignore }
        if zone == 0 { return .none }
        return .reserve(UInt32(zone))
    }

    /// `impl From<i32> for ExclusiveZone`.
    public init(raw zone: Int32) { self = ExclusiveZone.fromRaw(zone) }

    /// Signed integer passed to `zwlr_layer_surface_v1.set_exclusive_zone` (`ExclusiveZone::resolve`).
    public func resolve(_ placement: OverlayPlacement?) -> Int32 {
        switch self {
        case .auto:
            switch placement {
            case .fullDisplay: return -1
            case .edge, .edgeAligned, .rect, .atPointer, .followPointer, nil: return 0
            }
        case .none: return 0
        case let .reserve(points): return points > UInt32(Int32.max) ? Int32.max : Int32(points)
        case .ignore: return -1
        }
    }
}

/// Owned Wayland layer-shell bar/dock configuration stored on `OverlayOptions`
/// (`WaylandLayerConfig`).
public struct WaylandLayerConfig: Sendable, Hashable {
    public var layer: WaylandLayer
    public var exclusiveZone: ExclusiveZone
    public var spanEdge: Bool
    private var insets: SIMD2<Float>?

    /// Start and end along a spanned edge. Negative margins are valid for
    /// compositor geometry. Invalid input leaves the previous pair intact.
    public var spanInsets: (Float, Float)? {
        get { insets.map { ($0.x, $0.y) } }
        set {
            guard let pair = newValue else { insets = nil; return }
            if let value = WaylandLayerSizing.sanitizeSpanInsets(pair.0, pair.1) {
                insets = SIMD2(value.0, value.1)
            }
        }
    }

    public init(layer: WaylandLayer = .overlay, exclusiveZone: ExclusiveZone = .auto,
                spanEdge: Bool = false, spanInsets: (Float, Float)? = nil) {
        self.layer = layer
        self.exclusiveZone = exclusiveZone
        self.spanEdge = spanEdge
        self.spanInsets = spanInsets
    }
}

/// Which logical axes the compositor sizes (via `set_size(0, h)`, `set_size(w, 0)` or
/// `set_size(0, 0)`) instead of the client's spec size or content sizing (`CompositorSizedAxes`).
public struct CompositorSizedAxes: Sendable, Hashable {
    public var width: Bool
    public var height: Bool

    public init(width: Bool, height: Bool) {
        self.width = width
        self.height = height
    }

    public static let none = CompositorSizedAxes(width: false, height: false)
    public static let both = CompositorSizedAxes(width: true, height: true)
    public static let widthAxis = CompositorSizedAxes(width: true, height: false)
    public static let heightAxis = CompositorSizedAxes(width: false, height: true)

    public var any: Bool { width || height }

    /// Which axes are stretched across the output for `placement` and `spanEdge`.
    public static func forPlacement(edge: ScreenEdge, placement: OverlayPlacement?, spanEdge: Bool) -> CompositorSizedAxes {
        func along(_ e: ScreenEdge) -> CompositorSizedAxes {
            switch e {
            case .top, .bottom: return .widthAxis
            case .left, .right: return .heightAxis
            }
        }
        switch placement {
        case .fullDisplay: return .both
        case .rect, .atPointer, .followPointer: return .none
        case let .edge(e, _), let .edgeAligned(e, _, _, _): return spanEdge ? along(e) : .none
        case nil: return spanEdge ? along(edge) : .none
        }
    }
}

extension ContentSizing {
    /// Strips any compositor-owned axis so content sizing fits only client-sized axes
    /// (`ContentSizing::without_compositor_axes`).
    public func withoutCompositorAxes(_ stretched: CompositorSizedAxes) -> ContentSizing {
        switch (fitsWidth && !stretched.width, fitsHeight && !stretched.height) {
        case (true, true): return .fit
        case (false, true): return .fitHeight
        case (true, false): return .fitWidth
        case (false, false): return .fixed
        }
    }
}

public enum WaylandLayerSizing {
    /// Side inset for an edge placement, used as both perpendicular margins when `spanEdge`
    /// stretches an overlay along its edge (`inset_for_placement`).
    public static func insetForPlacement(at: OverlayGeometry.Placement, placement: OverlayPlacement?) -> Float {
        switch placement {
        case let .edgeAligned(_, _, _, inset): return inset
        case .edge: return at.inset
        case nil: return at.inset
        case .rect, .fullDisplay, .atPointer, .followPointer: return 0
        }
    }

    /// Base logical size before content measurement: stretched axes take `liveSize` once
    /// configured, else the output span `area - 2 * inset` (`stretched_base_size`).
    public static func sanitizeSpanInsets(_ start: Float, _ end: Float) -> (Float, Float)? {
        guard start.isFinite, end.isFinite else { return nil }
        return (start == 0 ? 0 : start, end == 0 ? 0 : end)
    }

    public static func resolveSpanInsets(fallbackInset: Float, spanInsets: (Float, Float)?) -> (Float, Float) {
        if let pair = spanInsets, let clean = sanitizeSpanInsets(pair.0, pair.1) { return clean }
        let fallback = fallbackInset.isFinite ? fallbackInset : 0
        return (fallback, fallback)
    }

    public static func spanInsetsForPlacement(at: OverlayGeometry.Placement, placement: OverlayPlacement?,
                                              spanInsets: (Float, Float)?) -> (Float, Float) {
        switch placement {
        case .rect, .fullDisplay, .atPointer, .followPointer: return (0, 0)
        case .edge, .edgeAligned, nil:
            return resolveSpanInsets(fallbackInset: insetForPlacement(at: at, placement: placement),
                                     spanInsets: spanInsets)
        }
    }

    /// Symmetric inset overload retained for existing callers.
    public static func stretchedBaseSize(
        stretched: CompositorSizedAxes, canvasSize: (Float, Float),
        liveSize: (Float, Float)?, area: (Float, Float)?, inset: Float
    ) -> (Float, Float) {
        stretchedBaseSize(stretched: stretched, canvasSize: canvasSize, liveSize: liveSize,
                          area: area, insets: (inset, inset))
    }

    public static func stretchedBaseSize(
        stretched: CompositorSizedAxes, canvasSize: (Float, Float),
        liveSize: (Float, Float)?, area: (Float, Float)?, insets: (Float, Float)
    ) -> (Float, Float) {
        let start = insets.0.isFinite ? Double(insets.0) : 0
        let end = insets.1.isFinite ? Double(insets.1) : 0
        let sum = max(start + end, 0)
        func axis(_ enabled: Bool, base: Float, live: Float?, length: Float?) -> Float {
            let fallback = base.isFinite ? max(base, 1) : 1
            guard enabled else { return fallback }
            if let live, live.isFinite, live > 0 { return max(live, 1) }
            guard let length, length.isFinite else { return fallback }
            return min(max(length, 1), Float(max(1, Double(length) - sum)))
        }
        return (axis(stretched.width, base: canvasSize.0, live: liveSize?.0, length: area?.0),
                axis(stretched.height, base: canvasSize.1, live: liveSize?.1, length: area?.1))
    }

    public static func shouldRecreateLayer(
        currentDisplay: DisplayTarget,
        currentLayer: WaylandLayer,
        supportsSetLayer: Bool,
        requestedDisplay: DisplayTarget?,
        requestedLayer: WaylandLayer?,
        isLayer: Bool
    ) -> Bool {
        guard isLayer else { return false }
        let displayChanged = requestedDisplay.map { $0 != currentDisplay } ?? false
        let layerNeedsRecreate = !supportsSetLayer && (requestedLayer.map { $0 != currentLayer } ?? false)
        return displayChanged || layerNeedsRecreate
    }
}

// MARK: - Pointer placement (`overlay/options.rs`, `overlay/placement.rs`)

extension OverlayGeometry {
    /// Clamps an overlay of logical `size` anchored at `pointer + offset` inside logical `area`;
    /// centers when `pointer` is absent or non-finite (`clamp_at_pointer`).
    public static func clampAtPointer(size: (Float, Float), offset: Vec2, pointer: (Float, Float)?, area: (Float, Float)) -> (Float, Float) {
        placeAtPointer(size: size, offset: offset, pointer: pointer, area: area, policy: .clamp)
    }

    /// Resolve a logical origin on each axis independently. With no valid
    /// pointer, all policies center the overlay in the usable rectangle.
    public static func placeAtPointer(
        size: (Float, Float), offset: Vec2, pointer: (Float, Float)?,
        area: (Float, Float), policy: PointerEdgePolicy
    ) -> (Float, Float) {
        let w: Float = size.0.isFinite ? max(size.0, 1) : 1
        let h: Float = size.1.isFinite ? max(size.1, 1) : 1
        let aw: Float = area.0.isFinite && area.0 > 0 ? area.0 : 0
        let ah: Float = area.1.isFinite && area.1 > 0 ? area.1 : 0
        let maxX = max(aw - w, 0)
        let maxY = max(ah - h, 0)
        if let p = pointer, p.0.isFinite, p.1.isFinite {
            let (px, py) = p
            let dx: Float = offset.x.isFinite ? offset.x : 0
            let dy: Float = offset.y.isFinite ? offset.y : 0
            return (policy.position(px, by: dx, length: w, extent: aw),
                    policy.position(py, by: dy, length: h, extent: ah))
        }
        return (maxX / 2, maxY / 2)
    }

    /// Display-local `[x, y, w, h]` using `pointer` (same local logical space) for
    /// `.atPointer` (`local_rect_with_pointer`).
    public static func localRectWithPointer(at: Placement, placement: OverlayPlacement?, area: Vec2, pointer: (Float, Float)?) -> [Float] {
        localRectWithPointer(at: at, placement: placement, area: area, pointer: pointer, policy: .clamp)
    }

    public static func localRectWithPointer(
        at: Placement, placement: OverlayPlacement?, area: Vec2,
        pointer: (Float, Float)?, policy: PointerEdgePolicy
    ) -> [Float] {
        if let offset = placement?.pointerOffset {
            let w = max(at.size.x, 1), h = max(at.size.y, 1)
            let (x, y) = placeAtPointer(size: (w, h), offset: offset, pointer: pointer, area: (area.x, area.y), policy: policy)
            return [x, y, w, h]
        }
        return localRect(at: at, placement: placement, area: area)
    }

    /// Like `localRectFor`, with `pointer` for `.atPointer` (`sizing::local_rect_for_pointer`).
    public static func localRectForPointer(
        at: Placement,
        placement: OverlayPlacement?,
        area: Vec2,
        sizing: ContentSizing,
        pointer: (Float, Float)?
    ) -> [Float] {
        localRectForPointer(at: at, placement: placement, area: area, sizing: sizing, pointer: pointer, policy: .clamp)
    }

    public static func localRectForPointer(
        at: Placement, placement: OverlayPlacement?, area: Vec2, sizing: ContentSizing,
        pointer: (Float, Float)?, policy: PointerEdgePolicy
    ) -> [Float] {
        if placement?.pointerOffset != nil {
            return localRectWithPointer(at: at, placement: placement, area: area, pointer: pointer, policy: policy)
        }
        return OverlaySizing.localRectFor(at: at, placement: placement, area: area, sizing: sizing)
    }

    /// Converts a desktop physical `pointer` into logical points relative to `workArea` when it
    /// lies within `display` (`placement::pointer_in_work_area`).
    public static func pointerInWorkArea(
        display: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        workArea: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        scale rawScale: Double,
        pointer: (Int32, Int32)?
    ) -> (Float, Float)? {
        guard let p = pointer else { return nil }
        let (px, py) = p
        let (dx, dy) = display.origin
        let (dw, dh) = display.size
        if Int64(px) < Int64(dx) || Int64(py) < Int64(dy)
            || Int64(px) >= Int64(dx) + Int64(dw) || Int64(py) >= Int64(dy) + Int64(dh) {
            return nil
        }
        return projectPointerToWorkArea(workArea: workArea, scale: rawScale, pointer: p)
    }

    /// Keep off-monitor positions so clamping pins a live follower to
    /// the nearest edge instead of moving it back to the center.
    public static func projectPointerToWorkArea(
        workArea: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        scale rawScale: Double,
        pointer: (Int32, Int32)?
    ) -> (Float, Float)? {
        guard let (px, py) = pointer else { return nil }
        let scale = rawScale.isFinite && rawScale > 0 ? rawScale : 1
        let (wx, wy) = workArea.origin
        return (Float((Double(px) - Double(wx)) / scale), Float((Double(py) - Double(wy)) / scale))
    }

    /// Physical desktop origin for `.atPointer` inside `workArea` from a desktop physical `pointer`
    /// (`placement::position_in_with_pointer`, `AtPointer` arm).
    public static func atPointerPosition(
        display: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        workArea: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        scale rawScale: Double,
        size: (Float, Float),
        offset: Vec2,
        pointer: (Int32, Int32)?,
        projectOutside: Bool = false
    ) -> (Int32, Int32) {
        atPointerPosition(display: display, workArea: workArea, scale: rawScale, size: size,
                          offset: offset, pointer: pointer, projectOutside: projectOutside, policy: .clamp)
    }

    public static func atPointerPosition(
        display: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        workArea: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        scale rawScale: Double,
        size: (Float, Float),
        offset: Vec2,
        pointer: (Int32, Int32)?,
        projectOutside: Bool = false, policy: PointerEdgePolicy
    ) -> (Int32, Int32) {
        // Overflow tracks a cursor over the taskbar up to the true monitor edge.
        let bounds = policy == .allowOverflow ? display : workArea
        let scale = rawScale.isFinite && rawScale > 0 ? rawScale : 1
        let area = (Float(Double(bounds.size.0) / scale), Float(Double(bounds.size.1) / scale))
        let local = projectOutside
            ? projectPointerToWorkArea(workArea: bounds, scale: scale, pointer: pointer)
            : pointerInWorkArea(display: display, workArea: bounds, scale: scale, pointer: pointer)
        let (lx, ly) = placeAtPointer(size: size, offset: offset, pointer: local, area: area, policy: policy)
        let x = Double(bounds.origin.0) + (Double(lx) * scale).rounded()
        let y = Double(bounds.origin.1) + (Double(ly) * scale).rounded()
        return (Int32(max(Double(Int32.min), min(Double(Int32.max), x))),
                Int32(max(Double(Int32.min), min(Double(Int32.max), y))))
    }
}

// MARK: - Layer-surface geometry (`platform/layer_shell_machine/placement.rs`)

public enum LayerShellPlacement {
    /// Edges passed to `zwlr_layer_surface_v1.set_anchor` (`LayerAnchor`).
    public struct Anchor: Sendable, Hashable {
        public var top: Bool
        public var bottom: Bool
        public var left: Bool
        public var right: Bool

        public init(top: Bool, bottom: Bool, left: Bool, right: Bool) {
            self.top = top
            self.bottom = bottom
            self.left = left
            self.right = right
        }

        public static let none = Anchor(top: false, bottom: false, left: false, right: false)
        public static let all = Anchor(top: true, bottom: true, left: true, right: true)
        public static let topLeft = Anchor(top: true, bottom: false, left: true, right: false)

        /// `GTK_LAYER_SHELL_EDGE_{LEFT,RIGHT,TOP,BOTTOM}` bits (1, 2, 4, 8) for the C host.
        public var gtkMask: Int32 {
            (left ? 1 : 0) | (right ? 2 : 0) | (top ? 4 : 0) | (bottom ? 8 : 0)
        }
    }

    /// Margins passed to `set_margin` in `(top, right, bottom, left)` order.
    public struct Margins: Sendable, Hashable {
        public var top: Int32
        public var right: Int32
        public var bottom: Int32
        public var left: Int32

        public init(_ top: Int32, _ right: Int32, _ bottom: Int32, _ left: Int32) {
            self.top = top
            self.right = right
            self.bottom = bottom
            self.left = left
        }

        public static let zero = Margins(0, 0, 0, 0)
    }

    /// Resolved `zwlr_layer_surface_v1` configure inputs and derived output-local origin (`LayerGeometry`).
    public struct Geometry: Sendable, Hashable {
        /// Requested logical width passed to `set_size` (`0` when compositor-stretched).
        public var width: UInt32
        /// Requested logical height passed to `set_size` (`0` when compositor-stretched).
        public var height: UInt32
        public var anchor: Anchor
        public var margins: Margins
        public var exclusiveZone: Int32
        /// Surface top-left in output-local logical points, when derivable.
        public var origin: Vec2?

        public init(width: UInt32, height: UInt32, anchor: Anchor, margins: Margins, exclusiveZone: Int32, origin: Vec2?) {
            self.width = width
            self.height = height
            self.anchor = anchor
            self.margins = margins
            self.exclusiveZone = exclusiveZone
            self.origin = origin
        }

        public var size: (UInt32, UInt32) { (width, height) }
    }

    /// Whether a live layer change can use `zwlr_layer_surface_v1.set_layer` (v2+) instead of
    /// recreating the surface (`supports_live_layer_change`).
    public static func supportsLiveLayerChange(layerSurfaceVersion: UInt32) -> Bool {
        layerSurfaceVersion >= 2
    }

    static func roundMargin(_ value: Float) -> Int32 {
        guard value.isFinite else { return 0 }
        let r = Double(value).rounded()
        return Int32(max(Double(Int32.min), min(Double(Int32.max), r)))
    }

    static func nonZeroDim(_ value: Float) -> UInt32 {
        guard value.isFinite else { return 1 }
        let c = max(Double(value).rounded(.up), 1)
        return UInt32(min(c, Double(UInt32.max)))
    }

    /// Geometry with the default layer config (`compute`).
    public static func compute(
        at: OverlayGeometry.Placement,
        placement: OverlayPlacement?,
        outputArea: (Float, Float)?,
        pointerAnchor: (Float, Float)?
    ) -> Geometry {
        computeWith(at: at, placement: placement, layer: WaylandLayerConfig(), outputArea: outputArea, pointerAnchor: pointerAnchor)
    }

    /// Computes size, anchors, margins, exclusive zone and output-local origin (`compute_with`).
    ///
    /// `.atPointer` anchors `top | left` and clamps inside `outputArea` when `pointerAnchor` is
    /// finite, else uses empty anchors so the compositor centers it. Edge placements with
    /// `layer.spanEdge` anchor both perpendicular edges with `inset` margins and a `0` size axis.
    public static func computeWith(
        at: OverlayGeometry.Placement,
        placement: OverlayPlacement?,
        layer: WaylandLayerConfig,
        outputArea: (Float, Float)?,
        pointerAnchor: (Float, Float)?
    ) -> Geometry {
        computeWith(at: at, placement: placement, layer: layer, outputArea: outputArea,
                    pointerAnchor: pointerAnchor, policy: .clamp)
    }

    public static func computeWith(
        at: OverlayGeometry.Placement,
        placement: OverlayPlacement?,
        layer: WaylandLayerConfig,
        outputArea: (Float, Float)?,
        pointerAnchor: (Float, Float)?,
        policy: PointerEdgePolicy
    ) -> Geometry {
        let zone = layer.exclusiveZone.resolve(placement)
        switch placement {
        case .fullDisplay:
            return Geometry(width: 0, height: 0, anchor: .all, margins: .zero, exclusiveZone: zone, origin: Vec2(0, 0))
        case let .rect(rect):
            let left = roundMargin(rect.x), top = roundMargin(rect.y)
            return Geometry(width: nonZeroDim(at.size.x), height: nonZeroDim(at.size.y), anchor: .topLeft,
                            margins: Margins(top, 0, 0, left), exclusiveZone: zone, origin: Vec2(Float(left), Float(top)))
        case let .atPointer(offset), let .followPointer(offset):
            let w: Float = at.size.x.isFinite ? max(at.size.x, 1) : 1
            let h: Float = at.size.y.isFinite ? max(at.size.y, 1) : 1
            let sw = UInt32(min(Double(w).rounded(.up), Double(UInt32.max)))
            let sh = UInt32(min(Double(h).rounded(.up), Double(UInt32.max)))
            if let p = pointerAnchor, p.0.isFinite, p.1.isFinite {
                let (px, py) = p
                let local: (Float, Float)
                if let area = outputArea {
                    local = OverlayGeometry.placeAtPointer(size: (w, h), offset: offset, pointer: (px, py), area: area, policy: policy)
                } else {
                    let dx: Float = offset.x.isFinite ? offset.x : 0
                    let dy: Float = offset.y.isFinite ? offset.y : 0
                    local = (policy.position(px, by: dx, length: w, extent: nil),
                             policy.position(py, by: dy, length: h, extent: nil))
                }
                let left = roundMargin(local.0), top = roundMargin(local.1)
                return Geometry(width: sw, height: sh, anchor: .topLeft, margins: Margins(top, 0, 0, left),
                                exclusiveZone: zone, origin: Vec2(Float(left), Float(top)))
            }
            let origin = outputArea.map { area -> Vec2 in
                let aw: Float = area.0.isFinite && area.0 > 0 ? area.0 : 0
                let ah: Float = area.1.isFinite && area.1 > 0 ? area.1 : 0
                return Vec2((max(aw - w, 0) / 2).rounded(), (max(ah - h, 0) / 2).rounded())
            }
            return Geometry(width: sw, height: sh, anchor: .none, margins: .zero, exclusiveZone: zone, origin: origin)
        case let .edge(edge, margin):
            var eff = at
            eff.edge = edge
            eff.margin = margin
            return edgeGeometry(eff, spanEdge: layer.spanEdge, spanInsets: layer.spanInsets,
                                outputArea: outputArea, exclusiveZone: zone)
        case let .edgeAligned(edge, margin, align, inset):
            let eff = OverlayGeometry.Placement(size: at.size, edge: edge, margin: margin, align: align, inset: inset)
            return edgeGeometry(eff, spanEdge: layer.spanEdge, spanInsets: layer.spanInsets,
                                outputArea: outputArea, exclusiveZone: zone)
        case nil:
            return edgeGeometry(at, spanEdge: layer.spanEdge, spanInsets: layer.spanInsets,
                                outputArea: outputArea, exclusiveZone: zone)
        }
    }

    static func edgeGeometry(
        _ at: OverlayGeometry.Placement,
        spanEdge: Bool,
        spanInsets: (Float, Float)? = nil,
        outputArea: (Float, Float)?,
        exclusiveZone zone: Int32
    ) -> Geometry {
        let margin = roundMargin(at.margin), inset = roundMargin(at.inset)
        let w = nonZeroDim(at.size.x), h = nonZeroDim(at.size.y)
        if spanEdge {
            let pair = WaylandLayerSizing.resolveSpanInsets(fallbackInset: at.inset, spanInsets: spanInsets)
            let first = roundMargin(pair.0), last = roundMargin(pair.1)
            switch at.edge {
            case .top:
                return Geometry(width: 0, height: h, anchor: Anchor(top: true, bottom: false, left: true, right: true),
                                margins: Margins(margin, last, 0, first), exclusiveZone: zone,
                                origin: Vec2(Float(first), Float(margin)))
            case .bottom:
                return Geometry(width: 0, height: h, anchor: Anchor(top: false, bottom: true, left: true, right: true),
                                margins: Margins(0, last, margin, first), exclusiveZone: zone,
                                origin: outputArea.map { Vec2(Float(first), ($0.1 - max(at.size.y, 1) - Float(margin)).rounded()) })
            case .left:
                return Geometry(width: w, height: 0, anchor: Anchor(top: true, bottom: true, left: true, right: false),
                                margins: Margins(first, 0, last, margin), exclusiveZone: zone,
                                origin: Vec2(Float(margin), Float(first)))
            case .right:
                return Geometry(width: w, height: 0, anchor: Anchor(top: true, bottom: true, left: false, right: true),
                                margins: Margins(first, margin, last, 0), exclusiveZone: zone,
                                origin: outputArea.map { Vec2(($0.0 - max(at.size.x, 1) - Float(margin)).rounded(), Float(first)) })
            }
        }
        let anchor: Anchor
        let margins: Margins
        let fallback: Vec2?
        switch at.edge {
        case .top, .bottom:
            let isTop = at.edge == .top
            let (la, ra, l, r): (Bool, Bool, Int32, Int32)
            switch at.align {
            case .start: (la, ra, l, r) = (true, false, inset, 0)
            case .center: (la, ra, l, r) = (false, false, 0, 0)
            case .end: (la, ra, l, r) = (false, true, 0, inset)
            }
            anchor = Anchor(top: isTop, bottom: !isTop, left: la, right: ra)
            margins = Margins(isTop ? margin : 0, r, isTop ? 0 : margin, l)
            fallback = (isTop && at.align == .start) ? Vec2(Float(inset), Float(margin)) : nil
        case .left, .right:
            let isLeft = at.edge == .left
            let (ta, ba, t, b): (Bool, Bool, Int32, Int32)
            switch at.align {
            case .start: (ta, ba, t, b) = (true, false, inset, 0)
            case .center: (ta, ba, t, b) = (false, false, 0, 0)
            case .end: (ta, ba, t, b) = (false, true, 0, inset)
            }
            anchor = Anchor(top: ta, bottom: ba, left: isLeft, right: !isLeft)
            margins = Margins(t, isLeft ? 0 : margin, b, isLeft ? margin : 0)
            fallback = (isLeft && at.align == .start) ? Vec2(Float(margin), Float(inset)) : nil
        }
        let origin: Vec2?
        if let area = outputArea {
            let r = OverlayGeometry.localRect(at: at, placement: nil, area: Vec2(area.0, area.1))
            origin = Vec2(r[0].rounded(), r[1].rounded())
        } else {
            origin = fallback
        }
        return Geometry(width: w, height: h, anchor: anchor, margins: margins, exclusiveZone: zone, origin: origin)
    }
}

// MARK: - Wayland pointer-output tracker (`platform/wayland/pointer.rs`)

/// Last pointer location observed on a Wayland Rune surface (`PointerSnapshot`).
public struct WaylandPointerSnapshot: Sendable, Hashable {
    /// Registry-global `wl_output` name (or host output key).
    public var outputId: UInt32
    /// Output-local logical points; `nil` after an enter without motion.
    public var position: Vec2?

    public init(outputId: UInt32, position: Vec2?) {
        self.outputId = outputId
        self.position = position
    }
}

/// Identifies a Rune window holding focus on a Wayland display (`FocusOwner`).
public struct WaylandFocusOwner: Sendable, Hashable {
    public var raw: UInt64
    public init(_ raw: UInt64) { self.raw = raw }
}

/// Pure per-display pointer and focus-output state for `DisplayTarget.underPointer` and
/// `OverlayPlacement.atPointer` on Wayland (`pointer::Tracker`).
public struct WaylandPointerTracker: Sendable, Equatable {
    public private(set) var lastPointer: WaylandPointerSnapshot?
    private var focusedWindow: (owner: WaylandFocusOwner, output: UInt32?)?

    public init() {}

    public static func == (lhs: WaylandPointerTracker, rhs: WaylandPointerTracker) -> Bool {
        lhs.lastPointer == rhs.lastPointer
            && lhs.focusedWindow?.owner == rhs.focusedWindow?.owner
            && lhs.focusedWindow?.output == rhs.focusedWindow?.output
    }

    /// Pointer entered a surface on `outputId`; keeps coordinates on the same output only.
    public mutating func recordPointerEnter(_ outputId: UInt32) {
        if let prev = lastPointer, prev.outputId == outputId { return }
        lastPointer = WaylandPointerSnapshot(outputId: outputId, position: nil)
    }

    /// Pointer/touch position on `outputId`; non-finite coordinates record only the output.
    public mutating func recordPointerMotion(_ outputId: UInt32, position: (Float, Float)) {
        if position.0.isFinite && position.1.isFinite {
            lastPointer = WaylandPointerSnapshot(outputId: outputId, position: Vec2(position.0, position.1))
        } else {
            recordPointerEnter(outputId)
        }
    }

    public mutating func recordFocus(_ owner: WaylandFocusOwner, focused: Bool, outputId: UInt32?) {
        if focused {
            focusedWindow = (owner, outputId)
        } else if focusedWindow?.owner == owner {
            focusedWindow = nil
        }
    }

    public mutating func updateFocusedOutput(_ owner: WaylandFocusOwner, outputId: UInt32?) {
        if focusedWindow?.owner == owner { focusedWindow?.output = outputId }
    }

    public mutating func clearFocus(_ owner: WaylandFocusOwner) {
        if focusedWindow?.owner == owner { focusedWindow = nil }
    }

    public var focusedOutput: UInt32? { focusedWindow?.output ?? nil }

    /// Tracked pointer output → focused window output → `primary`, each only if connected.
    public func resolveOutput(_ connected: [UInt32], primary: UInt32?) -> UInt32? {
        if let id = lastPointer?.outputId, connected.contains(id) { return id }
        if let id = focusedOutput, connected.contains(id) { return id }
        if let id = primary, connected.contains(id) { return id }
        return nil
    }

    /// Index for `.underPointer`: tracked → focused → `primaryIndex` → first connected.
    public func chooseOutputIndex(_ connected: [UInt32], primaryIndex: Int?) -> Int? {
        let primaryId = primaryIndex.flatMap { connected.indices.contains($0) ? connected[$0] : nil }
        if let id = resolveOutput(connected, primary: primaryId), let idx = connected.firstIndex(of: id) {
            return idx
        }
        return connected.isEmpty ? nil : 0
    }

    /// Last coordinates when they belong to `outputId` (or any output when `nil`).
    public func pointerPosition(for outputId: UInt32?) -> (Float, Float)? {
        guard let snap = lastPointer else { return nil }
        if let want = outputId, snap.outputId != want { return nil }
        return snap.position.map { ($0.x, $0.y) }
    }
}

/// Process-wide per-display tracker store (`pointer::TRACKERS`).
public enum WaylandPointerTrackers {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var map: [UInt: WaylandPointerTracker] = [:]
    }
    private static let store = Store()

    private static func with<R>(_ display: UInt, _ body: (inout WaylandPointerTracker) -> R) -> R {
        store.lock.lock()
        defer { store.lock.unlock() }
        var t = store.map[display] ?? WaylandPointerTracker()
        let r = body(&t)
        store.map[display] = t
        return r
    }

    private static func read<R>(_ display: UInt?, _ body: (WaylandPointerTracker) -> R) -> R? {
        guard let display else { return nil }
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.map[display].map(body)
    }

    public static func recordPointerEnter(display: UInt, outputId: UInt32) {
        with(display) { $0.recordPointerEnter(outputId) }
    }

    public static func recordPointerMotion(display: UInt, outputId: UInt32, position: (Float, Float)) {
        with(display) { $0.recordPointerMotion(outputId, position: position) }
    }

    public static func recordFocus(display: UInt, owner: WaylandFocusOwner, focused: Bool, outputId: UInt32?) {
        with(display) { $0.recordFocus(owner, focused: focused, outputId: outputId) }
    }

    public static func updateFocusedOutput(display: UInt, owner: WaylandFocusOwner, outputId: UInt32?) {
        with(display) { $0.updateFocusedOutput(owner, outputId: outputId) }
    }

    public static func clearFocus(display: UInt, owner: WaylandFocusOwner) {
        with(display) { $0.clearFocus(owner) }
    }

    /// `resolve_under_pointer_output`.
    public static func resolveUnderPointerOutput(display: UInt?, connected: [UInt32], primary: UInt32?) -> UInt32? {
        if let id = read(display, { $0.resolveOutput(connected, primary: primary) }) ?? nil { return id }
        if let primary, connected.contains(primary) { return primary }
        return nil
    }

    /// `choose_under_pointer_index`.
    public static func chooseUnderPointerIndex(display: UInt?, connected: [UInt32], primaryIndex: Int?) -> Int? {
        if let idx = read(display, { $0.chooseOutputIndex(connected, primaryIndex: primaryIndex) }) ?? nil { return idx }
        if let p = primaryIndex, p < connected.count, p >= 0 { return p }
        return connected.isEmpty ? nil : 0
    }

    /// `pointer_position_for_output`.
    public static func pointerPosition(display: UInt?, outputId: UInt32?) -> (Float, Float)? {
        read(display, { $0.pointerPosition(for: outputId) }) ?? nil
    }

    /// Removes a display entry (`clear_display_for_test`).
    public static func clearDisplay(_ display: UInt) {
        store.lock.lock()
        store.map[display] = nil
        store.lock.unlock()
    }
}

// MARK: - Builder & handle API (`ConfiguredOverlay::{wayland_layer, exclusive_zone, span_edge}`)

extension OverlaySpec {
    public func inhibitIdle(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.options.inhibitIdle = enabled
        return copy
    }

    public func inhibitShortcuts(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.options.inhibitShortcuts = enabled
        return copy
    }

    public func releaseKeysOnStall(_ enabled: Bool) -> Self {
        var copy = self
        copy.options.releaseKeysOnStall = enabled
        return copy
    }

    public func waylandLayer(_ layer: WaylandLayer) -> Self {
        var copy = self
        copy.options.waylandLayer.layer = layer
        return copy
    }

    public func exclusiveZone(_ zone: ExclusiveZone) -> Self {
        var copy = self
        copy.options.waylandLayer.exclusiveZone = zone
        return copy
    }

    public func spanEdge(_ span: Bool = true) -> Self {
        var copy = self
        copy.options.waylandLayer.spanEdge = span
        return copy
    }

    public func spanInsets(_ start: Float, _ end: Float) -> Self {
        var copy = self
        copy.options.waylandLayer.spanInsets = (start, end)
        return copy
    }
}

extension ConfiguredOverlay {
    public func inhibitIdle(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.options.inhibitIdle = enabled
        return copy
    }

    public func inhibitShortcuts(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.options.inhibitShortcuts = enabled
        return copy
    }

    public func releaseKeysOnStall(_ enabled: Bool) -> Self {
        var copy = self
        copy.options.releaseKeysOnStall = enabled
        return copy
    }

    public func spanInsets(_ start: Float, _ end: Float) -> Self {
        var copy = self
        copy.options.waylandLayer.spanInsets = (start, end)
        return copy
    }

    /// Selects the Wayland layer-shell layer (default `.overlay`). Use `.top` for bars and docks.
    public func waylandLayer(_ layer: WaylandLayer) -> Self {
        var copy = self; copy.options.waylandLayer.layer = layer; return copy
    }

    /// Sets the layer-shell exclusive-zone policy (default `.auto`).
    public func exclusiveZone(_ zone: ExclusiveZone) -> Self {
        var copy = self; copy.options.waylandLayer.exclusiveZone = zone; return copy
    }

    /// Stretches an edge-placed overlay across the full length of its anchored `ScreenEdge`
    /// (default `false`); only the non-stretched axis fits content.
    public func spanEdge(_ span: Bool) -> Self {
        var copy = self; copy.options.waylandLayer.spanEdge = span; return copy
    }
}

extension OverlayOptions {
    /// Which axes the compositor sizes for `edge` (the spec's default edge) under these options.
    public func compositorSizedAxes(edge: ScreenEdge) -> CompositorSizedAxes {
        CompositorSizedAxes.forPlacement(edge: edge, placement: legacyPlacement, spanEdge: waylandLayer.spanEdge)
    }

    /// Content sizing with compositor-stretched axes stripped (`effective_sizing_mode`).
    public func effectiveSizingMode(edge: ScreenEdge) -> ContentSizing {
        contentSizing.withoutCompositorAxes(compositorSizedAxes(edge: edge))
    }
}

extension OverlayHandle {
    /// Changes the Wayland layer-shell layer, shown or not (`OverlayHandle::set_wayland_layer`).
    public func setWaylandLayer(_ layer: WaylandLayer) {
        updateLayerShellOptions { $0.waylandLayer.layer = layer }
    }

    /// Changes the exclusive-zone policy in place (`OverlayHandle::set_exclusive_zone`).
    public func setExclusiveZone(_ zone: ExclusiveZone) {
        updateLayerShellOptions { $0.waylandLayer.exclusiveZone = zone }
    }

    /// Changes whether an edge overlay spans its full edge (`OverlayHandle::set_span_edge`).
    public func setSpanEdge(_ span: Bool) {
        updateLayerShellOptions { $0.waylandLayer.spanEdge = span }
    }

    /// Current layer-shell bar/dock configuration.
    public func setSpanInsets(_ insets: (Float, Float)?) {
        if let insets, WaylandLayerSizing.sanitizeSpanInsets(insets.0, insets.1) == nil { return }
        updateLayerShellOptions { $0.waylandLayer.spanInsets = insets }
    }

    public func setSpanInsets(_ start: Float, _ end: Float) {
        setSpanInsets((start, end))
    }

    public var waylandLayerConfig: WaylandLayerConfig { layerShellOptions.waylandLayer }
}

extension LayerShellPlacement {
    /// Convert left, top, right and bottom to a Wayland input region.
    /// Clip each endpoint before subtraction so a signed span can safely
    /// cover both extremes of the protocol's 32-bit coordinate space.
    public static func inputRect(_ bounds: SIMD4<Float>) -> SIMD4<Int32>? {
        guard !bounds.x.isNaN, !bounds.y.isNaN, !bounds.z.isNaN, !bounds.w.isNaN else { return nil }
        func coordinate(_ value: Float) -> Int64 {
            Int64(min(max(Double(value), Double(Int32.min)), Double(Int32.max)))
        }
        let x = coordinate(bounds.x.rounded(.down))
        let y = coordinate(bounds.y.rounded(.down))
        let width = coordinate(bounds.z.rounded(.up)) - x
        let height = coordinate(bounds.w.rounded(.up)) - y
        guard width > 0, height > 0 else { return nil }
        return SIMD4(Int32(x), Int32(y), Int32(clamping: width), Int32(clamping: height))
    }
}

extension OverlayGeometry {
    /// Positions a Windows overlay in physical desktop pixels. Edge alignment
    /// rounds margins and dimensions before subtracting them, so adjacent
    /// panels stay flush at fractional DPI. Rects and full-screen panels may
    /// cover the taskbar. Edge and cursor panels use the entire work area.
    internal static func physicalFrame(
        display: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        workArea: (origin: (Int32, Int32), size: (UInt32, UInt32)),
        scale rawScale: Double,
        at: Placement,
        placement: OverlayPlacement?,
        pointer: (Int32, Int32)?, policy: PointerEdgePolicy = .clamp
    ) -> (x: Int32, y: Int32, width: Int32, height: Int32) {
        let scale = rawScale.isFinite && rawScale > 0 ? rawScale : 1
        func pixels(_ value: Float) -> Int64 {
            let v = (Double(value) * scale).rounded()
            // Promote to Int64 for signed desktop arithmetic, even when an
            // application supplies out-of-range dimensions or offsets.
            if v.isNaN { return 0 }
            let limit = Double(Int64.max / 8)
            return Int64(max(-limit, min(v, limit)))
        }
        let width = max(1, pixels(max(1, at.size.x)))
        let height = max(1, pixels(max(1, at.size.y)))
        let (edge, margin, align, inset): (ScreenEdge, Float, OverlayAlign, Float)
        switch placement {
        case .fullDisplay:
            return (display.origin.0, display.origin.1,
                    max(1, Int32(clamping: display.size.0)), max(1, Int32(clamping: display.size.1)))
        case let .rect(r):
            return (Int32(clamping: Int64(display.origin.0) + pixels(r.x)),
                    Int32(clamping: Int64(display.origin.1) + pixels(r.y)),
                    Int32(clamping: max(1, pixels(max(1, r.width)))), Int32(clamping: max(1, pixels(max(1, r.height)))))
        case let .atPointer(offset), let .followPointer(offset):
            let origin = atPointerPosition(display: display, workArea: workArea, scale: scale,
                size: (at.size.x, at.size.y), offset: offset, pointer: pointer,
                projectOutside: placement?.isFollowPointer == true, policy: policy)
            return (origin.0, origin.1, Int32(clamping: width), Int32(clamping: height))
        case let .edge(e, m): (edge, margin, align, inset) = (e, m, at.align, at.inset)
        case let .edgeAligned(e, m, a, i): (edge, margin, align, inset) = (e, m, a, i)
        case nil: (edge, margin, align, inset) = (at.edge, at.margin, at.align, at.inset)
        }
        let x = Int64(workArea.origin.0), y = Int64(workArea.origin.1)
        let dx = Int64(workArea.size.0) - width, dy = Int64(workArea.size.1) - height
        func along(_ space: Int64) -> Int64 {
            switch align {
            case .start: pixels(inset)
            case .center: space / 2
            case .end: space - pixels(inset)
            }
        }
        let (left, top): (Int64, Int64)
        switch edge {
        case .left: (left, top) = (x + pixels(margin), y + along(dy))
        case .right: (left, top) = (x + dx - pixels(margin), y + along(dy))
        case .top: (left, top) = (x + along(dx), y + pixels(margin))
        case .bottom: (left, top) = (x + along(dx), y + dy - pixels(margin))
        }
        return (Int32(clamping: left), Int32(clamping: top), Int32(clamping: width), Int32(clamping: height))
    }
}
