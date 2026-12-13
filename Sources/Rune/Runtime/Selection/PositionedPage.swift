import RuneMotion

extension PositionedTransform {
    /// Page boxes are half-open. Snap both edges to keep neighboring
    /// annotations contiguous when the view box has fractional scale.
    func pixelRect(_ r: [Float]) -> SIMD4<Float> {
        let left = (ox + r[0] * sx).rounded()
        let top = (oy + r[1] * sy).rounded()
        let right = (ox + (r[0] + r[2]) * sx).rounded()
        let bottom = (oy + (r[1] + r[3]) * sy).rounded()
        return SIMD4(left, top, max(0, right - left), max(0, bottom - top))
    }

    static func pageBox(_ page: PositionedText, inset: Sides, rect: MotionRect, scale: Vec2) -> Self {
        let x = rect.left + inset.left * scale.x
        let y = rect.top + inset.top * scale.y
        guard page.viewBox != nil else { return Self(ox: x, oy: y, sx: scale.x, sy: scale.y) }
        let size = page.scaleFor(
            contentW: max(0, rect.width - (inset.left + inset.right) * scale.x),
            contentH: max(0, rect.height - (inset.top + inset.bottom) * scale.y))
        return Self(ox: x, oy: y, sx: size[0], sy: size[1])
    }
}

extension Runtime {
    /// The document owner paints the underlying page. A page contributes
    /// only the boxes of annotations, selection and the browsing caret.
    @inline(never)
    func paintPositionedPage(
        _ page: PositionedText, node: FlatNode, rect: SIMD4<Float>, clip: SIMD4<Float>,
        scale: Vec2, decorationScale: Vec2, px: Float, foreground: Color,
        ranges: [String: Range<Int>], exiting: Bool, glide: Float, observed: Bool = true,
        links: inout [String: [TextLinkBox]],
        recordHit: (TextLink, Int, SIMD4<Float>) -> Void,
        emit: (SIMD4<Float>, Color, Float, Float?, TextRing?, Bool) -> Void
    ) -> [Float]? {
        let el = node.el
        let inset = textInsets(node)
        let tf = PositionedTransform.pageBox(page, inset: inset,
            rect: .fromXYWH(rect.x, rect.y, rect.z, rect.w), scale: Vec2(scale.x * px, scale.y * px))
        guard tf.sx > 1e-6, tf.sy > 1e-6 else { return nil }
        let unit = px * decorationScale.x
        func visible(_ r: SIMD4<Float>) -> Bool {
            r.z > 0 && r.w > 0 && r.x < clip.x + clip.z && r.x + r.z > clip.x
                && r.y < clip.y + clip.w && r.y + r.w > clip.y
        }
        func paint(_ range: Range<Int>, _ color: Color, radius: Float, pad: Float = 0, selection: Bool = false) {
            guard color.a > 0, !range.isEmpty else { return }
            page.forEachRangeBox(range) { box in
                var r = tf.pixelRect(box)
                if pad > 0 { r += SIMD4(-pad, -pad, 2 * pad, 2 * pad) }
                if visible(r) { emit(r, color, radius, nil, nil, selection) }
            }
        }
        for h in el.textHighlights ?? [] {
            if h.isCaret, !el.isSecure, !el.inheritsSecureText, h.bg.a > 0,
               let box = page.caret(at: h.byteRange.lowerBound) {
                let line = tf.rectXYWH(box)
                let bar = DrawnCaret(line: SIMD4(line[0] / px, line[1] / px, 0, line[3] / px),
                    originX: tf.ox / px, scale: decorationScale, pixelScale: px, style: h.barStyle, glide: glide)
                if visible(bar.rect) { emit(bar.rect, h.bg, bar.radius, nil, nil, false) }
            } else {
                paint(h.byteRange, h.bg, radius: h.radius * unit, pad: h.pad * unit)
            }
        }
        guard !exiting, !el.isSecure, el.handlers.editLens == nil else { return nil }
        if hasActiveTextLinks(el) {
            recordPositionedLinks(page, node: node, inset: inset, transform: tf, clip: clip, px: px,
                                  links: &links, recordHit: recordHit)
            let hovered = hoveredPath == node.path && hoveredLink?.path == node.path ? hoveredLink?.linkIndex : nil
            let pressed = activeLinkPress(on: node.path)
            let focused = focusedPath == node.path && focusVisible ? (focusedLinkIndex ?? 0) : nil
            for (k, link) in el.textLinks.enumerated() where !node.effectiveInert &&
                    (k == hovered || k == pressed || k == focused) {
                let fx = link.effectivePaint(hovered: k == hovered, pressed: k == pressed, focused: k == focused)
                let underline = fx.underline == true || (k == focused && k != hovered && k != pressed && fx.isEmpty)
                let ink = fx.underlineColor ?? fx.color ?? foreground
                let fill = fx.background ?? .transparent
                let outline = fx.ring.flatMap { ring in
                    ring.width > 0 && ring.color.a > 0 ? TextRing(color: ring.color, width: ring.width * unit) : nil
                }
                let background = fill.a > 0 || outline != nil
                guard background || (underline && ink.a > 0) else { continue }
                let range = link.byteRange.clamped(to: 0..<page.len)
                guard !range.isEmpty else { continue }
                var pad: Float = 2
                if let spans = el.richSpans {
                    var offset = 0
                    for span in spans {
                        let end = offset + span.text.utf8.count
                        if span.background != nil, offset < range.upperBound, end > range.lowerBound {
                            pad = span.pad.isFinite ? max(0, span.pad) : 0
                            break
                        }
                        offset = end
                    }
                }
                pad *= unit
                page.forEachRangeBox(range) { box in
                    let rect = tf.pixelRect(box)
                    guard rect.z > 0, rect.w > 0 else { return }
                    if background {
                        let bg = rect + SIMD4(-pad, 0, pad * 2, 0)
                        if visible(bg) { emit(bg, fill, 4 * unit, nil, outline, false) }
                    }
                    if underline && ink.a > 0 {
                        let height = min(max(1, unit), rect.w)
                        let rule = SIMD4(rect.x, rect.y + rect.w - height, rect.z, height)
                        if visible(rule) { emit(rule, ink, 0, nil, nil, false) }
                    }
                }
            }
        }
        let style = resolvedSelectionStyle(for: node)
        let fallback = el.selectionColor ?? systemAccent().selection(dark: systemDark)
        if let marks = selectionState.marks(at: node.path) {
            for mark in marks where mark.matches(page.text) {
                mark.forEachPaintRange { paint($0, style?.pick(active: true).highlight ?? fallback, radius: 0, selection: true) }
            }
        }
        guard el.isSelectable, !node.effectiveInert else { return nil }
        if let range = ranges[node.path], !range.isEmpty {
            paint(range, style?.pick(active: caretWindowFocused).highlight ?? fallback, radius: 2 * unit, selection: true)
        }
        guard browseFocusPath == node.path, let position = caretBrowsePosition, position.path == node.path,
              let box = page.caret(at: position.byteOffset) else { return nil }
        let bar = tf.rectXYWH(box)
        let caret = el._cold?.caretStyle ?? .default
        let drawn = DrawnCaret(line: SIMD4(bar[0] / px, bar[1] / px, 0, max(1, bar[3]) / px),
                               originX: tf.ox / px, scale: decorationScale, pixelScale: px,
                               style: caret, glide: glide)
        if ranges.isEmpty, !position.hasSelection, caretWindowFocused, visible(drawn.rect) {
            let target = CaretFingerprint.forBrowse(node: node.nodeId, byte: position.byteOffset,
                                                    affinity: position.affinity)
            let alpha = observed ? caretBlinkAlpha(target: target, allowBlink: el.caretBlinkEnabled, pulse: caret.pulse) : 1
            if alpha > 0 { emit(drawn.rect, el.fieldCaretColor(foreground: foreground), drawn.radius, alpha, nil, false) }
        }
        return drawn.points(px)
    }
}
