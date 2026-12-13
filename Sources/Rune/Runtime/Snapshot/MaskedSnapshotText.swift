import RuneMotion

extension Runtime {
    /// Keep snapshots independent of the author's plaintext advances and the
    /// live input's horizontal pan. A hidden single line already has safe,
    /// per-scalar bullet geometry. Revealed and inherited secrets use one
    /// fixed mask regardless of content, length or source selection offsets.
    @inline(never)
    internal func snapshotMaskedText(
        _ recorder: FramePaintRecorder, el: borrowing El<State>, node: borrowing FlatNode, box: SnapshotNode,
        editor: TextEdit?, label: String?, width: Float, origin: Vec2, focused: Bool, viewportClip: MotionRect
    ) -> SnapshotTextResult {
        let mask: String
        let singleLine: Bool
        let caretByte: Int
        var selections = [Range<Int>]()
        var extraCarets = 0
        if let edit = editor {
            singleLine = el.fieldSingleLine ?? !edit.multiline
            if edit.isSecure && !edit.isRevealed && singleLine {
                var hidden = edit
                hidden.applyFieldLineMode(singleLine: true)
                mask = hidden.displayString
                caretByte = hidden.displayIndex(forUTF8Offset: hidden.cursor)
                if focused && hidden.hasSelection {
                    let range = hidden.selectedUTF8Range
                    let lower = hidden.displayIndex(forUTF8Offset: range.lowerBound)
                    let upper = hidden.displayIndex(forUTF8Offset: range.upperBound)
                    if lower < upper { selections.append(lower..<upper) }
                }
            } else {
                mask = edit.textByteCount == 0 ? "" : TextSystem.secureSnapshotMask
                caretByte = mask.utf8.count
                if focused {
                    if edit.hasSelection && !mask.isEmpty { selections.append(0..<caretByte) }
                    if edit.preedit == nil {
                        for extra in edit.secondaryCarets() {
                            if extra.anchor == extra.focus { extraCarets += 1 }
                            else if !mask.isEmpty { selections.append(0..<caretByte) }
                        }
                    }
                }
            }
        } else {
            let content = label?.isEmpty == false || el.richSpans?.contains(where: { !$0.text.isEmpty }) == true
                || el.liveText?.get().isEmpty == false || el.advanceInRun != nil
            mask = content ? TextSystem.secureSnapshotMask : ""
            singleLine = false
            caretByte = mask.utf8.count
        }

        let layout = textSystem.shapeSecureSnapshot(mask: mask, style: el.textStyle, pixelScale: pixelScale)
        let k = box.scale
        let depth = recorder.depth
        defer { recorder.pop(to: depth) }
        var textOrigin = origin
        let style = el._cold?.caretStyle
        let caret = textSystem.caretRect(in: layout, utf8Offset: caretByte, upstream: false, pixelScale: pixelScale)
        if editor != nil {
            if singleLine && focused {
                let caretWidth = max(1, ((style?.width ?? CaretStyle.defaultWidth) * pixelScale).rounded())
                let half: Float = abs((style?.width ?? CaretStyle.defaultWidth) - CaretStyle.defaultWidth) > 1e-6
                    ? caretWidth / 2 : 0
                let full = layout.size.x * pixelScale
                let visible = width * pixelScale
                let cx = layout.primaryIsRTL ? full - caret.x * pixelScale : caret.x * pixelScale
                let left = max(0, cx - half)
                let maxRight = max(full, max(0, full - half) + caretWidth)
                let pan = min(left, max(0, left + caretWidth - visible), max(0, maxRight - visible))
                textOrigin.x -= (layout.primaryIsRTL ? -pan : pan) * k.x / pixelScale
            }
            recorder.push(.pushClip(RoundedBox(rect: box.shape.rect)))
        } else {
            let inner = width * k.x
            textOrigin.x += TextBoxGeometry.inlineOffset(align: el.textStyle.align, wrap: .noWrap,
                shaped: layout, innerWidth: inner, textScale: k.x, pixelScale: pixelScale)
            if (el.isTruncateFadeEnabled || el.textStyle.wrap == .ellipsis || el.liveText != nil)
                && layout.size.x * k.x > inner {
                let rect = SIMD4(origin.x, viewportClip.top, inner, viewportClip.height)
                recorder.push(.pushClip(RoundedBox(rect: rect)))
            }
        }

        var base = el.textStyle
        base.spanStyles = []
        base.maxLines = 0
        let fg = cxSettings.viewDefaults.textForeground
        var text = SnapshotText(item: box, display: mask, origin: textOrigin, style: base,
                                labelWidth: width, redacted: true)
        text.selection = selections
        if !selections.isEmpty {
            text.selectedFill = el.fieldSelectionColor(foreground: fg, active: caretWindowFocused)
        }
        if !mask.isEmpty { text.emit(recorder, shaped: layout, engine: textSystem, scale: pixelScale, visible: viewportClip) }
        var result = SnapshotTextResult()
        guard let edit = editor, focused else { return result }
        let draw = DrawnCaret(line: text.rect(caret), originX: textOrigin.x, scale: k,
                              pixelScale: pixelScale, style: style)
        result.caret = draw.points(pixelScale)
        guard caretWindowFocused, draw.visible(in: box.shape.rect * pixelScale) else { return result }
        let target = CaretFingerprint(node: node.nodeId, anchor: caretByte, focus: caretByte, upstream: false,
                                      textLen: mask.utf8.count, aroundHash: 0, extraHash: 0)
        let alpha = caretBlinkAlpha(target: target, allowBlink: el.caretBlinkEnabled && !edit.hasSelection
                                    && edit.preedit == nil, pulse: style?.pulse)
        let ink = box.ink(el.fieldCaretColor(foreground: fg).scaleAlpha(alpha))
        guard ink.a > 0.0005 else { return result }
        func append(_ kind: CaretKind) {
            recorder.append(.caret(PaintCaret(elementIndex: box.owner, rect: draw.rect / pixelScale,
                                              color: ink, style: style ?? .default, kind: kind)))
        }
        if !edit.hasSelection || edit.isComposing { append(.primary) }
        for _ in 0..<extraCarets { append(.secondary) }
        return result
    }
}
