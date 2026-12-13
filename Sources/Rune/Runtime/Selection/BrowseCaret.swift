import RuneMotion

extension Runtime {
    /// Use the same display-byte projection and rounded device-pixel bar for
    /// snapshots, reference frames and renderer submissions.
    func browseCaretPaint(on node: borrowing FlatNode, shaped: borrowing ShapedText,
                          origin: Vec2, scale: Vec2,
                          shapeScale: Float, pixelScale: Float, foreground: Color,
                          observed: Bool = true, glide: Float = 0, clipEdges: SIMD4<Float>? = nil) -> (drawn: DrawnCaret, ink: Color, style: CaretStyle, report: [Float], alpha: Float)? {
        guard browseFocusPath == node.path, let position = caretBrowsePosition, position.path == node.path,
              !node.effectiveInert, node.el.isSelectable, !node.el.isSecure,
              node.el.handlers.editLens == nil else { return nil }
        let display = position.byteOffset
        let byte = shaped.elided?.drawnOffset(forContent: display, end: false) ?? display
        let logical = textSystem.caretRect(in: shaped, utf8Offset: byte, affinity: position.affinity, pixelScale: shapeScale)
        let line = SIMD4(origin.x + logical.x * scale.x, origin.y + logical.y * scale.y,
                         logical.z * scale.x, logical.w * scale.y)
        let style = node.el._cold?.caretStyle ?? .default
        let drawn = DrawnCaret(line: line, originX: origin.x, scale: scale,
                               pixelScale: pixelScale, style: style, glide: glide)
        let x = style.width == CaretStyle.defaultWidth ? line.x : max(origin.x, line.x - style.width * 0.5)
        let report = [x, line.y, style.width, line.w]
        // Inspection still exposes the focus edge of a selected range,
        // including when the bar has blinked off or is outside the clip.
        guard !position.hasSelection, caretWindowFocused,
              clipEdges.map({ drawn.visible(inEdges: $0) }) != false else { return (drawn, .transparent, style, report, 0) }
        let target = CaretFingerprint.forBrowse(node: node.nodeId, byte: position.byteOffset, affinity: position.affinity)
        let alpha = observed ? caretBlinkAlpha(target: target, allowBlink: node.el.caretBlinkEnabled, pulse: style.pulse) : 1
        let ink = node.el.fieldCaretColor(foreground: foreground)
        return (drawn, ink, style, report, alpha)
    }
}
