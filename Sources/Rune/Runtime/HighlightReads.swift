import RuneMotion

/// The identity of a highlight in a particular text element. An edit may
/// change the upper bound while preserving its start.
public struct HighlightAnchor: Sendable, Equatable {
    public let node: NodeId
    public let range: Range<Int>

    public init(node: NodeId, range: Range<Int>) {
        self.node = node
        self.range = range
    }
}

/// A mark's union and constituent lines. Rectangles use [x, y, width, height]
/// in points, including the portions outside the current viewport.
public struct HighlightLayout: Sendable, Equatable {
    public let node: NodeId
    public let range: Range<Int>
    public let windowRect: [Float]
    public let viewportRect: [Float]
    public let lines: [[Float]]

    public var top: Float { viewportRect[1] }
    public var bottom: Float { top + viewportRect[3] }

    public func contentRect(scrollOffset: Vec2) -> [Float] {
        [viewportRect[0] + scrollOffset.x, top + scrollOffset.y, viewportRect[2], viewportRect[3]]
    }

    public func windowLines(viewportOrigin: Vec2) -> [[Float]] {
        lines.map { [$0[0] + viewportOrigin.x, $0[1] + viewportOrigin.y, $0[2], $0[3]] }
    }

    public func matchesAnchor(_ anchor: HighlightAnchor) -> Bool {
        node == anchor.node && range.lowerBound == anchor.range.lowerBound
    }
}

public struct HighlightLayoutBatch: Sendable, Equatable {
    public let viewportRect: [Float]?
    public let scrollOffset: Vec2
    public let scrollMax: Vec2
    public let previousAnchor: HighlightAnchor?
    public let matchedPrevious: Int?
    /// Aligned with the requested keys. Missing marks and marks in a secure
    /// subtree are nil, including all entries for a missing viewport.
    public let highlights: [HighlightLayout?]

    public func contentRect(_ highlight: HighlightLayout) -> [Float] {
        highlight.contentRect(scrollOffset: scrollOffset)
    }

    public func windowLines(_ highlight: HighlightLayout) -> [[Float]] {
        guard let viewportRect else { return [] }
        return highlight.windowLines(viewportOrigin: Vec2(viewportRect[0], viewportRect[1]))
    }
}

public struct HighlightLayoutQuery: Sendable, Equatable {
    public let viewport: String
    public let keys: [String]
    public private(set) var previous: String?

    public init(_ viewport: String, keys: [String]) {
        self.viewport = viewport
        self.keys = keys
    }

    public init(viewport: String, keys: [String]) {
        self.init(viewport, keys: keys)
    }

    public func previousKey(_ key: String) -> Self { previousKeyOpt(key) }
    public func previousKeyOpt(_ key: String?) -> Self {
        var result = self
        result.previous = key
        return result
    }
}

internal final class HighlightRead {
    typealias Body = (inout Any, HighlightLayoutBatch, inout Tx) -> Bool
    let query: HighlightLayoutQuery
    private var body: Body?
    private(set) var captured = false
    private(set) var anchor: HighlightAnchor?

    init(_ query: HighlightLayoutQuery, _ body: @escaping Body) {
        self.query = query
        self.body = body
    }

    func capture(_ previous: HighlightAnchor?) {
        guard !captured else { return }
        captured = true
        anchor = previous
    }

    func take() -> Body? {
        defer { body = nil }
        return body
    }
}

extension Tx {
    internal static let highlightReadsKey = "rune.readHighlights"
    internal var highlightReads: [HighlightRead] {
        get { runtimeActions[Self.highlightReadsKey] as? [HighlightRead] ?? [] }
        set { runtimeActions[Self.highlightReadsKey] = newValue.isEmpty ? nil : newValue }
    }

    /// Resolve a batch against this frame's final layout and scroll positions.
    /// State changes in the callback are visible to the next view.
    public mutating func readHighlightsAfterLayout<State>(
        _ viewport: String, keys: [String],
        _ body: @escaping (inout State, HighlightLayoutBatch, inout Tx) -> Void
    ) {
        readHighlightsAfterLayoutWith(HighlightLayoutQuery(viewport, keys: keys), body)
    }

    public mutating func readHighlightsAfterLayoutErased(
        _ viewport: String, keys: [String],
        _ body: @escaping (inout StateAccess, HighlightLayoutBatch, inout Tx) -> Void
    ) {
        readHighlightsAfterLayoutWithErased(HighlightLayoutQuery(viewport, keys: keys), body)
    }

    public mutating func readHighlightsAfterLayoutWith<State>(
        _ query: HighlightLayoutQuery,
        _ body: @escaping (inout State, HighlightLayoutBatch, inout Tx) -> Void
    ) {
        highlightReads.append(HighlightRead(query) { value, result, tx in
            guard var state = value as? State else { return false }
            body(&state, result, &tx)
            value = state
            return true
        })
    }

    public mutating func readHighlightsAfterLayoutWithErased(
        _ query: HighlightLayoutQuery,
        _ body: @escaping (inout StateAccess, HighlightLayoutBatch, inout Tx) -> Void
    ) {
        highlightReads.append(HighlightRead(query, Self.eraseRead(body)))
    }
}

private struct HighlightAccumulator {
    let node: NodeId
    let range: Range<Int>
    var rect: MotionRect
    var lines: [[Float]] = []
    var matched = false
}

extension Runtime {
    private func highlightViewport(_ selector: String) -> Int? {
        guard !selector.isEmpty else { return nil }
        return flatNodes.indices.first { index in
            let node = flatNodes[index]
            return node.el.layout.scrollAxes.contains(.vertical)
                && selectsElementSelector(selector, path: node.path, key: node.key)
                && !subtreeExiting(index)
        }
    }

    private func isInHighlightViewport(_ index: Int, _ viewport: Int) -> Bool {
        var current: Int? = index
        while let i = current {
            let node = flatNodes[i]
            if node.el.isSecure { return false }
            if i == viewport { return !subtreeExiting(index) }
            if node.el.anchor != nil { return false }
            current = node.parentIndex
        }
        return false
    }

    private func selectsHighlight(_ selector: String, _ index: Int, _ key: String) -> Bool {
        LayoutKeyIndex.selectsUnder(
            selector: selector, nodeIndex: index, nodes: flatNodes,
            keyOf: { $0.key }, parentOf: { $0.parentIndex }, highlightKey: key
        )
    }

    private func previousHighlight(_ query: HighlightLayoutQuery) -> HighlightAnchor? {
        guard let previous = query.previous, !previous.isEmpty,
              let viewport = highlightViewport(query.viewport) else { return nil }
        for index in flatNodes.indices {
            let node = flatNodes[index]
            guard let marks = node.el.textHighlights, !marks.isEmpty,
                  isInHighlightViewport(index, viewport),
                  node.el.handlers.activeEditLens(in: state)?.get(state).isSecure != true else { continue }
            for (slot, mark) in marks.enumerated() where mark.isCaret || !mark.byteRange.isEmpty {
                guard let key = mark.key, selectsHighlight(previous, index, key) else { continue }
                if mark.isCaret || node.el.hasEditLens {
                    guard !highlightBoxes(node: node, boxRect: node.targetRect, requested: [slot]).isEmpty else { continue }
                    return HighlightAnchor(node: node.nodeId, range: mark.authoredRange)
                }
                let box = nodeTextLayouts[node.nodeId]?.box
                let authored = node.el.liveText?.get() ?? node.el.plainText ?? node.el.richSpans?.map(\.text).joined()
                let projection = authored.flatMap { node.el.staticTextProjection($0) }
                let range = projection?.displayedRange(forSourceUTF8Range: mark.byteRange) ?? mark.byteRange
                let length = projection?.displayed.utf8.count ?? box?.authText.utf8.count ?? authored?.utf8.count ?? 0
                guard !range.isEmpty, range.lowerBound < length else { continue }
                if let cut = box?.shaped.elided {
                    let drawn = cut.mark(range.lowerBound, min(length, range.upperBound), isLink: false)
                    if drawn.lowerBound >= drawn.upperBound || drawn.lowerBound >= cut.drawnLength(contentBytes: length) {
                        continue
                    }
                }
                return HighlightAnchor(node: node.nodeId, range: mark.authoredRange)
            }
        }
        return nil
    }

    internal func captureHighlightAnchors(_ tx: Tx) {
        for request in tx.highlightReads where !request.captured {
            request.capture(previousHighlight(request.query))
        }
    }

    internal func latchHighlightReads(_ tx: Tx) {
        guard !tx.highlightReads.isEmpty else { return }
        captureHighlightAnchors(tx)
        pendingHighlightReads.append(contentsOf: tx.highlightReads)
        waker.wake()
    }

    internal func resolveHighlightLayout(
        _ query: HighlightLayoutQuery, previousAnchor: HighlightAnchor? = nil
    ) -> HighlightLayoutBatch {
        guard let viewport = highlightViewport(query.viewport) else {
            return HighlightLayoutBatch(
                viewportRect: nil, scrollOffset: .zero, scrollMax: .zero,
                previousAnchor: previousAnchor, matchedPrevious: nil,
                highlights: Array(repeating: nil, count: query.keys.count)
            )
        }
        let scroll = flatNodes[viewport]
        let origin = scroll.targetRect
        let position = preciseScrollOffset(path: scroll.path)
        let limit = preciseScrollMax(path: scroll.path)
        var wanted: [String: [Int]] = [:]
        for (slot, selector) in query.keys.enumerated() where !selector.isEmpty {
            LayoutKeyIndex.forEachTail(of: selector) { wanted[$0, default: []].append(slot) }
        }
        var accum = [HighlightAccumulator?](repeating: nil, count: query.keys.count)
        if !wanted.isEmpty {
            for index in flatNodes.indices {
                let node = flatNodes[index]
                guard let marks = node.el.textHighlights, !marks.isEmpty,
                      isInHighlightViewport(index, viewport) else { continue }
                var slotsByMark: [Int: [Int]] = [:]
                for (markIndex, mark) in marks.enumerated() where mark.isCaret || !mark.byteRange.isEmpty {
                    guard let key = mark.key, let slots = wanted[key] else { continue }
                    for slot in slots where selectsHighlight(query.keys[slot], index, key) {
                        slotsByMark[markIndex, default: []].append(slot)
                    }
                }
                guard !slotsByMark.isEmpty else { continue }
                let boxes = highlightBoxes(node: node, boxRect: node.targetRect, requested: Set(slotsByMark.keys))
                for (markIndex, box) in boxes {
                    guard let slots = slotsByMark[markIndex] else { continue }
                    let range = marks[markIndex].authoredRange
                    let line = [box.left - origin.left, box.top - origin.top, box.width, box.height]
                    let matched = previousAnchor?.node == node.nodeId && previousAnchor?.range.lowerBound == range.lowerBound
                    for slot in slots {
                        if accum[slot] == nil {
                            accum[slot] = HighlightAccumulator(node: node.nodeId, range: range, rect: box)
                        }
                        let rect = accum[slot]!.rect
                        accum[slot]!.rect = rect.union(box)
                        accum[slot]!.lines.append(line)
                        if matched { accum[slot]!.matched = true }
                    }
                }
            }
        }
        let highlights = accum.map { item -> HighlightLayout? in
            guard let item else { return nil }
            let rect = item.rect
            return HighlightLayout(
                node: item.node, range: item.range, windowRect: LayoutReadConstants.rectArray(rect),
                viewportRect: [rect.left - origin.left, rect.top - origin.top, rect.width, rect.height],
                lines: item.lines
            )
        }
        return HighlightLayoutBatch(
            viewportRect: LayoutReadConstants.rectArray(origin),
            scrollOffset: Vec2(scroll.flow == .rtl ? -Float(position.x) : Float(position.x), Float(position.y)),
            scrollMax: Vec2(Float(limit.x), Float(limit.y)), previousAnchor: previousAnchor,
            matchedPrevious: accum.firstIndex(where: { $0?.matched == true }), highlights: highlights
        )
    }

    /// Resolve every read before executing any callback. A callback can enqueue
    /// another batch, which observes the following frame's layout.
    internal func runPostLayoutHighlightReads(at now: Double) {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        let batch = pendingHighlightReads
        pendingHighlightReads = []
        var resolved: [(HighlightRead.Body, HighlightLayoutBatch)] = []
        for request in batch {
            guard let body = request.take() else { continue }
            resolved.append((body, resolveHighlightLayout(request.query, previousAnchor: request.anchor)))
        }
        for (body, layout) in resolved {
            var tx = makeTx(at: now)
            var box: Any = state
            guard let invoked = runGuardedHandler(&tx, at: now, preservingOuter: false, { txn in
                body(&box, layout, &txn)
            }) else { break }
            guard invoked, let updated = box as? State else { continue }
            state = updated
            if !tx.queuedReads.isEmpty {
                pendingPickReads.append(contentsOf: tx.queuedReads)
                tx.queuedReads = []
                waker.wake()
            }
            applyTx(tx, at: now, runPicks: false, countAsInput: false)
        }
    }
}

/// Zero-advance WORD JOINER replacement text has no glyph ink of its own.
/// Use the embedded child's layout slot for selection and highlight queries.
extension ElResolvedText {
    struct InlineReplacement {
        let content: Range<Int>
        let drawn: Range<Int>
        let rect: SIMD4<Float>
    }

    func inlineReplacements(
        in shaped: ShapedText, using system: TextSystem, pixelScale: Float
    ) -> [InlineReplacement] {
        guard caseMap != nil, !style.inlineBoxSpacers.isEmpty else { return [] }
        let bytes = displayedText.utf8
        let placeholder = "\u{2060}".utf8
        var advances: [Int: Float] = [:]
        var results: [InlineReplacement] = []
        for run in style.inlineBoxSpacers where run.box.width > 0 {
            guard run.offset >= 0, run.offset < bytes.count,
                  bytes.dropFirst(run.offset).starts(with: placeholder) else { continue }
            let content = run.offset..<(run.offset + placeholder.count)
            let drawn = shaped.elided?.mark(content.lowerBound, content.upperBound, isLink: false) ?? content
            guard !drawn.isEmpty else { continue }
            let at = drawn.lowerBound
            let caret = system.caretRect(in: shaped, utf8Offset: at, affinity: .downstream, pixelScale: pixelScale)
            let line = shaped.lineIndex(forUTF8Offset: at, affinity: .downstream)
            let baseline = shaped.lineBaselinesPx.indices.contains(line)
                ? shaped.lineBaselinesPx[line] / max(0.0001, pixelScale) : caret.y + style.size * 0.8
            let top = run.box.resolvedTopY(baseline: baseline, ascent: style.size * 0.8, descent: style.size * 0.2,
                                           lineTop: caret.y, lineHeight: caret.w)
            let x = caret.x + advances[at, default: 0]
            advances[at, default: 0] += run.box.width
            let rect = SIMD4<Float>(x, top, run.box.width, run.box.height)
            results.append(.init(content: content, drawn: drawn, rect: rect))
        }
        return results
    }
}
