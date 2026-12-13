import RuneMotion

/// A read of drag identity is independent from a read of the moving pointer.
/// Recording both on the view's shared collector also covers a retyped child Cx.
internal struct DragViewRead {
    var pointer: Vec2?
    var observed = false
    var usesPointer = false
    var id: AppDragId?

    mutating func read(pointer includePointer: Bool) -> ActiveAppDragInfo? {
        let active = AppDragSessionStore.current.activeInfo(at: pointer)
        observed = true
        usesPointer = usesPointer || includePointer
        id = active?.id()
        return active
    }
}

extension Cx {
    /// Observe the beginning and end of a typed drag in this UI thread.
    public func isAppDragging() -> Bool { layoutCollector.appDrag.read(pointer: false) != nil }

    /// Observe the current payload and pointer position in this window.
    /// Reading this value also requests a view update as the pointer moves.
    public func activeAppDrag() -> ActiveAppDragInfo? { layoutCollector.appDrag.read(pointer: true) }
}

extension Tx {
    /// Whether any window on this UI thread owns a typed drag.
    public func isAppDragging() -> Bool { AppDragSessionStore.current.isGloballyActive }

    /// The active drag and the pointer position at dispatch in this window.
    public func activeAppDrag() -> ActiveAppDragInfo? {
        AppDragSessionStore.current.activeInfo(at: runtimeActions["appDrag.pointer"] as? Vec2)
    }
}

/// The active slot is UI-thread-local. It owns a frozen visual tree without a
/// reference to the source window or application state. Each receiving window
/// shapes and paints that tree with its own scale, fonts and atlas.
internal final class PreparedDragPreview: @unchecked Sendable {
    let element: El<Void>
    let opacity: Float
    let grab: Vec2

    init(_ element: El<Void>, opacity: Float, grab: Vec2) {
        self.element = element
        self.opacity = opacity
        self.grab = grab
    }
}

internal struct DragPreviewState<State> {
    var armedRect: MotionRect?
    var grab = Vec2.zero
    var sourceSize = Vec2.zero
    var builder: ((State) -> El<State>)?
    var builtAtCommit: Int?
    var pointerLeft = false
    var viewRead = DragViewRead()
    var drawnId: AppDragId?
    var drawnRect: MotionRect?
    var scene: DragPreviewScene?

    mutating func clearSession() {
        armedRect = nil
        builder = nil
        builtAtCommit = nil
        pointerLeft = false
        scene = nil
    }
}

extension Runtime {
    /// Logical bounds [x, y, width, height] of the drag preview drawn in this
    /// window's most recent frame. A suppressed or off-window preview has no box.
    public func appDragPreviewRect() -> [Float]? {
        appDragState.preview.drawnRect.map(LayoutReadConstants.rectArray)
    }

    internal var appDragWindowPointer: Vec2? {
        guard !appDragState.preview.pointerLeft, !inputMachines.pressedLeft,
              appDragInViewport(pointerPosition) else { return nil }
        return pointerPosition
    }

    internal var appDragViewDirty: Bool {
        let read = appDragState.preview.viewRead
        guard read.observed else { return false }
        let active = appDragState.store.peek()?.id
        if active != read.id { return true }
        return active != nil && read.usesPointer && read.pointer != appDragWindowPointer
    }

    internal func sourceDragRect(_ index: Int) -> MotionRect? {
        guard flatNodes.indices.contains(index) else { return nil }
        let node = flatNodes[index]
        if let drawn = drawnRectByPath[node.path], drawn.width > 0 || drawn.height > 0 { return drawn }
        let target = node.targetRect
        return target.width > 0 || target.height > 0 ? target : nil
    }

    internal func prepareAppDragPreview(index: Int, at point: Vec2, spec: AppDragSourceSpec<State>) -> PreparedDragPreview? {
        let s = appDragState
        let press: Vec2
        if case .pending(_, let origin, _) = s.phase { press = origin } else { press = point }
        let rect = s.preview.armedRect ?? sourceDragRect(index)
        s.preview.clearSession()
        s.preview.grab = rect.map { Vec2(press.x - $0.left, press.y - $0.top) } ?? .zero
        s.preview.sourceSize = rect?.size ?? .zero
        s.preview.builder = spec.previewBuilder
        guard spec.previewBuilder == nil else { return nil }
        let opacity = spec.preview.previewOpacity()
        if let label = spec.preview.text() {
            let dark = surfaceDark()
            let look = HelpLook.system(dark: dark)
            let content: El<Void> = text(label)
                .color(look.ink)
                .font(TextStyle(size: 13, weight: 500, lineHeight: 18))
            let pill: El<Void> = el()
                .bg(look.fill)
                .rounded(6)
                .border(1, look.ringSpec?.color ?? .transparent)
                .shadow(Shadow(y: 4, blur: 12, color: .black.alpha(dark ? 0.36 : 0.16)))
                .px(10).py(5)
                .child(content)
            return PreparedDragPreview(pill, opacity: opacity ?? 0.95, grab: .zero)
        }
        guard let source = snapshotDragSource(at: index) else { return nil }
        return PreparedDragPreview(source, opacity: opacity ?? defaultDragPreviewOpacity, grab: s.preview.grab)
    }

    /// Resolve a custom preview after start and hover callbacks have run. Between
    /// commits the immutable tree travels with the pointer without rebuilding it.
    internal func syncAppDragPreview() {
        let s = appDragState
        guard let build = s.preview.builder, s.preview.builtAtCommit != viewCommitCount,
              let active = s.store.peek(), active.sourceWindow == s.windowId else { return }
        s.preview.builtAtCommit = viewCommitCount
        let tree = TextMeasure.withLentSystem(textSystem) { withTurnRead(build) }
        var element: El<Void> = tree.liftHandlers(isValid: { false }, get: { [state] in state }, set: { _ in }, visualOnly: true)
        func resolve(_ dimension: Dimension, _ size: Float) -> Dimension {
            guard case .fraction(let fraction) = dimension else { return dimension }
            return size > 0 ? .points(max(0, fraction * size)) : .auto
        }
        element.layout.width = resolve(element.layout.width, s.preview.sourceSize.x)
        element.layout.height = resolve(element.layout.height, s.preview.sourceSize.y)
        let prepared = PreparedDragPreview(element, opacity: active.preview.previewOpacity() ?? 1, grab: s.preview.grab)
        s.store.replacePreview(id: active.id, with: prepared)
    }

    /// Freeze mounted visual descendants in their currently drawn boxes. Copy
    /// parent-to-child offsets after scroll, so a departing or recycled row does
    /// not consult the source window's layout again.
    private func snapshotDragSource(at index: Int) -> El<Void>? {
        guard let root = sourceDragRect(index) else { return nil }
        let path = flatNodes[index].path
        var mounted: [(index: Int, rect: MotionRect)] = [(index, root)]
        var boxes = [index: root]
        for i in flatNodes.indices.dropFirst(index + 1) {
            let node = flatNodes[i]
            guard node.path.hasPrefix(path + "/") else { break }
            guard let parent = node.parentIndex, boxes[parent] != nil, !subtreeExiting(i) else { continue }
            let box = sourceDragRect(i) ?? node.targetRect
            mounted.append((i, box))
            boxes[i] = box
        }
        var children: [Int: [El<Void>]] = [:]
        for (i, box) in mounted.reversed() {
            let node = flatNodes[i]
            var source = node.el
            source.children = []
            var copy: El<Void> = source.liftHandlers(isValid: { false }, get: { [state] in state }, set: { _ in }, visualOnly: true)
            copy.children = Array((children.removeValue(forKey: i) ?? []).reversed())
            copy.layout.width = .points(box.width)
            copy.layout.height = .points(box.height)
            copy.layout.minWidth = .auto
            copy.layout.maxWidth = .auto
            copy.layout.minHeight = .auto
            copy.layout.maxHeight = .auto
            copy.layout.margin = .all(0)
            copy.layout.pinRight = nil
            copy.layout.pinBottom = nil
            copy.offset = .zero
            copy.scale = Vec2(1, 1)
            if let pose = scene.presented(node.nodeId) {
                copy.opacity = pose.opacity
                copy.corners = pose.corners
                copy.rotate = pose.rotate
                copy.blur = pose.blur
                if let fill = pose.fill { copy.background = Color(fill) }
                if let border = pose.border { copy.borderColor = Color(border) }
            }
            if i == index {
                copy.opacity = 1
                return copy
            }
            if let parent = node.parentIndex, let outer = boxes[parent] {
                children[parent, default: []].append(copy.absolute(x: box.left - outer.left, y: box.top - outer.top))
            }
        }
        return nil
    }
}
