import Rune

public extension SplitAxis {
    init(_ dock: DockAxis) { self = dock == .horizontal ? .horizontal : .vertical }
}

public extension DockAxis {
    init(_ split: SplitAxis) { self = split == .horizontal ? .horizontal : .vertical }
}

private func dockSize(_ value: Float, fallback: Float = 0) -> Float {
    value.isFinite ? max(0, value) : fallback
}

/// A non-interactive target preview. The fractional slot is resolved by
/// layout, so a change in the available size takes effect on the same frame.
public struct DockDropPreview: Sendable {
    private let edge: DockEdge
    private var keyValue = "dock-drop-preview"
    private var fractionValue: Float = DEFAULT_LEAF_SPLIT_RATIO
    private var insetValue: Float = 4
    private var fillValue: Color?
    private var borderColorValue: Color?
    private var borderWidthValue: Float = 2
    private var radiusValue: Float?

    public init(_ edge: DockEdge) { self.edge = edge }
    public func key(_ value: String) -> Self { var c = self; c.keyValue = value; return c }
    public func fraction(_ value: Float) -> Self {
        var c = self; c.fractionValue = clampDockRatio(value, min: 0, max: 1); return c
    }
    public func inset(_ points: Float) -> Self { var c = self; c.insetValue = dockSize(points, fallback: 4); return c }
    public func fill(_ color: Color) -> Self { var c = self; c.fillValue = color; return c }
    public func borderColor(_ color: Color) -> Self { var c = self; c.borderColorValue = color; return c }
    public func borderWidth(_ points: Float) -> Self {
        var c = self; c.borderWidthValue = dockSize(points, fallback: 2); return c
    }
    public func radius(_ points: Float) -> Self { var c = self; c.radiusValue = dockSize(points); return c }

    public func build<State>(_ kit: Kit) -> El<State> {
        let slot: El<State>
        switch edge {
        case .left: slot = el().pin(top: 0, bottom: 0, left: 0).wFrac(fractionValue)
        case .right: slot = el().pin(top: 0, right: 0, bottom: 0).wFrac(fractionValue)
        case .top: slot = el().pin(top: 0, right: 0, left: 0).hFrac(fractionValue)
        case .bottom: slot = el().pin(right: 0, bottom: 0, left: 0).hFrac(fractionValue)
        case .center: slot = el().pin(top: 0, right: 0, bottom: 0, left: 0)
        }
        var highlight: El<State> = el().key("\(keyValue)-fill").wFull().hFull()
            .bg(fillValue ?? kit.c.bgAccent.alpha(0.14)).rounded(radiusValue ?? kit.radius.md)
            .a11yHidden().transition(.none)
        if borderWidthValue > 0 {
            highlight = highlight.border(borderWidthValue, borderColorValue ?? kit.c.borderFocus)
        }
        return slot.key(keyValue).p(insetValue).a11yHidden().transition(.none).child(highlight)
    }
}

/// Window-local drop tracking. Resolved leaf positions include the actual
/// divider width and minimums, which a model-only rectangle cannot know.
private final class DockRuntime<ID: Equatable> {
    typealias Target = DockDropTarget<ID>
    var hovered: Target?
    private var rects: [(ID, SIMD4<Float>)] = []

    func record(_ id: ID, rect: [Float]) {
        guard rect.count >= 4 else { return }
        let bounds = SIMD4(rect[0], rect[1], rect[2], rect[3])
        if let index = rects.firstIndex(where: { samePane($0.0, id) }) {
            rects[index].1 = bounds
        } else {
            rects.append((id, bounds))
        }
    }

    func prune(_ layout: DockLayout<ID>) {
        func visible(_ id: ID) -> Bool {
            layout.contains(id) && (layout.maximized == nil || layout.isMaximized(id))
        }
        rects.removeAll { !visible($0.0) }
        switch hovered {
        case .empty where !layout.isEmpty, .outer where layout.isEmpty: hovered = nil
        case .leaf(let id, _) where !visible(id): hovered = nil
        default: break
        }
    }

    func resolve(_ layout: DockLayout<ID>, _ p: PointerEvent, _ zones: DockZoneConfig) -> Target? {
        if layout.isEmpty {
            return p.w > 0 && p.h > 0 && p.x >= 0 && p.y >= 0 && p.x <= p.w && p.y <= p.h ? .empty : nil
        }
        if let edge = hitTestOuterEdge(x: p.x, y: p.y, w: p.w, h: p.h, band: zones.outerEdgeBand) {
            return .outer(edge)
        }
        for (pane, rect) in rects {
            if let edge = hitTestLeaf(x: p.windowX - rect.x, y: p.windowY - rect.y, w: rect.z, h: rect.w,
                                      edgeFraction: zones.effectiveEdgeFraction) {
                return .leaf(pane: pane, edge: edge)
            }
        }
        return resolveDropTarget(layout, rootRect: SIMD4(0, 0, p.w, p.h), point: Vec2(p.x, p.y), config: zones)
    }
}

/// Renders a binary layout as nested split panes and tracks typed drop
/// targets. The application owns the layout and applies accepted changes.
public struct Dock<State, ID: Equatable> {
    public typealias Target = DockDropTarget<ID>
    private typealias Tracking = DockRuntime<ID>
    private let layout: DockLayout<ID>
    private let pane: (ID) -> El<State>
    private var keyValue = "dock"
    private var keyForPane: ((ID) -> String)?
    private var placeholder: El<State>?
    private var zonesValue = DockZoneConfig()
    private var minimum: Float = 0
    private var policy: MinApplies = .layoutAndChanges
    private var dividerWidthValue: Float?
    private var handleSizeValue: Float?
    private var dividerColorValue: Color?
    private var activeColorValue: Color?
    private var tabStopValue = false
    private var steps: (Float, Float)?
    private var inset: Float = 4
    private var fill: Color?
    private var borderColor: Color?
    private var borderWidth: Float = 2
    private var radius: Float?
    private var customPreview: ((Target, Kit) -> El<State>)?
    private var explicitHover: Target??
    private var ratioHandler: ((inout State, DockPath, Float, inout Tx) -> Void)?
    private var doubleHandler: ((inout State, DockPath, inout Tx) -> Void)?
    private var accepts: ((State, DragPayload) -> Bool)?
    private var requiredType: ObjectIdentifier?
    private var hoverHandler: ((inout State, Target?, inout Tx) -> Void)?
    private var dropHandler: ((inout State, DragPayload, Target, inout Tx) -> Void)?
    private var source: ((DragPayload) -> ID?)?

    public init(_ layout: DockLayout<ID>, pane: @escaping (ID) -> El<State>) {
        self.layout = layout
        self.pane = pane
    }

    public func key(_ key: String) -> Self { var c = self; c.keyValue = key; return c }
    public func paneKey(_ key: @escaping (ID) -> String) -> Self { var c = self; c.keyForPane = key; return c }
    public func empty(_ content: El<State>) -> Self { var c = self; c.placeholder = content; return c }
    public func zones(_ zones: DockZoneConfig) -> Self { var c = self; c.zonesValue = zones; return c }
    public func edgeFraction(_ value: Float) -> Self { zones(zonesValue.edgeFraction(value)) }
    public func outerEdgeBand(_ points: Float) -> Self { zones(zonesValue.outerEdgeBand(points)) }
    public func outerEdgeFraction(_ value: Float) -> Self { zones(zonesValue.outerEdgeFraction(value)) }
    public func leafSplitRatio(_ value: Float) -> Self { zones(zonesValue.leafSplitRatio(value)) }
    public func allowCenter(_ on: Bool) -> Self { zones(zonesValue.allowCenter(on)) }
    public func minPaneSize(_ points: Float) -> Self { var c = self; c.minimum = dockSize(points); return c }
    public func minApplies(_ value: MinApplies) -> Self { var c = self; c.policy = value; return c }
    public func dividerWidth(_ points: Float) -> Self { var c = self; c.dividerWidthValue = points; return c }
    public func handleSize(_ points: Float) -> Self { var c = self; c.handleSizeValue = points; return c }
    public func dividerColor(_ color: Color) -> Self { var c = self; c.dividerColorValue = color; return c }
    public func activeDividerColor(_ color: Color) -> Self { var c = self; c.activeColorValue = color; return c }
    public func tabStop(_ on: Bool = true) -> Self { var c = self; c.tabStopValue = on; return c }
    public func step(_ fine: Float, _ coarse: Float) -> Self { var c = self; c.steps = (fine, coarse); return c }
    public func previewInset(_ points: Float) -> Self { var c = self; c.inset = dockSize(points, fallback: 4); return c }
    public func previewFill(_ color: Color) -> Self { var c = self; c.fill = color; return c }
    public func previewBorder(_ width: Float, _ color: Color) -> Self {
        var c = self; c.borderWidth = dockSize(width, fallback: 2); c.borderColor = color; return c
    }
    public func previewRadius(_ points: Float) -> Self { var c = self; c.radius = dockSize(points); return c }
    public func previewWith(_ build: @escaping (Target, Kit) -> El<State>) -> Self {
        var c = self; c.customPreview = build; return c
    }
    /// Passing nil explicitly clears the dock's retained hover.
    public func hovered(_ target: Target?) -> Self { var c = self; c.explicitHover = .some(target); return c }
    public func onRatioChange(_ handler: @escaping (inout State, DockPath, Float) -> Void) -> Self {
        onRatioChangeTx { state, path, ratio, _ in handler(&state, path, ratio) }
    }
    public func onRatioChangeTx(_ handler: @escaping (inout State, DockPath, Float, inout Tx) -> Void) -> Self {
        var c = self; c.ratioHandler = handler; return c
    }
    public func onDividerDoublePress(_ handler: @escaping (inout State, DockPath) -> Void) -> Self {
        onDividerDoublePressTx { state, path, _ in handler(&state, path) }
    }
    public func onDividerDoublePressTx(_ handler: @escaping (inout State, DockPath, inout Tx) -> Void) -> Self {
        var c = self; c.doubleHandler = handler; return c
    }
    public func acceptsPayload(_ accepts: @escaping (State, DragPayload) -> Bool) -> Self {
        var c = self; c.accepts = accepts; return c
    }
    public func onHover(_ handler: @escaping (inout State, Target?, inout Tx) -> Void) -> Self {
        var c = self; c.hoverHandler = handler; return c
    }

    public func onDrop<P: Sendable>(
        _ type: P.Type = P.self, _ handler: @escaping (inout State, P, Target, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.requiredType = ObjectIdentifier(type)
        c.source = nil
        c.dropHandler = { state, payload, target, tx in
            if let value = payload.downcastRef(type) { handler(&state, value, target, &tx) }
        }
        return c
    }

    /// With a source id, suppress moves that would leave the pane where it started.
    public func onDropWithSource<P: Sendable>(
        _ type: P.Type = P.self, source: @escaping (P) -> ID?,
        _ handler: @escaping (inout State, P, Target, inout Tx) -> Void
    ) -> Self {
        var c = onDrop(type, handler)
        c.source = { $0.downcastRef(type).flatMap(source) }
        return c
    }

    public func onPaneDrop(_ handler: @escaping (inout State, ID, Target, inout Tx) -> Void) -> Self where ID: Sendable {
        onDropWithSource(ID.self, source: { $0 }, handler)
    }

    private func preview(_ target: Target, _ kit: Kit) -> El<State> {
        if let customPreview { return customPreview(target, kit) }
        var p = DockDropPreview(target.edge).key("\(keyValue)-preview")
            .fraction(zonesValue.splitRatio(for: target)).inset(inset).borderWidth(borderWidth)
        if let fill { p = p.fill(fill) }
        if let borderColor { p = p.borderColor(borderColor) }
        if let radius { p = p.radius(radius) }
        return p.build(kit)
    }

    private func leaf(_ id: ID, path: DockPath, tracking: Tracking, wire: Bool, kit: Kit) -> El<State> {
        let key = keyForPane?(id) ?? "\(keyValue)-leaf-\(path.keySuffix)"
        var item = el().key(key).wFull().hFull().minW(0).minH(0)
            .child(pane(id).wFull().hFull().minW(0).minH(0))
        if case let .leaf(hovered, edge) = tracking.hovered, samePane(id, hovered) {
            item = item.child(preview(.leaf(pane: hovered, edge: edge), kit))
        }
        if wire {
            item = item.onLayoutAny { rect, tx in
                tracking.record(id, rect: rect)
                tx.liveOnly()
            }
        }
        return item
    }

    private func render(_ node: DockNode<ID>, path: DockPath, tracking: Tracking, wire: Bool, kit: Kit) -> El<State> {
        switch node {
        case .leaf(let id):
            return leaf(id, path: path, tracking: tracking, wire: wire, kit: kit)
        case let .split(axis, ratio, first, second):
            let a = render(first, path: path.with(.first), tracking: tracking, wire: wire, kit: kit)
            let b = render(second, path: path.with(.second), tracking: tracking, wire: wire, kit: kit)
            var split = SplitPane(SplitAxis(axis), ratio, a, b).key("\(keyValue)-split-\(path.keySuffix)")
                .minSizes(minimum, minimum).minApplies(policy).tabStop(tabStopValue)
            if let dividerWidthValue { split = split.dividerWidth(dividerWidthValue) }
            if let handleSizeValue { split = split.handleSize(handleSizeValue) }
            if let dividerColorValue { split = split.dividerColor(dividerColorValue) }
            if let activeColorValue { split = split.activeColor(activeColorValue) }
            if let steps { split = split.step(steps.0, steps.1) }
            if let ratioHandler {
                split = split.onChangeTx { state, next, tx in ratioHandler(&state, path, next, &tx) }
            }
            if let doubleHandler {
                split = split.onDoublePressTx { state, tx in doubleHandler(&state, path, &tx) }
            }
            return split.build(kit)
        }
    }

    public func build(_ kit: Kit) -> El<State> {
        let wire = dropHandler != nil || hoverHandler != nil
        let tracking = currentRuntimeId() == nil ? Tracking()
            : OverflowViews.kept(keyValue, limit: 64, make: Tracking.init)
        tracking.prune(layout)
        if let explicitHover { tracking.hovered = explicitHover }

        let content: El<State>
        if let id = layout.maximized, let path = layout.findPane(id) {
            content = leaf(id, path: path, tracking: tracking, wire: wire, kit: kit)
        } else if let node = layout.root {
            content = render(node, path: .root, tracking: tracking, wire: wire, kit: kit)
        } else if let placeholder {
            content = placeholder.wFull().hFull().minW(0).minH(0)
        } else {
            content = el().key("\(keyValue)-empty").wFull().hFull()
        }

        var root = el().key(keyValue).wFull().hFull().minW(0).minH(0).child(content)
        if let target = tracking.hovered, target.isOuter || target.isEmptyTarget {
            root = root.child(preview(target, kit))
        }
        guard wire else { return root }

        let accepts = self.accepts, requiredType = self.requiredType
        if requiredType != nil || accepts != nil {
            root = root.acceptsPayload { state, payload in
                (requiredType == nil || requiredType == payload.typeId) && (accepts?(state, payload) ?? true)
            }
        }
        let snap = layout, zones = zonesValue, source = self.source, hoverHandler = self.hoverHandler
        func target(_ p: PointerEvent, payload: DragPayload) -> Target? {
            guard let next = tracking.resolve(snap, p, zones) else { return nil }
            if let id = source?(payload), snap.wouldDropBeNoop(id, target: next) { return nil }
            return next
        }

        root = root.onPayloadHover { state, hover, tx in
            if hover.left() {
                let hadTarget = tracking.hovered != nil
                tracking.hovered = nil
                if tx.activeAppDrag() != nil {
                    guard hadTarget else { tx.liveOnly(); return }
                    tx.localOnly()
                    tx.instant()
                }
                if hadTarget { hoverHandler?(&state, nil, &tx) }
                return
            }
            let next = hover.point().flatMap { target($0, payload: hover.payload()) }
            guard next != tracking.hovered else { tx.liveOnly(); return }
            tracking.hovered = next
            tx.localOnly()
            tx.instant()
            hoverHandler?(&state, next, &tx)
        }
        if let dropHandler {
            root = root.onPayloadDrop { state, payload, point, tx in
                guard let next = target(point, payload: payload) else { return }
                dropHandler(&state, payload, next, &tx)
            }
        }
        return root
    }
}
