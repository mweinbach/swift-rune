import RuneMotion

/// Device-pixel geometry shared by field painters and caret reporting.
/// Unstyled editors retain Swift's existing full-height insertion bar.
struct DrawnCaret {
    var rect: SIMD4<Float>
    var radius: Float

    init(
        line: SIMD4<Float>, originX: Float, scale: Vec2, pixelScale: Float, style: CaretStyle?,
        customLine: Bool = false, glide: Float = 0
    ) {
        let x = line.x * pixelScale
        let y = line.y * pixelScale
        let exactHeight = line.w * pixelScale
        guard let style else {
            let width = max(2, line.z * pixelScale)
            rect = SIMD4(x, y, width, exactHeight)
            radius = pixelScale
            return
        }
        let horizontal = abs(scale.x)
        let vertical = abs(scale.y)
        let unscaled = abs(horizontal - 1) <= 1e-5
        let width = max(1, unscaled ? (style.width * pixelScale).rounded() : style.width * horizontal * pixelScale)
        let centered = abs(style.width - CaretStyle.defaultWidth) > 1e-6
            ? max(originX * pixelScale, x - width * 0.5) : x
        let left = unscaled ? (centered - glide).rounded() + glide : centered
        // The shaped insertion line uses whole device pixels before the built-in
        // 10% trim. Preserve app-supplied geometry and fractional scale motion.
        let height = !customLine && abs(vertical - 1) <= 1e-5 && exactHeight >= 1
            ? exactHeight.rounded() : exactHeight
        let baseHeight = customLine ? height : height * 0.8
        let extra = min(max(0, baseHeight - 1) * 0.5, style.inset * vertical * pixelScale)
        let h = max(min(baseHeight, 1), baseHeight - extra * 2)
        rect = SIMD4(left, y + (height - h) * 0.5, width, h)
        radius = min(style.radius * pixelScale * horizontal, max(0, min(width, h)) * 0.5)
    }

    func visible(inEdges clip: SIMD4<Float>) -> Bool {
        guard rect.z > 0, rect.w > 0 else { return false }
        return rect.x + rect.z > clip.x && rect.x < clip.z && rect.y + rect.w > clip.y && rect.y < clip.w
    }

    func visible(in clip: SIMD4<Float>) -> Bool {
        visible(inEdges: SIMD4(clip.x, clip.y, clip.x + clip.z, clip.y + clip.w))
    }

    func points(_ scale: Float) -> [Float] {
        [rect.x / scale, rect.y / scale, rect.z / scale, rect.w / scale]
    }
}

extension ElResolvedInput {
    func forEachSelection(_ edit: TextEdit, _ emit: (Range<Int>) -> Void) {
        guard !showingPlaceholder, edit.preedit == nil else { return }
        if edit.hasSelection { emit(selectionRange(for: edit)) }
        if isSecure || edit.secondaryCaretsStorage.isEmpty { return }
        for selection in edit.secondaryCarets() where selection.anchor != selection.focus {
            let a = min(selection.anchor, selection.focus)
            let b = max(selection.anchor, selection.focus)
            let (lo, hi) = edit.displaySelectionRange(a, b)
            if hi > lo { emit(lo..<hi) }
        }
    }
}

extension TextSystem {
    func secondaryCaretRects(
        for edit: TextEdit, in shaped: ShapedText,
        origin: Vec2, scale: Vec2, layoutScale: Float, pixelScale: Float,
        style: CaretStyle?, glide: Float = 0,
        _ emit: (DrawnCaret) -> Void
    ) {
        guard !edit.isSecure, edit.preedit == nil, !edit.secondaryCaretsStorage.isEmpty else { return }
        for extra in edit.secondaryCarets() where extra.anchor == extra.focus {
            let display = edit.displayIndex(forUTF8Offset: extra.focus)
            let raw = caretRect(in: shaped, utf8Offset: display, upstream: extra.affinity == .upstream, pixelScale: layoutScale)
            let line = SIMD4(origin.x + raw.x * scale.x, origin.y + raw.y * scale.y, raw.z * scale.x, raw.w * scale.y)
            emit(DrawnCaret(line: line, originX: origin.x, scale: scale, pixelScale: pixelScale,
                            style: style, glide: glide))
        }
    }
}
