import Foundation
import RuneMotion

typealias RoundedClipMask = (rect: SIMD4<Float>, radii: SIMD4<Float>)

/// Corner measurements are in physical pixels, using the exact values that
/// survive the render ABI. Order is top left, top right, bottom right, bottom left.
enum RoundedClipGeometry {
    @inline(__always)
    static func deltas(_ rect: SIMD4<Float>, _ mask: SIMD4<Float>, _ k: Int) -> (Float, Float) {
        (k == 0 || k == 3 ? rect.x - mask.x : mask.z - rect.z,
         k < 2 ? rect.y - mask.y : mask.w - rect.w)
    }

    /// Include a half pixel antialiasing fringe on both sides. A circular arc
    /// of the continuous corner's extent encloses the entire trimmed corner.
    private static func pointClear(_ dx: Float, _ dy: Float, _ radius: Float) -> Bool {
        guard dx.isFinite, dy.isFinite, dx >= 0, dy >= 0 else { return false }
        let e = cornerExtent(radius)
        if e <= 0 || dx >= e || dy >= e { return true }
        return hypotf(max(0, e - dx + 0.5), max(0, e - dy + 0.5)) <= e - 0.5
    }

    private static func arcClear(_ dx: Float, _ dy: Float, _ outer: Float, _ inner: Float) -> Bool {
        if pointClear(dx, dy, outer) { return true }
        guard inner > 0, dx >= 1, dy >= 1 else { return false }
        let extent = cornerExtent(outer)
        guard extent >= 1 else { return false }
        let r = min(inner, extent - 1)
        return hypotf(max(0, extent - dx - r), max(0, extent - dy - r)) + r + 0.5 <= extent - 0.5
    }

    static func fitsCut(_ cut: SIMD4<Float>, _ src: SIMD4<Float>, _ radius: Float) -> Bool {
        let w = (cut.z - cut.x) * 0.5, h = (cut.w - cut.y) * 0.5
        guard abs(radius) <= w, abs(radius) <= h else { return false }
        let e = cornerExtent(radius)
        return (e <= w || (cut.x == src.x && cut.z == src.z)) &&
               (e <= h || (cut.y == src.y && cut.w == src.w))
    }

    private static func exact(_ rect: SIMD4<Float>, _ radii: SIMD4<Float>) -> Bool {
        !(radii.min() < 0 && radii.max() > 0) &&
            unpackClipRadii(packClipRadii(clip: rect, radii: radii)) == radii
    }

    /// Return true only when the rounded mask becomes a simple rectangle.
    /// The surviving arcs must retain their original centers and quantization.
    @discardableResult
    static func trim(_ mask: inout RoundedClipMask?, clip: inout SIMD4<Float>, narrow: Bool) -> Bool {
        guard let (rect, radii) = mask else { return false }
        let cut = intersectClipRects(clip, rect)
        guard cut.z > cut.x, cut.w > cut.y, radii != .zero else {
            clip = cut
            mask = nil
            return true
        }
        if cut == rect { return false }
        let q = unpackClipRadii(packClipRadii(clip: rect, radii: radii))
        var next = SIMD4<Float>.zero
        for k in 0..<4 {
            let (dx, dy) = deltas(cut, rect, k)
            if pointClear(dx, dy, q[k]) { continue }
            guard dx == 0, dy == 0, fitsCut(cut, rect, q[k]) else { return false }
            next[k] = q[k]
        }
        if next == .zero {
            clip = cut
            mask = nil
            return true
        }
        for i in 0..<4 where cut[i] != rect[i] && cut[i].rounded(.towardZero) != cut[i] { return false }
        guard exact(cut, next) else { return false }
        mask = (cut, next)
        if narrow { clip = cut }
        return false
    }

    static func contains(_ outer: RoundedClipMask, _ inner: RoundedClipMask) -> Bool {
        let a = outer.rect, b = inner.rect
        if a == b && outer.radii == inner.radii { return true }
        guard b.z > b.x, b.w > b.y, b.x >= a.x, b.y >= a.y, b.z <= a.z, b.w <= a.w else { return false }
        for i in 0..<4 {
            guard a[i].isFinite, b[i].isFinite else { return false }
            if abs(b[i] - a[i]) < 1 && a[i].rounded(.towardZero) != a[i] { return false }
        }
        let oq = unpackClipRadii(packClipRadii(clip: a, radii: outer.radii))
        if oq == .zero { return true }
        let iq = unpackClipRadii(packClipRadii(clip: b, radii: inner.radii))
        for k in 0..<4 {
            let (dx, dy) = deltas(b, a, k)
            if arcClear(dx, dy, oq[k], iq[k]) { continue }
            guard dx == 0, dy == 0, oq[k] == iq[k], fitsCut(b, a, oq[k]) else { return false }
        }
        return true
    }
}

extension Runtime {
    /// A glyph can carry only one rectangle. Narrowing it for overflowing
    /// text would also recenter all four inherited rounded corners. Check
    /// the full ink envelope before discarding that rounded mask.
    func roundedTextNeedsLayer(_ node: FlatNode, singleLine: Bool, flight: Bool,
                               bounds: SIMD4<Float>, exact: SIMD4<Float>, sc: Vec2, scale: Float,
                               clip: SIMD4<Float>, mask: RoundedClipMask) -> Bool {
        let el = node.el
        let live = el.liveText != nil
        guard singleLine || live || el.isTruncateFadeEnabled || el.textStyle.wrap == .ellipsis else { return false }
        if singleLine && (flight || el.textGeometryLines != nil) { return true }
        let text = nodeTextLayouts[node.nodeId]?.box ?? exitingTextLayouts[node.nodeId]?.box
        let inset = textInsets(node)
        let sx = scale * sc.x, sy = scale * sc.y
        let pad = SIMD4(inset.left * sx, inset.top * sy, -inset.right * sx, -inset.bottom * sy)
        let painted = bounds + pad, unsnapped = exact + pad
        let x0 = min(painted.x, unsnapped.x), x1 = max(painted.z, unsnapped.z)
        let y0 = min(painted.y, unsnapped.y), y1 = max(painted.w, unsnapped.w)
        let width = max(0, node.localSize.x - inset.left - inset.right)
        let height = max(0, node.localSize.y - inset.top - inset.bottom)
        var textClip = clip
        var shape = text?.shaped
        if singleLine {
            if painted.x <= clip.x && painted.z >= clip.z { return false }
            textClip.x = max(clip.x, x0)
            textClip.z = min(clip.z, x1)
        } else {
            // Explicitly sized leaves can skip layout measurement. Live
            // bindings may also have changed since the last measurement.
            let content = el.liveText?.get() ?? el.plainText
            if shape == nil || (live && text?.authText != content) {
                let resolved = ElDisplayResolver.resolveText(el: el, rawText: content, isSecure: el.isSecure)
                shape = resolved.shape(using: textSystem, maxWidth: resolved.style.layoutWrapWidth(width, scale: scale),
                                       pixelScale: scale, emitGlyphs: false)
            }
            let outdent = el.textStyle.hasOutdent
            let w = outdent ? shape?.lineExtent(scale: scale).upperBound ?? 0 : shape?.size.x ?? 0
            let drawn = max(painted.z - painted.x, unsnapped.z - unsnapped.x)
            let narrow = (width <= 0 && w > 0) ||
                (w * scale > width * scale + 0.5 && w * sx > drawn + 0.5 * sc.x)
            if narrow {
                let rtl = shape?.primaryIsRTL == true
                textClip.x = max(clip.x, outdent && !rtl ? min(bounds.x, exact.x) : x0)
                textClip.z = min(clip.z, outdent && rtl ? max(bounds.z, exact.z) : x1)
            }
            let h = shape?.size.y ?? 0
            let drawnHeight = max(painted.w - painted.y, unsnapped.w - unsnapped.y)
            if (height <= 0 && h > 0) || (live && (shape?.lineCount ?? 0) > 1 &&
                h * scale > height * scale + 0.5 && h * sy > drawnHeight + 0.5 * sc.y) {
                textClip.y = max(clip.y, y0)
                textClip.w = min(clip.w, y1)
            }
        }
        if textClip == clip || textClip.x >= textClip.z || textClip.y >= textClip.w { return false }
        let font = el.textStyle
        let spanSize = el.richSpans?.reduce(font.size) { max($0, $1.size ?? 0) } ?? font.size
        let placeholderSize = singleLine ? (el.placeholderFont?.size ?? 0) : 0
        let em = max(spanSize, placeholderSize)
        let bleed = max(2, 0.25 * em * sy) + el.textPaintBleedPt * max(sx, sy)
        var ink = textClip
        let layoutHeight = max(shape?.size.y ?? font.resolvedLineHeight, placeholderSize * 1.5) * sy
        let reach = max(0, layoutHeight - (y1 - y0))
        // Ordinary labels start on the top content edge. A field can
        // vertically center its line and its placeholder independently.
        ink.y = max(textClip.y, y0 - (singleLine ? reach : 0) - bleed)
        ink.w = min(textClip.w, y1 + reach + bleed)
        if !singleLine, !el.isByLine, let shape, shape.custom == nil {
            let extent = shape.lineExtent(scale: scale)
            func origin(_ box: SIMD4<Float>) -> Float {
                box.x + scale * TextBoxGeometry.inlineOffset(
                    align: font.align, wrap: el.isTruncateFadeEnabled ? .noWrap : font.wrap,
                    shaped: shape, innerWidth: (box.z - box.x) / scale, textScale: sc.x, pixelScale: scale)
            }
            let a = origin(painted), b = origin(unsnapped)
            ink.x = max(textClip.x, min(x0, min(a, b) + min(0, extent.lowerBound) * sx) - bleed)
            ink.z = min(textClip.z, max(x1, max(a, b) + max(shape.size.x, extent.upperBound) * sx) + bleed)
        }
        return !insideRounded(ink, mask: mask.rect, radii: mask.radii)
    }
}
