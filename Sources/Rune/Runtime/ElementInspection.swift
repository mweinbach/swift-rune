import RuneMotion

public enum FlexWrap: Sendable, Hashable, Codable {
    case noWrap, wrap, wrapReverse
}

public typealias FlexAlign = AlignItems
public typealias FlexJustify = JustifyContent

/// Container and item properties, expressed in logical window points.
public struct FlexInfo: Sendable, Hashable {
    public var direction: FlexDirection = .row
    public var wrap: FlexWrap = .noWrap
    /// The row gap followed by the column gap.
    public var gap: [Float] = [0, 0]
    public var align: FlexAlign = .normal
    public var alignSelf: FlexAlign?
    public var justify: FlexJustify = .normal
    public var grow: Float = 0
    public var shrink: Float = 0

    public init() {}

    init(_ style: LayoutStyle) {
        direction = style.direction
        wrap = style.wrapReverse ? .wrapReverse : (style.wrap ? .wrap : .noWrap)
        if style.rowGap != 0 || style.columnGap != 0 { gap = [style.rowGap, style.columnGap] }
        func alignment(_ item: AlignItems) -> FlexAlign {
            switch item {
            case .start: return .flexStart
            case .end: return .flexEnd
            default: return item
            }
        }
        align = style.declaredAlignItems.map(alignment) ?? .normal
        alignSelf = style.alignSelf.map(alignment)
        switch style.declaredJustifyContent {
        case .start: justify = .flexStart
        case .end: justify = .flexEnd
        default: justify = style.declaredJustifyContent ?? .normal
        }
        grow = style.flexGrow
        shrink = style.flexShrink
    }
}

/// A named memo or region. The version includes the window's environment.
public struct ElementMemo: Sendable, Hashable {
    public let path: String
    public let version: UInt64

    public init(path: String, version: UInt64) {
        self.path = path
        self.version = version
    }
}

extension ElementMemo {
    static func path(in scope: MemoBuildScope?, rawId: String) -> String {
        guard let scope, scope.prefixStack.count > 1 else { return rawId }
        var path = ""
        for label in scope.prefixStack.dropLast() {
            if label.hasPrefix("\0") || label.hasPrefix("\u{1f}retained.") { continue }
            let piece = label.hasPrefix("region:") ? label.dropFirst("region:".count) : label[...]
            if !path.isEmpty { path.append("/") }
            path.append(contentsOf: piece)
        }
        if !path.isEmpty { path.append("/") }
        path += rawId
        return path
    }

    /// Inspection never changes cache equality. Swift's Equatable-only keys get
    /// a build-pass discriminator when there is no hashable value to combine.
    static func digest<T>(_ value: T, env: UInt64, fallback: UInt64, tracked: [UInt64: UInt64] = [:]) -> UInt64 {
        var h = Hasher()
        if let key = value as? AnyHashable { h.combine(key) } else { h.combine(fallback) }
        h.combine(env)
        if !tracked.isEmpty { h.combine(tracked) }
        return UInt64(bitPattern: Int64(h.finalize()))
    }
}

extension Runtime {
    /// Resolve each paint state from the same presentation tracks as drawing.
    /// The legacy Swift fill continues to include interaction colors.
    func applyInspectionDetails(_ info: inout ElementInfo, snap: borrowing FlatNode, native: Bool) {
        let el = snap.el
        let id = snap.nodeId
        var base = el.background
        if let track = scene.get(id, Props.FILL), track != base.motionColor { base = Color(track) }
        if el.liveBindings.contains(where: { $0.target == .fill }) {
            base = presentedLiveColor(NodeId.hash("live:\(snap.path):fill")) ?? base
        }
        info.baseFill = base
        info.baseline = presentedBaseline(snap, info: info)
        info.flying = activeFlightIds.contains(id) || launchedFlightIds.contains(id)
        info.disabled = el.isA11yEffectivelyDisabled
        if !info.exiting {
            let style = el.layout
            var m = style.margin
            if let parent = snap.parentIndex, flatNodes.indices.contains(parent),
               flatNodes[parent].flow == .rtl, el.anchor == nil, !el.isUnmirrored {
                let start = m.left
                m.left = m.right
                m.right = start
            }
            if m != .all(0) { info.margin = [m.left, m.top, m.right, m.bottom] }
            if style.displayMode == .flex && !style.displayNone { info.layout = FlexInfo(style) }
            info.memo = el._cold?.memoInspection
        }
        var parent = snap.parentIndex
        while let i = parent, flatNodes.indices.contains(i) {
            let ancestor = flatNodes[i]
            info.disabled = info.disabled || ancestor.el.isA11yEffectivelyDisabled
            if info.memo == nil && !info.exiting { info.memo = ancestor.el._cold?.memoInspection }
            parent = ancestor.parentIndex
        }
        if let material = el.attachedSystemMaterial {
            info.materialFallback = snapshotRecorder?.materialFallbacks.contains(id.rawValue)
                ?? publishedMaterialFallbacks.contains(id.rawValue)
            if native && publishedNativeMaterialIds.contains(id.rawValue) {
                base = .transparent
            } else {
                if base.a <= 0 {
                    let tint = MaterialMath.fallbackFill(material: material, dark: systemDark)
                    base = Color(r: tint.x, g: tint.y, b: tint.z, a: tint.w)
                }
            }
        }
        let paint = interactionPaint(snap, hover: info.hover, pressed: info.press > 0,
                                     focused: info.focused, flatFocusWithin: el.focusWithinFlat && isFocusWithin(snap.path))
        let highlighted = (info.focused && (focusVisible || (el.focusHighlightColor != nil && hoveredHighlightActive)))
            || isHighlightedMenuNode(snap, isFocused: info.focused)
        var fill = paint.fill(base, el).color
        if let over = paint.overlay(el, highlight: highlighted, srgb: srgbBlend) {
            fill = blendColorOver(bottom: fill, top: over, srgb: srgbBlend)
        }
        info.effectiveFill = fill.a > 0 ? fill : nil
    }
}
