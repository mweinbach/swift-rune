import Foundation
import RuneMotion

internal struct SnapshotTextResult {
    var drawn: String?
    var elision: TextElision?
    var size: [Float]?
    var cut = false
    var caret: [Float]?
}

extension Runtime {
    private func snapshotParentLink(_ node: borrowing FlatNode) -> String? {
        if let link = node.el.linkURL.flatMap(WebURLSecurity.checkHref) { return link }
        var parent = node.parentIndex
        while let i = parent, flatNodes.indices.contains(i) {
            let ancestor = flatNodes[i]
            if ancestor.el.isSecure { return nil }
            if let link = ancestor.el.linkURL.flatMap(WebURLSecurity.checkHref) { return link }
            parent = ancestor.parentIndex
        }
        return nil
    }

    @inline(never)
    internal func snapshotText(
        _ recorder: FramePaintRecorder, element: borrowing El<State>, node: borrowing FlatNode,
        box: SnapshotNode, label: String?, editor: TextEdit?, redacted: Bool, focused: Bool,
        exiting: Bool, viewportClip: MotionRect, selection: Range<Int>?, textShift: SIMD2<Float>,
        linkBoxes: inout [String: [TextLinkBox]]
    ) -> SnapshotTextResult {
        let el = copy element
        let inset = textInsets(node)
        let width = max(0, node.targetRect.width - inset.left - inset.right)
        let frame = box.shape.rect
        let k = box.scale
        let origin = Vec2(frame.x + inset.left * k.x + textShift.x / pixelScale,
                          frame.y + inset.top * k.y + textShift.y / pixelScale)
        if el.hasTextPath { recorder.warn("text_path", box.key) }
        if el.hasTextGradient { recorder.warn("text_gradient", box.key) }
        if el.textEffectBleedPt > 0 { recorder.warn("text_effect", box.key) }
        if redacted {
            return snapshotMaskedText(recorder, el: el, node: node, box: box, editor: editor, label: label,
                                      width: width, origin: origin, focused: focused, viewportClip: viewportClip)
        }
        if let edit = editor {
            return snapshotField(recorder, el: el, node: node, box: box, editor: edit, width: width,
                                 origin: origin, focused: focused, exiting: exiting, viewportClip: viewportClip)
        }
        let resolved = ElDisplayResolver.resolveText(el: el, rawText: label, isSecure: redacted,
            innerHeight: max(0, node.targetRect.height - inset.top - inset.bottom))
        let wrap = resolved.style.layoutWrapWidth(width, scale: pixelScale)
        var shaped = resolved.shape(using: textSystem, maxWidth: wrap, pixelScale: pixelScale, emitGlyphs: false)
        let inner = max(0, frame.z - (inset.left + inset.right) * k.x)
        let shift = TextBoxGeometry.inlineOffset(align: el.textStyle.align,
            wrap: resolved.truncateFade ? .noWrap : resolved.style.wrap, shaped: shaped,
            innerWidth: inner, textScale: k.x, pixelScale: pixelScale)
        let display = shaped.drawnText
        let overflow = shaped.size.x * k.x > inner + TextBoxGeometry.fitSlack / pixelScale
        let truncating = resolved.truncateFade || resolved.style.wrap == .ellipsis || shaped.elided != nil
        let cut = shaped.wasTruncated || shaped.elided != nil || (truncating && overflow)
        var linkDecorations = LinkDecorations()
        var text = SnapshotText(item: box, display: display, origin: Vec2(origin.x + shift, origin.y),
                                style: resolved.style, labelWidth: width, redacted: redacted)
        let depth = recorder.depth
        let availableHeight = max(0, frame.w - (inset.top + inset.bottom) * k.y)
        let xClip = (truncating || el.liveText != nil) && overflow
        let yClip = el.liveText != nil && (shaped.lineCount > 1 || availableHeight == 0)
            && shaped.size.y * k.y > availableHeight + TextBoxGeometry.fitSlack / pixelScale
        var visible = viewportClip
        if xClip || yClip {
            if resolved.truncateFade && xClip { recorder.warn("soft_clip", box.key) }
            let rect = SIMD4(xClip ? frame.x + inset.left * k.x : viewportClip.left,
                             yClip ? frame.y + inset.top * k.y : viewportClip.top,
                             xClip ? inner : viewportClip.width, yClip ? availableHeight : viewportClip.height)
            visible = intersectRects(visible, .fromXYWH(rect.x, rect.y, rect.z, rect.w))
            recorder.push(.pushClip(RoundedBox(rect: rect)))
        }
        if !redacted {
            let map = resolved.caseMap
            let sourceSize = resolved.displayedText.utf8.count
            func project(_ range: Range<Int>) -> Range<Int> {
                map?.displayedRange(forSourceUTF8Range: range) ?? range
            }
            text.inheritedLink = snapshotParentLink(node)
            if let colors = el.displayedColors(resolved) {
                // Portable snapshots serialize text chunks, unlike the atlas path.
                text.spans = RichSpanFlattener.flattenSorted(colors.map { $0.toSpan() },
                                                             in: resolved.displayedText, base: resolved.style)
            } else {
                text.spans = resolved.spans ?? []
            }
            text.pills = shaped.elided?.pills(resolved.pills) ?? resolved.pills
            if (el.elRevealWordFade ?? -1) >= 0, let fade = wordRevealStore.phases[node.nodeId]?.fade {
                text.reveal = fade
                text.revealTime = scene.store.nodeTimeScale(node.nodeId) == 1
                    ? lastScaledAnimNow : scene.store.nodeTime(node.nodeId)
            }
            text.decorations = el.displayTextDecorations(nil).map { $0.withRange(project($0.range)) }
            text.lineFills = el._cold?.lineFills ?? []
            text.lineFillOrigin = origin
            text.lineFillCaseMap = resolved.caseMap
            text.highlights = (el.textHighlights ?? []).map {
                $0.projected(to: project($0.byteRange))
            }
            text.links = el.textLinks.map {
                var link = $0
                link.byteRange = project(link.byteRange)
                return link
            }
            if let cut = shaped.elided {
                text.spans = cut.mapSpans(text.spans, originalLength: sourceSize, drawn: display)
                text.highlights = cut.mapHighlights(text.highlights, contentLength: sourceSize)
                text.links = cut.mapLinks(text.links, contentLength: sourceSize).map(\.link)
                text.decorations = text.decorations.map { $0.withRange(cut.mark($0.start, $0.end, isLink: false)) }
            }
            if let selection, !selection.isEmpty {
                // Selection snapshots already use the displayed UTF-8 offsets.
                text.selection = [shaped.elided?.selectionRange(selection) ?? selection]
                let chosen = resolvedSelectionStyle(for: node)?.pick(active: caretWindowFocused)
                text.selectedInk = chosen?.ink
                let fallback = el.selectionColor ?? systemAccent().selection(dark: systemDark)
                text.selectedFill = chosen?.highlight ?? (caretWindowFocused ? fallback : fallback.scaleAlpha(0.55))
            }
            if !el.textLinks.isEmpty {
                recorder.linkEffects.removeAll(keepingCapacity: true)
                _ = recordAndEmitTextLinks(
                    snap: node, el: el, text: resolved.displayedText, authoredText: resolved.authoredText,
                    caseMap: resolved.caseMap, shaped: &shaped, pills: resolved.pills,
                    textOriginX: text.origin.x, textOriginY: text.origin.y, scaleVec: k,
                    pxScale: pixelScale, shapeScale: pixelScale, localAlpha: box.ink.opacity,
                    defaultTextColor: box.textColor, isFocused: focused, isExiting: exiting, shouldEmit: true,
                    visClip: viewportClip, linkBoxes: &linkBoxes,
                    decorations: &linkDecorations)
                for (range, effect) in recorder.linkEffects {
                    if let color = effect.color {
                        text.highlights.append(TextHighlight(range, bg: .transparent, fg: color))
                    }
                    if effect.underline == true {
                        var line = TextDecoration.underline(range)
                        if let ink = effect.underlineColor ?? effect.color { line = line.color(ink) }
                        text.decorations.append(line)
                    }
                }
            }
        }
        if !redacted {
            linkDecorations.apply(to: &shaped, spans: resolved.spans, spanRings: resolved.spanRings,
                                  engine: textSystem, pixelScale: pixelScale)
        }
        var markRanges: [Range<Int>] = []
        var markColor: Color?
        if !redacted, !exiting, let marks = selectionState.marks(at: node.path),
           let content = el.markableDisplayedText {
            for mark in marks where mark.matches(content) {
                mark.forEachPaintRange { range in
                    markRanges.append(shaped.elided?.selectionRange(range) ?? range)
                }
            }
            markColor = resolvedSelectionStyle(for: node)?.pick(active: true).highlight
                ?? el.selectionColor ?? systemAccent().selection(dark: systemDark)
        }
        text.emit(recorder, shaped: shaped, engine: textSystem, scale: pixelScale,
                  backgroundRings: linkDecorations.usesBackgrounds ? linkDecorations.rings : nil,
                  spanRadius: el.elSpanRadius, marks: markRanges, markColor: markColor, visible: visible)
        snapshotHighlightCarets(recorder, text: text, marks: (el.textHighlights ?? []).projected(on: resolved.caseMap),
                                content: resolved.displayedText, shaped: shaped)
        if !redacted && !exiting && selection?.isEmpty != false,
           let (drawn, ink, style, _, alpha) = browseCaretPaint(on: node, shaped: shaped,
                origin: text.origin, scale: k, shapeScale: pixelScale,
                pixelScale: pixelScale, foreground: box.textColor), ink.a * alpha > 0.0005 {
            recorder.append(.caret(PaintCaret(elementIndex: box.owner, rect: drawn.rect / pixelScale,
                                              color: box.ink(ink.scaleAlpha(alpha)), style: style, kind: .browse)))
        }
        recorder.pop(to: depth)
        return SnapshotTextResult(drawn: redacted ? nil : shaped.drawnText, elision: redacted ? nil : shaped.elided,
                                  size: redacted ? nil : [shaped.size.x, shaped.size.y], cut: cut)
    }

    private func snapshotHighlightCarets(
        _ recorder: FramePaintRecorder, text: SnapshotText, marks: [TextHighlight],
        content: String, shaped: ShapedText
    ) {
        guard !marks.isEmpty else { return }
        TextHighlightPainter.carets(marks, text: content, shaped: shaped, system: textSystem,
            origin: text.origin, transform: text.item.scale, layoutScale: pixelScale, pixelScale: pixelScale) { bar, color in
            guard bar.visible(in: text.item.shape.rect * pixelScale) else { return }
            recorder.fill(owner: text.item.owner, key: text.item.key, role: "highlight",
                          shape: RoundedBox(rect: bar.rect / pixelScale, radii: SIMD4(repeating: bar.radius / pixelScale)),
                          color: text.item.ink(color))
        }
    }

    @inline(never)
    private func snapshotField(
        _ recorder: FramePaintRecorder, el: El<State>, node: borrowing FlatNode, box: SnapshotNode,
        editor: TextEdit, width: Float, origin: Vec2, focused: Bool, exiting: Bool, viewportClip: MotionRect
    ) -> SnapshotTextResult {
        let edit = el.withEditDisplayOverrides(editor)
        let field = ElDisplayResolver.resolveInput(el: el, edit: edit, innerWidth: width, pxScale: pixelScale)
        let placeholder = field.showingPlaceholder
        let k = box.scale
        let geometry = placeholder ? nil : el.textGeometryLines.flatMap {
            TextGeometryLine.editingLayout($0, content: field.renderedString, style: field.style, scale: pixelScale)
        }
        var shape = geometry ?? textSystem.shape(
            text: field.renderedString, spans: field.spans, pills: field.pills, style: field.style,
            maxWidth: field.maxWidthForShape, pixelScale: pixelScale, emitGlyphs: false)
        if geometry == nil && !field.lineWidgets.isEmpty {
            shape = shape.withLineWidgetGaps(field.lineWidgets, scale: pixelScale).shaped
        }
        let scroll = geometry == nil ? computeSingleLineScroll(path: node.path, edit: edit, shaped: shape,
            isFocused: focused, showingPlaceholder: placeholder, innerWidthPt: width, pixelScale: pixelScale) : 0
        let fg = cxSettings.viewDefaults.textForeground
        let left = geometry == nil ? origin.x - scroll * k.x : box.shape.rect.x
        let top = geometry == nil ? origin.y : box.shape.rect.y
        var text = SnapshotText(item: box, display: field.renderedString, origin: Vec2(left, top),
                                style: field.style, labelWidth: width, redacted: false, placeholder: placeholder)
        if placeholder {
            text.item.textColor = el.fieldPlaceholderColor(foreground: fg)
        } else {
            text.inheritedLink = snapshotParentLink(node)
            text.spans = field.spans ?? []
            text.pills = field.pills
            text.highlights = (el.textHighlights ?? []).projected(on: edit)
            text.decorations = el.displayTextDecorations(edit)
            text.lineFills = el._cold?.lineFills ?? []
        }
        if focused && !placeholder {
            field.forEachSelection(edit) { range in text.selection.append(range) }
            text.selectedFill = el.fieldSelectionColor(foreground: fg, active: caretWindowFocused)
            text.selectedInk = el.resolvedSelectionStyle?.pick(active: caretWindowFocused).ink
        }
        let depth = recorder.depth
        // Multiline editors can grow to their full content and delegate both axes
        // to an ancestor. Avoid clipping their block and caret outsets in that case.
        // Field bounds have snapped to device pixels, while advances remain fractional.
        let slack = (0.5 + TextBoxGeometry.fitSlack) / pixelScale
        let bounds = box.shape.rect
        var visible = viewportClip
        if field.isSingleLine || geometry != nil || placeholder ||
           left < bounds.x - slack || top < bounds.y - slack ||
           left + shape.size.x * k.x > bounds.x + bounds.z + slack ||
           top + shape.size.y * k.y > bounds.y + bounds.w + slack {
            visible = intersectRects(visible, .fromXYWH(bounds.x, bounds.y, bounds.z, bounds.w))
            recorder.push(.pushClip(RoundedBox(rect: bounds)))
        }
        if !field.storedBlocks.isEmpty {
            let engine = textSystem
            let scale = pixelScale
            RichTextFieldRender.emitBlockDecorations(
                blocks: field.storedBlocks, softBreaks: edit.softBreaks, richStyle: field.richStyle,
                displayText: placeholder ? "" : field.renderedString, shaped: shape, textSystem: engine,
                font: placeholder ? el.textStyle : field.style, textColor: box.textColor, innerW: width * k.x,
                textOriginX: left, textOriginY: top, scaleVec: k, pxScale: scale, shapingScale: scale,
                rect: { rect, radius, color in
                    recorder.fill(owner: box.owner, key: box.key, role: "block_background",
                                  shape: RoundedBox(rect: rect / scale, radii: SIMD4(repeating: radius / scale)),
                                  color: box.ink(color))
                },
                glyph: { _, _, _ in },
                snapshotMarker: { label, style, color, line, right, baseline in
                    guard box.ink(color).a > 0.0005 else { return }
                    let marker = engine.shape(text: label, style: style, maxWidth: nil, pixelScale: scale,
                                              emitGlyphs: false)
                    let ascent = marker.lineBaselinesPx.first ?? style.size * 0.8 * scale
                    let mx = right - marker.lastLineWidthPx * k.x
                    let my = baseline - ascent * k.y
                    let origin = Vec2((k.x == 1 ? mx.rounded() : mx) / scale, (k.y == 1 ? my.rounded() : my) / scale)
                    var command = SnapshotText(item: box, display: label, origin: origin, style: style,
                                               labelWidth: marker.size.x, marker: true)
                    command.item.textColor = color
                    command.emit(recorder, shaped: marker, engine: engine, scale: scale, firstLine: line, visible: visible)
                }
            )
        }
        if !exiting && (el.spellcheck || edit.spellcheckEnabled) &&
            edit.preedit == nil && !isNodeReadOnly(node.index) {
            var waiting: Int?
            if focused {
                if fieldSpelling.watch?.path != node.path {
                    fieldSpelling.watch = SpellPauseWatch(path: node.path, text: edit.text)
                }
                waiting = fieldSpelling.watch?.observe(path: node.path, text: edit.text,
                    selection: edit.selectedUTF8Range, now: currentTime)
            }
            for range in activeMisspelledRanges(el: el, edit: edit, readOnly: false, pauseCaret: waiting) {
                let (a, b) = edit.displaySelectionRange(range.lowerBound, range.upperBound)
                if a < b { text.spelling.append(a..<b) }
            }
        }
        let composition = edit.preedit != nil ? edit.display().preedit : nil
        text.emit(recorder, shaped: shape, engine: textSystem, scale: pixelScale, composition: composition, visible: visible)
        snapshotHighlightCarets(recorder, text: text, marks: text.highlights, content: field.renderedString, shaped: shape)
        var result = SnapshotTextResult(drawn: shape.drawnText, elision: shape.elided,
                                        size: [shape.size.x, shape.size.y], cut: shape.wasTruncated)
        let drop = textDragDropCaret(for: node.path)
        if focused || drop != nil {
            let byte = drop.map { min(edit.displayIndex(forUTF8Offset: $0.byte), field.displayString.utf8.count) }
                ?? displayCaretByteOffset(for: edit, showingPlaceholder: placeholder)
            let logical = textSystem.caretRect(in: shape, utf8Offset: byte, affinity: drop?.side ?? edit.caretAffinity,
                                               pixelScale: pixelScale)
            let style = el._cold?.caretStyle
            let bar = DrawnCaret(line: text.rect(logical), originX: left, scale: k,
                                 pixelScale: pixelScale, style: style, customLine: geometry != nil)
            result.caret = bar.points(pixelScale)
            if drop != nil || caretWindowFocused {
                let fingerprint = CaretFingerprint.forInput(node: node.nodeId, edit: edit)
                let blinking = el.caretBlinkEnabled && !edit.hasSelection && edit.preedit == nil
                let opacity = drop == nil ? caretBlinkAlpha(target: fingerprint, allowBlink: blinking, pulse: style?.pulse) : 1
                let color = box.ink(el.fieldCaretColor(foreground: fg).scaleAlpha(opacity))
                func caret(_ draw: DrawnCaret, kind: CaretKind) {
                    guard color.a > 0.0005, draw.visible(in: box.shape.rect * pixelScale) else { return }
                    recorder.append(.caret(PaintCaret(elementIndex: box.owner, rect: draw.rect / pixelScale,
                                                      color: color, style: style ?? .default, kind: kind)))
                }
                if drop != nil || !edit.hasSelection || edit.isComposing { caret(bar, kind: .primary) }
                if drop == nil && edit.preedit == nil {
                    textSystem.secondaryCaretRects(for: edit, in: shape, origin: text.origin, scale: k,
                        layoutScale: pixelScale, pixelScale: pixelScale, style: style, glide: 0) {
                        caret($0, kind: .secondary)
                    }
                }
            }
        }
        recorder.pop(to: depth)
        return result
    }
}
