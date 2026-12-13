import RuneMotion

public typealias SystemContextMenuBuildHandler = StateRefHandler<Void, PopupMenu>
public typealias SystemContextMenuActionHandler = EventHandler<String, Void>

struct SystemContextMenuSpec {
    let build: SystemContextMenuBuildHandler
    let onAction: SystemContextMenuActionHandler
}

public extension El {
    /// Provide a platform-owned context menu. Evaluated on demand against
    /// the current state, independent of ordinary secondary-click handlers.
    func systemContextMenu(
        _ build: @escaping (State) -> PopupMenu,
        onAction: @escaping (inout State, String, inout Tx) -> Void
    ) -> Self {
        systemContextMenuHandler(.new(build), onAction: .new(onAction))
    }

    func systemContextMenuHandler(
        _ build: SystemContextMenuBuildHandler, onAction: SystemContextMenuActionHandler
    ) -> Self {
        var copy = self
        copy.handlers.systemContextMenu = SystemContextMenuSpec(build: build, onAction: onAction)
        return copy
    }
}

/// A context-menu request with preview geometry in the query's coordinate space.
public struct SystemContextMenuTarget: Equatable, Sendable {
    public var path: String
    public var key: String?
    public var menu: PopupMenu
    /// Left edge, top edge, width and height in logical points.
    public var rect: [Float]
    public var cornerRadius: Float

    public init(path: String, key: String?, menu: PopupMenu, rect: [Float], cornerRadius: Float) {
        self.path = path
        self.key = key
        self.menu = menu
        self.rect = rect
        self.cornerRadius = cornerRadius
    }
}

private extension PopupMenu {
    var containsContextItems: Bool {
        entries.contains { entry in
            switch entry {
            case .item: true
            case .separator: false
            case .submenu(_, let child, _): child.containsContextItems
            }
        }
    }
}

extension Runtime {
    /// Returns the nearest owning ancestor of the hit in logical view points.
    public func systemContextMenuAt(_ x: Float, _ y: Float) -> SystemContextMenuTarget? {
        contextMenuTarget(Vec2(x, y), windowSpace: false)
    }

    /// Native hosts receive preview bounds in window points even when input
    /// uses a custom inverse projection or a zoomed viewport.
    public func systemContextMenuAtWindow(_ x: Float, _ y: Float) -> SystemContextMenuTarget? {
        guard let view = mapWindowPoint(x, y) else { return nil }
        return contextMenuTarget(view, windowSpace: true)
    }

    private func contextMenuTarget(_ point: Vec2, windowSpace: Bool) -> SystemContextMenuTarget? {
        guard !isPanicked, point.x.isFinite, point.y.isFinite, point.x >= 0, point.y >= 0,
              point.x < viewport.x, point.y < viewport.y,
              let hit = hitTest(at: point, predicate: { self.admitsNodeHit($0) && !$0.isHidden }) else { return nil }
        var next: Int? = hit.node.index
        var remaining = flatNodes.count
        while let i = next, flatNodes.indices.contains(i), remaining > 0 {
            remaining -= 1
            let node = flatNodes[i]
            next = node.ancestorIndex
            guard !node.isHidden, !node.effectiveInert, !subtreeExiting(i), hoverAllowed(i) else { break }
            guard !isNodeDisabled(i), let spec = node.el.handlers.systemContextMenu else { continue }
            let menu = spec.build.call(state)
            guard menu.containsContextItems, (try? menu.validate()) != nil else { return nil }
            let geom = hitGeometryByPath[node.path]
            let drawn = geom?.rect ?? presentedRectByPath[node.path] ?? node.targetRect
            let edges = geom?.turn?.bbox(drawn) ?? drawn
            let view = [edges.left, edges.top, edges.width, edges.height]
            let rect = windowSpace ? toWindow(view) : view
            guard rect.allSatisfy(\.isFinite), rect[2] > 0, rect[3] > 0 else { return nil }
            let c = scene.presented(node.nodeId)?.corners ?? node.el.corners
            let radius = max(c.topLeft, c.topRight, c.bottomLeft, c.bottomRight)
            let factor = (presentedScales[node.path]?.x ?? 1) * (windowSpace ? zoom() : 1)
            let r = radius.isFinite && radius > 0 && factor.isFinite && factor > 0
                ? min(radius * factor, 0.5 * min(rect[2], rect[3])) : 0
            return SystemContextMenuTarget(path: node.path, key: node.key, menu: menu, rect: rect, cornerRadius: r)
        }
        return nil
    }

    /// Resolve the live owner again at selection time. A menu may stay
    /// open across commits that disable, replace or unmount its source.
    @discardableResult
    public func invokeSystemContextMenuAction(
        _ path: String, actionID: String, at now: Double? = nil
    ) -> Bool {
        guard !isPanicked, !actionID.isEmpty, let i = currentNodeIndex(path),
              !flatNodes[i].isHidden, !flatNodes[i].effectiveInert, !subtreeExiting(i),
              hoverAllowed(i), !isNodeDisabled(i), let spec = flatNodes[i].el.handlers.systemContextMenu else {
            return false
        }
        let when = now ?? currentTime
        var tx = makeTx(at: when, source: i)
        invokeInputHandler(&tx, element: path) { state, tx in spec.onAction.call(&state, actionID, &tx) }
        if interceptPanicTx(tx, at: when) { return false }
        if isNodeLocalOnly(i) { tx.localOnlyRequested = true }
        logInputEvent("system_context_menu \(path) \(actionID)")
        applyTx(tx, at: when, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, liveOnlyLabel: "systemContextMenu")
        return true
    }
}
