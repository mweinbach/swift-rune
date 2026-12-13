import RuneMotion

/// Why a requested element could not be clicked in the settled window.
public enum ClickError: Error, Sendable, Equatable, CustomStringConvertible {
    case notFound(key: String)
    case ambiguous(selector: String, candidates: [String])
    case zeroSize(key: String, rect: [Float])
    case notVisible(key: String, rect: [Float], visibleWithin: [Float])

    public var description: String {
        switch self {
        case .notFound(let key):
            return "cannot click \(String(reflecting: key)): no live element with that key"
        case .ambiguous(let selector, let candidates):
            return "cannot click \(selector): matched \(candidates.count) elements: [\(candidates.joined(separator: ", "))]"
        case .zeroSize(let key, let rect):
            return "cannot click \(String(reflecting: key)): element has zero or non-finite size \(rect) (x, y, width, height)"
        case .notVisible(let key, let rect, let visibleWithin):
            return "cannot click \(String(reflecting: key)): its box \(rect) (x, y, width, height) lies outside the visible area \(visibleWithin). Scroll it into view first."
        }
    }
}

extension Runtime {
    /// Settle movement, click the visible part of a keyed element, inline link
    /// or highlight, then render the resulting frame. Failed queries leave the
    /// pointer where it was.
    public func tryClick(_ key: String) throws(ClickError) {
        let step = 1.0 / 60.0
        settleAll()
        _ = frame(at: currentTime + step)
        try clickSettledPoint(findClickPoint(key))
    }

    internal func clickSettledPoint(_ point: Vec2) {
        let step = 1.0 / 60.0
        let now = currentTime
        pointerMove(to: point, at: now)
        pointerDown(at: point, at: now)
        pointerUp(at: point, at: now)
        _ = frame(at: now + step)
    }

    /// Test convenience for required targets. Use tryClick when absence or
    /// clipping is an expected result.
    public func click(_ key: String, file: StaticString = #fileID, line: UInt = #line) {
        do { try tryClick(key) }
        catch { preconditionFailure(error.description, file: file, line: line) }
    }

    internal func liveNamedIndex(_ key: String) -> Int? {
        guard !key.isEmpty else { return nil }
        return flatNodes.indices.first { index in
            let node = flatNodes[index]
            return selectsElementSelector(key, path: node.path, key: node.key) && !subtreeExiting(index)
        } ?? traceIndex(key)
    }

    /// Only consult portable selectors after trying every authored key. A
    /// scoped selector can include an alternate name on an ancestor alone.
    func traceIndex(_ selector: String, accepting: (Int) -> Bool = { _ in true }) -> Int? {
        guard layoutObservers.hasTraceKeys else { return nil }
        let scoped = selector.utf8.contains(47)
        let named = flatNodes.indices.first { i in
            let node = flatNodes[i]
            guard let key = node.el.reportedKey(scoped ? node.key : nil),
                  HeadlessTreePath.matches(selector: selector, key: key, ancestor: node.parentIndex,
                                         nodes: flatNodes, keyOf: { $0.el.reportedKey($0.key) },
                                         parentOf: { $0.parentIndex }) else { return false }
            return !subtreeExiting(i) && accepting(i)
        }
        if let named { return named }
        // A positional segment or escaped key belongs to the reported
        // tree. Translate through its native path, since reporting can
        // reorder siblings or project a virtual child.
        guard selector.utf8.contains(35) else { return nil }
        let snapshot = elements()
        guard let hit = findTraceElement(selector, in: snapshot, accepting: { i in
            guard let index = nodeByPath[snapshot[i].path] else { return false }
            return !subtreeExiting(index) && accepting(index)
        }) else { return nil }
        return nodeByPath[hit.path]
    }

    func reportedTraceElement(_ key: String) -> ElementInfo? {
        guard let i = traceIndex(key) else { return nil }
        let path = flatNodes[i].path
        return firstReportedElement { !$0.exiting && $0.path.utf8.elementsEqual(path.utf8) }
    }

    internal func inlineLinkRect(at i: Int, linkIndex: Int) -> MotionRect? {
        let node = flatNodes[i]
        if let box = linkBoxesByPath[node.path]?.first(where: { $0.linkIndex == linkIndex }),
           let line = box.windowRects.first {
            return .fromXYWH(line.x, line.y, line.z, line.w)
        }
        // Paint can skip offscreen glyphs. The retained layout still tells
        // the caller that the link exists and is outside its clip.
        guard let box = nodeTextLayouts[node.nodeId]?.box,
              node.el.textLinks.indices.contains(linkIndex) else { return nil }
        let raw = node.el.textLinks[linkIndex].byteRange
        let a = min(box.authText.utf8.count, max(0, raw.lowerBound))
        let b = min(box.authText.utf8.count, max(a, raw.upperBound))
        guard a < b else { return nil }
        let range = box.shaped.elided?.mark(a, b, isLink: true) ?? a..<b
        guard !range.isEmpty,
              let first = textSystem.selectionRects(in: box.shaped, utf8Range: range, pixelScale: pixelScale)
                .first(where: { $0.z > 0 && $0.w > 0 }) else { return nil }
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let scale = presentedScales[node.path] ?? Vec2(1, 1)
        let inset = textInsets(node)
        return .fromXYWH(rect.x + (inset.left + first.x) * scale.x, rect.y + (inset.top + first.y) * scale.y,
                         first.z * scale.x, first.w * scale.y)
    }

    internal func inlineQueryRect(_ key: String) -> (index: Int, rect: MotionRect)? {
        for i in flatNodes.indices {
            let node = flatNodes[i]
            guard !node.el.isSecure, let link = node.el.textLinks.firstIndex(where: { $0.id == key }),
                  !subtreeExiting(i), let rect = inlineLinkRect(at: i, linkIndex: link) else { continue }
            return (i, rect)
        }
        for i in flatNodes.indices {
            let node = flatNodes[i]
            guard let marks = node.el.textHighlights, !marks.isEmpty, !subtreeExiting(i) else { continue }
            var requested: Set<Int> = []
            for (index, mark) in marks.enumerated() {
                guard let name = mark.key else { continue }
                if LayoutKeyIndex.selectsUnder(
                    selector: key, nodeIndex: i, nodes: flatNodes,
                    keyOf: { $0.key }, parentOf: { $0.parentIndex }, highlightKey: name
                ) { requested.insert(index) }
            }
            guard !requested.isEmpty else { continue }
            let rect = presentedRectByPath[node.path] ?? node.targetRect
            let scale = presentedScales[node.path] ?? Vec2(1, 1)
            if let first = highlightBoxes(node: node, boxRect: rect, scale: scale, requested: requested).first {
                return (i, first.rect)
            }
        }
        return nil
    }

    internal func queryRect(_ key: String) -> (index: Int, rect: MotionRect)? {
        guard !key.isEmpty else { return nil }
        syncRetainedHitsForInput()
        if let i = liveNamedIndex(key) {
            let node = flatNodes[i]
            guard let rect = presentedRectByPath[node.path] ?? drawnRectByPath[node.path] else { return nil }
            return (i, rect)
        }
        return inlineQueryRect(key)
    }

    /// Find the midpoint of the visible intersection. The right and bottom
    /// edges are exclusive, even for a one-ulp-wide visible sliver.
    public func findClickPoint(_ key: String) throws(ClickError) -> Vec2 {
        guard let (i, rect) = queryRect(key) else { throw .notFound(key: key) }
        return try clickPointInNode(key, index: i, rect: rect)
    }

    internal func clickPointInNode(_ key: String, index i: Int, rect: MotionRect) throws(ClickError) -> Vec2 {
        let values = LayoutReadConstants.rectArray(rect)
        guard values.allSatisfy(\.isFinite), rect.width > 0, rect.height > 0 else {
            throw .zeroSize(key: key, rect: values)
        }
        let node = flatNodes[i]
        let geometry = hitGeometryByPath[node.path]
        let clip = geometry?.parentScreenClip ?? geometry?.outerClip ?? node.clipRect
        let within = intersectRects(clip, .fromXYWH(0, 0, viewport.x, viewport.y))
        let shown = intersectRects(rect, within)
        guard shown.width > 0, shown.height > 0 else {
            throw .notVisible(key: key, rect: values, visibleWithin: LayoutReadConstants.rectArray(within))
        }
        if geometry?.turn != nil {
            return Vec2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
        }
        let x = shown.x + shown.width * 0.5
        let y = shown.y + shown.height * 0.5
        return Vec2(x < shown.right ? x : shown.left, y < shown.bottom ? y : shown.top)
    }
}
