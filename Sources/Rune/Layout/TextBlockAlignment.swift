import RuneMotion

extension Align {
    /// Oversize blocks start at the leading content edge, preserving the first line.
    @inline(__always) func textOffset(in contentHeight: Float, text height: Float) -> Float {
        guard self != .start, contentHeight.isFinite, height.isFinite else { return 0 }
        return max(0, contentHeight - height) * (self == .center ? 0.5 : 1)
    }
}

extension El {
    /// Match the edges used by Taffy. Decorative borders reserve no content space.
    @inline(__always) func textContentInsets(scale: Float) -> Sides {
        var inset = layout.padding
        let border = layout.borderLayout
            ? TaffyBridge.snappedBorderSides(borderSides ?? .all(borderWidth), pixelScale: scale)
            : layout.border
        if border != .all(0) {
            inset.left += max(0, border.left)
            inset.top += max(0, border.top)
            inset.right += max(0, border.right)
            inset.bottom += max(0, border.bottom)
        }
        return inset
    }
}

extension Runtime {
    /// Shared by drawing, hit testing, selection, and inspection so all paths agree about
    /// the position of a text block within a larger box. The authored padding is unchanged.
    @inline(__always) func textInsets(_ node: borrowing FlatNode) -> Sides {
        let el = node.el
        guard let align = el._cold?.textAlignY, align != .start else { return el.textContentInsets(scale: pixelScale) }
        let box = nodeTextLayouts[node.nodeId]?.box ?? exitingTextLayouts[node.nodeId]?.box
        return Self.textInsets(node, box: box, pixelScale: pixelScale)
    }

    @inline(__always) static func textInsets(_ node: borrowing FlatNode, box: TextLayoutBox?, pixelScale: Float) -> Sides {
        let el = node.el
        var inset = el.textContentInsets(scale: pixelScale)
        guard let align = el._cold?.textAlignY, align != .start else { return inset }
        let textHeight = box?.shaped.size.y ?? el.textStyle.resolvedLineHeight
        let available = node.localSize.y - inset.top - inset.bottom
        inset.top += align.textOffset(in: available, text: textHeight)
        return inset
    }

    func presentedBaseline(_ node: borrowing FlatNode, info: ElementInfo) -> Float? {
        guard !info.secure, !info.exiting, !node.el.isSecure, !node.el.layout.displayNone else { return nil }
        let value: Float
        if let offset = node.firstBaseline {
            value = offset
        } else if let box = nodeTextLayouts[node.nodeId]?.box,
                  let first = box.shaped.lineBaselinesPx.first, box.pixelScale > 0 {
            value = textInsets(node).top + first / box.pixelScale
        } else {
            return nil
        }
        let result = info.rect[1] + value * info.scale
        return result.isFinite ? result : nil
    }
}
