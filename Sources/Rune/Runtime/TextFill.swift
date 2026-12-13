import Foundation
import RuneMotion

// A long paste's paragraphs that wait to be shaped (`LazyFill`): shaped a few a frame, those the
// field shows first, and all of those near what an input needs before it reads them
// (`runtime/text_fill.rs`).

/// How long a frame shapes waiting paragraphs, in seconds (`BUDGET`, 1.5 ms).
internal let textFillBudget: Double = 0.0015

extension Runtime {
    /// Shape the waiting paragraphs that this paint can see before it reads caret, selection,
    /// or glyph geometry. Other paragraphs keep their exact estimated height for the budgeted fill.
    internal func prepareVisibleParagraphs(in box: TextLayoutBox, field: NodeId, window: TextRasterWindow?) -> TextLayoutBox {
        guard let layout = box.paragraphs, layout.waiting else { return box }
        if let window, window.lowerY >= window.upperY { return box }
        let band = window?.expanded(for: box.style, spans: box.spans, scale: layout.scale)
        let rows = (max(0, (band?.lowerY ?? 0) * layout.scale),
                    min(layout.height, band.map { $0.upperY * layout.scale } ?? layout.height))
        guard rows.0 < rows.1, textFillHasWork(layout, rows: rows, reach: 0) else { return box }
        let fill = FrameStageEmitter.withTextFillStage {
            textSystem.fillParagraphs(layout, budget: .infinity, rows: rows, reach: 0, field: field.rawValue)
        }
        guard let (filled, moved) = fill else { return box }
        interactionFrame.textFillGen &+= 1
        let result = textSystem.paragraphBox(filled, text: box.authText, spans: box.spans, style: box.style, pixelScale: box.pixelScale)
        if let prior = nodeTextLayouts[field], prior.box.paragraphs === layout {
            nodeTextLayouts[field] = RetainedLayoutCoordinator.TextLayoutRecord(box: result, isInput: prior.isInput)
        }
        if moved || (box.style.wrap == .noWrap && abs(filled.fullWidth - layout.fullWidth) > 0.5) {
            needsCommit = true
        }
        return result
    }

    /// A single frame budget is shared across eligible blocks. Offscreen
    /// by-line labels stay deferred until their painted band comes near them.
    internal func fillText() -> Bool {
        fillTextWithin(budget: textFillBudget)
    }

    internal func fillTextNear() {
        _ = fillTextWithin(budget: .infinity, reach: 1)
    }

    // An editor can have a deferred layout before it has any painted rows.
    internal var textFillCandidatesExist: Bool {
        !textRows.isEmpty || !layoutObservers.editors.isEmpty
    }

    internal func fillTextNearNode(_ target: Int, also secondary: Int? = nil) {
        guard textFillCandidatesExist, flatNodes.indices.contains(target) else { return }
        _ = fillTextWithin(budget: .infinity, reach: 1, target: target, secondary: secondary)
    }

    internal func fillTextNearPath(_ path: String?, also other: String? = nil) {
        guard textFillCandidatesExist else { return }
        let first = path.flatMap(currentNodeIndex)
        let second = other.flatMap(currentNodeIndex)
        guard let index = first ?? second else { return }
        fillTextNearNode(index, also: second)
    }

    private func textFillHasWork(_ layout: ParagraphLayout, rows: (Float, Float), reach: Float) -> Bool {
        guard layout.waiting else { return false }
        if reach.isInfinite { return true }
        let start = rows.0 - reach, end = rows.1 + reach
        let i = partitionPoint(layout.paragraphs) { $0.y + $0.height < start }
        for q in layout.paragraphs[i...] {
            if q.y > end { break }
            if !q.shaped { return true }
        }
        return false
    }

    internal var textFillDue: Bool {
        for (id, rows) in textRows {
            guard nodeIndexById[id] != nil, let record = nodeTextLayouts[id],
                  let layout = record.box.paragraphs, layout.waiting else { continue }
            if record.isInput || textFillHasWork(layout, rows: rows, reach: max(rows.1 - rows.0, 0) + 1) {
                return true
            }
        }
        return false
    }

    private struct TextFillCandidate {
        let index: Int
        let rows: (Float, Float)
        let reach: Float
        let background: Bool
    }

    internal func fillTextWithin(budget: Double, reach: Float? = nil, target: Int? = nil,
                                 secondary: Int? = nil) -> Bool {
        let editors = layoutObservers.editors
        let bounded = budget.isFinite
        guard !textRows.isEmpty || !editors.isEmpty else {
            if bounded { textFillCursor = 0 }
            return false
        }
        let focused = focusedPath.flatMap(currentNodeIndex)
        var candidates: [TextFillCandidate] = []
        var needsPrune = false
        func within(_ index: Int) -> Bool {
            guard let target else { return true }
            var next: Int? = index
            while let current = next {
                if current == target || current == secondary { return true }
                next = flatNodes[current].parentIndex
            }
            return false
        }
        func append(_ i: Int, _ rec: RetainedLayoutCoordinator.TextLayoutRecord,
                    _ p: ParagraphLayout, _ rows: (Float, Float), background: Bool) {
            let r = rec.isInput && reach == nil ? Float.infinity : max(rows.1 - rows.0, 0) * (reach ?? 1) + 1
            if textFillHasWork(p, rows: rows, reach: r) {
                candidates.append(TextFillCandidate(index: i, rows: rows, reach: r, background: background))
            }
        }
        for (id, rows) in textRows {
            guard let i = nodeIndexById[id], let rec = nodeTextLayouts[id],
                  let p = rec.box.paragraphs, p.waiting else {
                needsPrune = true
                continue
            }
            if within(i) { append(i, rec, p, rows, background: false) }
        }
        for i in editors where flatNodes.indices.contains(i) {
            let id = flatNodes[i].nodeId
            guard textRows[id] == nil, let rec = nodeTextLayouts[id], rec.isInput,
                  let p = rec.box.paragraphs, p.waiting, within(i) else { continue }
            append(i, rec, p, (0, 0), background: i != focused)
        }

        var shapedAny = false
        defer {
            if needsPrune || shapedAny, !textRows.isEmpty {
                textRows = textRows.filter { id, _ in
                    nodeIndexById[id] != nil && nodeTextLayouts[id]?.box.paragraphs?.waiting == true
                }
            }
        }
        guard !candidates.isEmpty else {
            if bounded { textFillCursor = 0 }
            return false
        }
        candidates.sort { a, b in
            if a.background != b.background { return !a.background }
            if a.index == focused { return b.index != focused }
            if b.index == focused { return false }
            return a.index < b.index
        }
        // Rotate visible blocks and waiting background editors separately.
        // Leave the array in order and map each position to avoid copying it.
        let split = candidates.firstIndex(where: \.background) ?? candidates.count
        let cursor = bounded ? textFillCursor : 0
        let epoch = textSystem.currentFontEpoch
        return FrameStageEmitter.withTextFillStage {
            let clock = ContinuousClock()
            let start = bounded ? clock.now : nil
            var more = false
            for offset in candidates.indices {
                let remaining: Double
                if let start {
                    let elapsed = start.duration(to: clock.now).components
                    remaining = max(0, budget - Double(elapsed.seconds) - Double(elapsed.attoseconds) * 1e-18)
                    if shapedAny && remaining <= 0 { more = true; break }
                } else {
                    remaining = .infinity
                }
                let base = offset < split ? 0 : split
                let length = offset < split ? split : candidates.count - split
                let c = candidates[base + ((offset - base) + cursor % length) % length]
                let id = flatNodes[c.index].nodeId
                guard let rec = nodeTextLayouts[id], let p = rec.box.paragraphs, p.waiting else { continue }
                if PaintKeep.textEpochStale(nodeTextEpoch: p.shapedEpoch, current: epoch, hasText: true) {
                    needsCommit = true
                    continue
                }
                guard let (built, moved) = textSystem.fillParagraphs(
                    p, budget: remaining, rows: c.rows, reach: c.reach, field: id.rawValue
                ) else { continue }
                shapedAny = true
                interactionFrame.textFillGen &+= 1
                more = more || (rec.isInput ? built.waiting : textFillHasWork(built, rows: c.rows, reach: c.reach))
                let box = textSystem.paragraphBox(built, text: rec.box.authText, spans: rec.box.spans,
                                                   style: rec.box.style, pixelScale: rec.box.pixelScale)
                nodeTextLayouts[id] = RetainedLayoutCoordinator.TextLayoutRecord(box: box, isInput: rec.isInput)
                if moved || (rec.box.style.wrap == .noWrap && abs(built.fullWidth - p.fullWidth) > 0.5) {
                    needsCommit = true
                }
            }
            if bounded { textFillCursor = more ? (textFillCursor &+ 1) & Int.max : 0 }
            return more
        }
    }


    /// Whether `ev` reads a text's layout away from its caret: caret movement or a shortcut.
    /// Text typed, deleted or composed at the caret doesn't (`reads_text_layout`).
    internal static func readsTextLayout(_ ev: KeyEvent) -> Bool {
        switch ev.key {
        case .text, .space, .backspace, .delete:
            return ev.mods.cmd || ev.mods.logo || ev.mods.ctrl || ev.mods.alt
        case .modifier:
            return false
        default:
            return true
        }
    }

    /// The paragraph request for a field's layout (`TextSpec::by_paragraph` /
    /// `paragraphs_flow` / `plaintext_flow`, resolved into its style by
    /// `ElDisplayResolver.applyByParagraph`): nil when it lays out as one text. A field with
    /// blocks other than paragraphs keeps one text layout, whose paragraphs
    /// read the same ways (`TextStyle.byParagraphStart`), pills isolated.
    internal static func paragraphRequest(field: NodeId, el: El<State>, edit: TextEdit, resolved: ElResolvedInput) -> ParagraphRequest? {
        guard !resolved.showingPlaceholder, !resolved.isSecure, let start = resolved.style.byParagraphStart,
              // A rich field shows a block per line, `.paragraph` when it has none: plain while
              // every block is a paragraph (`paragraphs.rs` `plain`).
              resolved.storedBlocks.allSatisfy({ $0 == .paragraph }) else { return nil }
        return ParagraphRequest(field: field.rawValue, forced: resolved.style.direction, startFlow: start,
                                highlights: el.textHighlights ?? [], spanProof: el.spanProof(for: resolved.spans))
    }

    /// Paragraph request for a static multi-line text marked with `El.byLine()` (`#1133`),
    /// such as Markdown fenced code blocks. Reuses unchanged line layouts across streaming commits.
    internal static func staticByLineParagraphRequest(
        nodeId: NodeId,
        el: El<State>,
        style: TextStyle,
        spans: [TextSpan]?,
        pills: [PillChip]
    ) -> ParagraphRequest? {
        guard el.isByLine, !el.isSecure, !el.inheritsSecureText,
              style.maxLines == 0, style.wrap != .ellipsis else {
            return nil
        }
        let flow = style.direction ?? .ltr
        return ParagraphRequest(
            field: nodeId.rawValue,
            forced: flow,
            startFlow: flow,
            highlights: el.textHighlights ?? [],
            byLine: true,
            spanProof: el.spanProof(for: spans)
        )
    }
}

extension Runtime {
    /// Follow the same by-paragraph, masked, rich and projected geometry as
    /// painting and input hit tests. In particular never shape a password's
    /// model text as a cacheable label while servicing a caret scroll request.
    internal func inputCaretLayout(_ node: FlatNode, edit: TextEdit, innerWidth: Float) -> (ShapedText, Int) {
        var displayEdit = node.el.withEditDisplayOverrides(edit)
        if node.el.isSecure {
            displayEdit.isSecure = true
            if let revealed = node.el.revealedOverride { displayEdit.isRevealed = revealed }
        }
        let input = ElDisplayResolver.resolveInput(el: node.el, edit: displayEdit, innerWidth: innerWidth, pxScale: pixelScale)
        let request = input.lineWidgets.isEmpty
            ? Self.paragraphRequest(field: node.nodeId, el: node.el, edit: displayEdit, resolved: input) : nil
        let text = textSystem.layoutInput(
            text: input.renderedString, spans: input.spans, pills: input.pills, style: input.style,
            maxWidth: input.maxWidthForShape, pixelScale: pixelScale, emitGlyphs: false,
            keep: input.isSecure ? .secret : .cached, request: request,
            maskedDisplay: input.maskedDisplay && !input.showingPlaceholder
        ).shaped
        let shaped = input.lineWidgets.isEmpty ? text : text.withLineWidgetGaps(input.lineWidgets, scale: pixelScale).shaped
        return (shaped, displayCaretByteOffset(for: displayEdit, showingPlaceholder: input.showingPlaceholder))
    }
}
