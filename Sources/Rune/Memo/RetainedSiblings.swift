import RuneMotion

/// A warm memo may surround a fixed retained host with immutable sibling
/// ranges. The host itself is rebuilt, so it never belongs to a range.
struct RetainedSiblingPlan {
    let host: Int
    let id: UInt64
    let ranges: [Range<Int>]

    private static func fixed(_ size: Dimension) -> Bool {
        switch size {
        case .points(let n), .fraction(let n): n.isFinite
        default: false
        }
    }

    private static func supportsFlatten<State>(_ el: borrowing El<State>) -> Bool {
        el._cold?.retainedRegion == nil && !el.hasEditLens && !el.isImeCursor &&
            !el.isSecure && !el.isModal && el._cold?.portalData == nil &&
            el.virtualEstimate == nil && el.virtualRowsSource == nil && el._cold?.virtualItemsSource == nil &&
            el.growthSpec == nil && el.foldGlideSpec == nil && el.layout.aspectFit == nil &&
            el.anchor == nil && el._cold?.handlersBox?.value.onPathBind == nil
    }

    private static func eligibleSibling<State>(_ root: El<State>) -> Bool {
        var stack = [root]
        while let el = stack.popLast() {
            guard supportsFlatten(el), !el.hasLiveSize, el.liveText == nil, el.stickyConfig == nil,
                  el.layout.scrollAxes.isEmpty, el.flightId == nil,
                  el._cold?.inlineBoxes == nil, el._cold?.trailingLastLine == nil,
                  el.lineWidgetRuns.isEmpty else { return false }
            stack.append(contentsOf: el.children)
        }
        return true
    }

    private static func heldRegion<State>(_ root: El<State>) -> Bool {
        var stack = [root]
        while let el = stack.popLast() {
            if el._cold?.retainedRegion != nil { return true }
            if let shared = el.memoLayoutChildren, shared.matches(el.children) {
                if shared.traits.contains(.retainedRegion) { return true }
            } else {
                stack.append(contentsOf: el.children)
            }
            if let portal = el._cold?.portalData {
                for entry in portal.entries { stack.append(entry.content) }
            }
        }
        return false
    }

    /// Called once per sealed child buffer, never on a memo cache hit.
    init?<State>(_ children: [El<State>]) {
        guard children.count >= 2 else { return nil }
        var candidate: Int?
        for i in children.indices where Self.heldRegion(children[i]) {
            guard candidate == nil else { return nil }
            candidate = i
        }
        guard let host = candidate else { return nil }
        let h = children[host]
        guard let id = h._cold?.retainedRegion?.id, h.storageKeyId != nil,
              h.children.isEmpty, h.memoLayoutChildren == nil,
              h.plainText == nil, h.richSpans == nil, h.liveText == nil,
              !h.isImeCursor, !h.isModal, !h.hasEditLens, !h.isSecure,
              h._cold?.handlersBox?.value.onPathBind == nil, h.liveBindings.isEmpty,
              h._cold?.portalData == nil, h.layout.scrollAxes.isEmpty, h.growthSpec == nil,
              h.foldGlideSpec == nil, h.virtualEstimate == nil, h.virtualRowsSource == nil,
              h._cold?.virtualItemsSource == nil, h.anchor == nil, h.layout.aspectFit == nil,
              h.flightId == nil, h.stickyConfig == nil,
              Self.fixed(h.layout.width), Self.fixed(h.layout.height) else { return nil }
        var ranges = [Range<Int>]()
        var run: Int?
        for index in children.indices {
            if index != host && Self.eligibleSibling(children[index]) {
                if run == nil { run = index }
            } else if let start = run {
                ranges.append(start..<index)
                if ranges.count == 4 { break }
                run = nil
            }
        }
        if let start = run, ranges.count < 4 { ranges.append(start..<children.count) }
        guard !ranges.isEmpty else { return nil }
        self.host = host
        self.id = id
        self.ranges = ranges
    }

    func canAttach<State>(to root: borrowing El<State>) -> Bool {
        Self.supportsFlatten(root) && !root.layout.scrollAxes.contains(.horizontal) &&
            root._cold?.inlineBoxes == nil && root._cold?.trailingLastLine == nil &&
            root.lineWidgetRuns.isEmpty
    }

    /// Output-dependent guards are rechecked after each isolated splice,
    /// since a region may acquire a field or another region at any time.
    func allowsReplay<State>(in root: borrowing El<State>, path: String, focused: String?) -> Bool {
        guard root.children.indices.contains(host) else { return false }
        let container = root.children[host]
        guard container._cold?.retainedRegion?.id == id, let key = container.storageKeyId,
              container.children.count == 1 else { return false }
        if let focused {
            let hostPath = path + "/@" + key
            if focused == hostPath || focused.hasPrefix(hostPath + "/") { return false }
        }
        var stack = container.children
        while let el = stack.popLast() {
            if el._cold?.retainedRegion != nil || el.hasEditLens || el.isImeCursor ||
                el.isSecure || el._cold?.portalData != nil || el.virtualEstimate != nil ||
                el._cold?.virtualItemsSource != nil || el.virtualRowsSource != nil { return false }
            stack.append(contentsOf: el.children)
        }
        return true
    }

    func cacheKey(_ path: String, _ start: Int) -> NodeId {
        // Sibling span identities cannot shadow ordinary slash-prefixed paths.
        NodeId.hash("\u{1F}siblings:\(start):\(path)")
    }
}
