import Foundation
import RuneMotion

/// Word and baseline origin in logical view points for a native dictionary panel.
public struct LookupWord: Sendable, Equatable {
    public let word: String
    public let baselineOrigin: Vec2
    public let fontSize: Float

    public init(word: String, baselineOrigin: Vec2, fontSize: Float) {
        self.word = word
        self.baselineOrigin = baselineOrigin
        self.fontSize = fontSize
    }
}

extension Runtime {
    /// Look up text under a view-space point, including non-selectable labels.
    /// No selection is created. A point on empty space never snaps to a nearby
    /// word. Opaque layers and secure fields block the content behind them.
    public func wordAtPoint(_ point: Vec2) -> LookupWord? {
        guard point.x.isFinite, point.y.isFinite, point.x >= 0, point.y >= 0,
              point.x < viewport.x, point.y < viewport.y else { return nil }
        syncRetainedHitsForInput()
        let order = hasPaintOrder ? paintOrderPaths : flatNodes.map(\.path)
        for path in order.reversed() {
            guard let i = nodeByPath[path], flatNodes.indices.contains(i),
                  !flatNodes[i].effectiveInert, selectionAllowed(i), !selectionSubtreeExiting(i), !isTextHidden(i),
                  let geom = hitGeometryByPath[path], geom.opacity > 0.001, !geom.isExiting,
                  let local = geom.unturnedLocalPoint(for: point) else { continue }
            let node = flatNodes[i]
            var next: Int? = i
            while let j = next {
                if flatNodes[j].el.isSecure { return nil }
                next = flatNodes[j].parentIndex
            }
            var flow: WindowSelectionLayout?
            var uncopied: [Range<Int>] = []
            if let lens = node.el.handlers.activeEditLens(in: state) {
                var edit = lens.get(state)
                if edit.isSecure { return nil }
                if !edit.text.isEmpty {
                    node.el.applyEditDisplayOverrides(to: &edit)
                    flow = fieldSelectionLayout(i, edit: edit).0
                }
            } else if node.el.plainText != nil || node.el.richSpans != nil ||
                        node.el._cold?.positionedTextPayload != nil {
                flow = windowSelectionLayout(i)
                uncopied = node.el.uncopiedRanges
                if !uncopied.isEmpty, let source = node.el.plainText, let map = node.el.staticTextProjection(source) {
                    uncopied = uncopied.map { map.displayedRange(forSourceUTF8Range: $0) }
                }
            }
            if let flow, let found = flow.lookup(at: local, el: node.el, uncopied: uncopied,
                                                 turn: geom.turn, using: textSystem) {
                return found
            }
            if node.el.background.a * geom.opacity >= 0.99 { return nil }
        }
        return nil
    }

    public func wordAtPoint(_ x: Float, _ y: Float) -> LookupWord? { wordAtPoint(Vec2(x, y)) }
}

private extension WindowSelectionLayout {
    func lookup<S>(at p: Vec2, el: borrowing El<S>, uncopied: [Range<Int>], turn: Turn?,
                   using system: TextSystem) -> LookupWord? {
        let text = flow.text
        guard !text.isEmpty, scale.x > 0, scale.y > 0 else { return nil }
        let x = (p.x - flow.origin.x) / scale.x, y = (p.y - flow.origin.y) / scale.y
        guard x.isFinite, y.isFinite else { return nil }
        let primary: Int
        let secondary: Int?
        var baseline: Float?
        if let pt = flow.positioned {
            let hit = pt.hit(x: x / max(0.0001, flow.scale.x), y: y / max(0.0001, flow.scale.y))
            primary = hit.clusterByte ?? hit.caretByte
            secondary = nil
        } else {
            guard let shaped = flow.shaped, shaped.cursorLineCount > 0 else { return nil }
            let line = shaped.custom?.lineIndex(y: y) ?? shaped.lineIndex(atLocalY: y, lineCount: shaped.cursorLineCount, localX: x)
            let hit = system.caretHit(in: shaped, on: line, atX: x, pixelScale: pixelScale)
            primary = flow.content(hit.utf8Offset)
            // A right-half hit often yields the caret after the cluster.
            // Test both candidate words against their actual selection boxes.
            secondary = primary > 0 ? SelectionMath.prevCharBoundary(in: text, offset: primary) : nil
            if shaped.lineBaselinesPx.indices.contains(line) {
                baseline = flow.origin.y + shaped.lineBaselinesPx[line] / pixelScale * scale.y
            }
        }
        for byte in [primary, secondary].compactMap({ $0 }) where byte >= 0 && byte < text.utf8.count {
            var (lo, hi) = SelectionMath.unitRange(in: text, at: byte, unit: .word, uncopied: uncopied)
            if let elided = flow.shaped?.elided {
                if byte < elided.head { hi = min(hi, elided.head) }
                else if byte >= elided.tail { lo = max(lo, elided.tail) }
                else { continue }
            }
            guard lo < hi else { continue }
            let word = String(decoding: text.utf8.dropFirst(lo).prefix(hi - lo), as: UTF8.self)
            guard word.unicodeScalars.contains(where: { $0.properties.isAlphabetic || $0.properties.numericType != nil }),
                  let rect = rangeBoxes(lo..<hi, using: system).first(where: { halfOpenContains($0, p) }) else { continue }
            let local = Vec2(rect.left, baseline ?? rect.top + 0.8 * rect.height)
            let origin: Vec2
            if let turn {
                guard let projected = turn.projectedPoint(local) else { return nil }
                origin = projected
            } else { origin = local }
            var size = el.textStyle.size
            var start = 0
            for span in el.richSpans ?? [] {
                let end = start + span.text.utf8.count
                if start <= lo && lo < end, let px = span.size { size = px }
                start = end
            }
            let fontSize = flow.positioned == nil ? max(1, size * scale.y) : max(1, rect.height)
            guard origin.x.isFinite, origin.y.isFinite, fontSize.isFinite else { return nil }
            return LookupWord(word: word, baselineOrigin: origin, fontSize: fontSize)
        }
        return nil
    }
}
