import RuneMotion

/// Assistive scroll requests use a page by default and one line for `item`.
public enum AccessibilityScrollUnit: Sendable, Equatable {
    case item, page
}

/// Preserve the logical position even when two adjacent offsets have the same
/// Float projection (for example, a rebased virtual list beyond 2^24 points).
internal struct AccessibilityViewportScroll: Hashable, Sendable {
    let x: AccessibilityScrollRange?
    let y: AccessibilityScrollRange
    /// Drawn displacement in window points, including RTL, scale and turn.
    /// It can differ from the logical offset on a rebased wide viewport.
    let contentShift: Vec2

    init(offset: SIMD2<Double>, maximum: SIMD2<Double>, contentShift: Vec2) {
        self.contentShift = contentShift
        x = maximum.x > 0 ? .init(offset: offset.x, min: 0, max: maximum.x) : nil
        y = .init(offset: offset.y, min: 0, max: max(0, maximum.y))
    }
}

extension AccessibilityNode {
    /// AXScroll…ByPage is available only for an enabled, travelling axis.
    /// Raw action-only nodes can lack bounds, so retain those actions.
    internal var platformScrollActions: [AccessibilityAction] {
        guard actions.contains(where: { $0.isViewportScroll }) else { return actions }
        return actions.filter { action in
            guard action.isViewportScroll else { return true }
            guard !isDisabled else { return false }
            if action == .setScrollOffset { return true }
            let horizontal = action == .scrollLeft || action == .scrollRight
            guard let axis = horizontal ? horizontalScroll : verticalScroll else { return true }
            return axis.min.isFinite && axis.max.isFinite && axis.max > axis.min
        }
    }
}

extension AccessibilityAction {
    internal var isViewportScroll: Bool {
        switch self {
        case .scrollUp, .scrollDown, .scrollLeft, .scrollRight, .setScrollOffset: true
        default: false
        }
    }

    internal func acceptsScrollData(_ value: AccessibilityActionValue?) -> Bool {
        guard self == .setScrollOffset else { return true }
        guard case let .scrollOffset(x, y)? = value else { return false }
        return x.isFinite && y.isFinite
    }
}

/// A partial UI Automation request keeps an omitted axis live until the
/// runtime drains the request. Reading the original snapshot to fill it in
/// would erase any intervening programmatic or assistive scroll.
internal struct AccessibilityViewportOffsets: Sendable {
    let x: Double?
    let y: Double?

    func usable<State>(on index: Int, in runtime: Runtime<State>) -> Bool {
        guard x != nil || y != nil, x?.isFinite != false, y?.isFinite != false else { return false }
        let node = runtime.flatNodes[index]
        if x == nil { return runtime.a11yScrollEnabled(.scrollDown, on: node) }
        if y == nil { return runtime.a11yScrollEnabled(.scrollRight, on: node) }
        return runtime.a11yScrollEnabled(.setScrollOffset, on: node)
    }
}

extension Runtime {
    internal func a11yScrollEnabled(_ action: AccessibilityAction, on node: FlatNode) -> Bool {
        let axes = node.el.layout.scrollAxes
        guard !axes.isEmpty, node.el._cold?.a11yProxy?.actions == nil,
              !isNodeDisabled(node.index) else { return false }
        switch action {
        case .setScrollOffset: return true
        case .scrollLeft, .scrollRight:
            return axes.contains(.horizontal) && preciseScrollMax(path: node.path).x > 0
        case .scrollUp, .scrollDown:
            return axes.contains(.vertical) && preciseScrollMax(path: node.path).y > 0
        default: return false
        }
    }

    internal func enqueueSemanticScrollOffset(_ id: String, x: Double?, y: Double?,
                                              fence: SemanticActionFence) throws(SemanticActionRejection) {
        try enqueueSemanticAction(.init(id: id, action: .setScrollOffset, value: nil,
                                        fence: fence, offsets: .init(x: x, y: y)))
    }

    @discardableResult
    internal func performAccessibilityOffset(_ id: String, offsets: AccessibilityViewportOffsets,
                                             at now: Double) -> Bool {
        guard let index = a11yTargetIndex(id), a11yAllowed(index),
              offsets.usable(on: index, in: self) else { return false }
        let path = flatNodes[index].path
        var tx = makeTx(at: now, source: index)
        switch (offsets.x, offsets.y) {
        case let (x?, y?): tx.scrollToInstantF64(path, x: x <= 0 ? 0 : x, y: y <= 0 ? 0 : y)
        case let (x?, nil): tx.scrollToXF64(path, x <= 0 ? 0 : x)
        case let (nil, y?): tx.scrollToYF64(path, y <= 0 ? 0 : y)
        case (nil, nil): return false
        }
        applyTx(tx, at: now)
        dirtyCommit(at: now, why: CommitWhy.input)
        noteUnstampedInput()
        return true
    }

    /// One native IScrollProvider.Scroll call can move two axes, each by
    /// either one line (±1) or one page (±2). Validate both before dispatch.
    internal func performAccessibilitySteps(_ id: String, x: Int, y: Int, at now: Double) -> Bool {
        guard (-2...2).contains(x), (-2...2).contains(y), x != 0 || y != 0,
              let index = a11yTargetIndex(id), a11yAllowed(index) else { return false }
        let node = flatNodes[index]
        guard x == 0 || a11yScrollEnabled(x < 0 ? .scrollLeft : .scrollRight, on: node),
              y == 0 || a11yScrollEnabled(y < 0 ? .scrollUp : .scrollDown, on: node) else { return false }
        func distance(_ amount: Int, viewport: Float) -> Double? {
            guard amount != 0 else { return nil }
            return (amount < 0 ? -1.0 : 1.0) * (abs(amount) == 2 ? Double(viewport) * 0.9 : 40)
        }
        let dx = distance(node.flow == .rtl ? -x : x, viewport: node.localRect.width)
        let dy = distance(y, viewport: node.localRect.height)
        guard dx?.isFinite != false, dy?.isFinite != false else { return false }
        var tx = makeTx(at: now, source: index)
        tx.scrollByF64(node.path, dx: dx, dy: dy)
        applyTx(tx, at: now)
        dirtyCommit(at: now, why: CommitWhy.input)
        noteUnstampedInput()
        return true
    }

    internal func performAccessibilityScroll(_ id: String, action: AccessibilityAction,
                                             value: AccessibilityActionValue?, at now: Double) -> Bool {
        if action == .setScrollOffset {
            guard case let .scrollOffset(x, y)? = value else { return false }
            return performAccessibilityOffset(id, offsets: .init(x: x, y: y), at: now)
        }
        let step = value == .scrollUnit(.item) ? 1 : 2
        switch action {
        case .scrollUp: return performAccessibilitySteps(id, x: 0, y: -step, at: now)
        case .scrollDown: return performAccessibilitySteps(id, x: 0, y: step, at: now)
        case .scrollLeft: return performAccessibilitySteps(id, x: -step, y: 0, at: now)
        case .scrollRight: return performAccessibilitySteps(id, x: step, y: 0, at: now)
        default: return false
        }
    }
}
