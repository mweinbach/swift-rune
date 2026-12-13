import RuneMotion

extension IOSTextInputBridge {
    /// The selection rectangle for one directional run. UIKit needs the run's
    /// writing direction when drawing selection handles in bidirectional text.
    internal struct SelectionRect: Equatable {
        var rect: MotionRect
        var rtl: Bool
        var containsStart = false
        var containsEnd = false
    }

    internal struct Geometry {
        var lines: [FieldLine]
        var length: Int
        var focus: Int

        func caret(_ raw: Int, fallback: MotionRect) -> MotionRect {
            let target = max(0, min(length, raw))
            let h = fallback.height.isFinite && fallback.height > 0 ? fallback.height : 18
            func caret(on line: FieldLine, x: Float) -> MotionRect {
                .fromXYWH(x, line.rect.y, 2, line.rect.height.isFinite && line.rect.height > 0 ? line.rect.height : h)
            }
            for line in lines {
                if line.range.isEmpty && target == line.range.lowerBound {
                    return caret(on: line, x: line.leadingX)
                }
                if line.range.contains(target) {
                    let cell = line.cells.first { target < $0.range.upperBound }
                    return caret(on: line, x: cell.map { line.rtl ? $0.right : $0.left } ?? line.trailingX)
                }
            }
            if let last = lines.last(where: { $0.range.upperBound == target }) {
                return caret(on: last, x: last.trailingX)
            }
            if let first = lines.first, target < first.range.lowerBound {
                return caret(on: first, x: first.leadingX)
            }
            if let last = lines.last { return caret(on: last, x: last.trailingX) }
            return .fromXYWH(fallback.x.isFinite ? fallback.x : 0, fallback.y.isFinite ? fallback.y : 0,
                             fallback.width.isFinite && fallback.width > 0 ? fallback.width : 2, h)
        }

        func selection(_ range: Range<Int>) -> [SelectionRect] {
            guard !range.isEmpty else { return [] }
            var results = [SelectionRect]()
            for line in lines where line.range.overlaps(range) {
                var left = Float.infinity
                var right = -Float.infinity
                for cell in line.cells where cell.range.overlaps(range) {
                    left = min(left, cell.left)
                    right = max(right, cell.right)
                }
                guard left.isFinite else { continue }
                let height = line.rect.height.isFinite && line.rect.height > 0 ? line.rect.height : 18
                let rect = MotionRect.fromXYWH(left, line.rect.y, right > left ? right - left : 4, height)
                results.append(SelectionRect(rect: rect, rtl: line.rtl))
            }
            if !results.isEmpty {
                results[0].containsStart = true
                results[results.count - 1].containsEnd = true
            }
            return results
        }

        /// Select the closest row vertically, breaking ties by the distance
        /// to each directional run horizontally. A newline has no ink.
        func closest(to point: Vec2, within range: Range<Int>? = nil) -> Int {
            func clamp(_ value: Int) -> Int {
                let clipped = range.map { max($0.lowerBound, min($0.upperBound, value)) } ?? value
                return max(0, min(length, clipped))
            }
            guard point.x.isFinite, point.y.isFinite else { return clamp(focus) }
            var best: FieldLine?
            var dx = Float.infinity
            var dy = Float.infinity
            for line in lines {
                let r = line.rect
                let y = max(0, max(r.top - point.y, point.y - r.top - max(1, r.height)))
                let x = max(0, max(r.left - point.x, point.x - r.right))
                if y < dy - 1e-4 || (abs(y - dy) <= 1e-4 && x < dx) {
                    dy = y
                    dx = x
                    best = line
                }
            }
            guard let best else { return clamp(focus) }
            var distance = Float.infinity
            var offset = best.range.lowerBound
            for cell in best.cells where !cell.lineBreak {
                let d = max(0, max(cell.left - point.x, point.x - cell.right))
                if d < distance {
                    distance = d
                    let mid = cell.left + (cell.right - cell.left) / 2
                    let leading = best.rtl ? point.x > mid : point.x < mid
                    offset = leading ? cell.range.lowerBound : cell.range.upperBound
                }
            }
            return clamp(offset)
        }

        func character(at point: Vec2) -> Range<Int>? {
            guard point.x.isFinite, point.y.isFinite else { return nil }
            for line in lines where point.y >= line.rect.top && point.y <= line.rect.top + max(1, line.rect.height) {
                if let hit = line.cells.first(where: { !$0.lineBreak && point.x >= $0.left && point.x <= $0.right }) {
                    return hit.range
                }
            }
            return nil
        }
    }

    internal static func geometry<State>(in runtime: Runtime<State>) -> Geometry {
        guard let snapshot = snapshot(of: runtime), !snapshot.isSecure else {
            return Geometry(lines: [], length: 0, focus: 0)
        }
        return Geometry(lines: runtime.focusedFieldLines() ?? [], length: snapshot.utf16Length,
                        focus: snapshot.selectedUTF16.upperBound)
    }

    /// Window-point caret box at a UTF-16 insertion position. A position
    /// inside a surrogate pair resolves to the start of its grapheme.
    public static func caretRect<State>(
        in runtime: Runtime<State>, atUTF16Offset offset: Int
    ) -> MotionRect {
        let fallback = runtime.focusedCaretRect() ?? .fromXYWH(0, 0, 2, 18)
        return geometry(in: runtime).caret(offset, fallback: fallback)
    }

    /// The box used to place the input candidate list or editing menu.
    public static func firstRect<State>(
        in runtime: Runtime<State>, forUTF16Range range: Range<Int>
    ) -> MotionRect {
        let layout = geometry(in: runtime)
        if let rect = layout.selection(range).first?.rect { return rect }
        let fallback = runtime.focusedCaretRect() ?? .fromXYWH(0, 0, 2, 18)
        return layout.caret(range.lowerBound, fallback: fallback)
    }

    /// Window-point selection boxes, one per visual run. For a collapsed
    /// selection this Swift convenience returns the current caret box.
    public static func selectionRects<State>(
        in runtime: Runtime<State>, forUTF16Range range: Range<Int>
    ) -> [MotionRect] {
        let layout = geometry(in: runtime)
        let result = layout.selection(range)
        if !result.isEmpty { return result.map(\.rect) }
        let fallback = runtime.focusedCaretRect() ?? .fromXYWH(0, 0, 2, 18)
        return [layout.caret(range.lowerBound, fallback: fallback)]
    }

    /// Closest insertion point in the focused editor's UTF-16 document.
    public static func closestUTF16Offset<State>(
        in runtime: Runtime<State>, to point: Vec2
    ) -> Int {
        geometry(in: runtime).closest(to: point)
    }

    /// The complete grapheme under a point, excluding newlines and blank space
    /// beyond the run. Unlike an insertion point the result may span many units.
    public static func characterRange<State>(
        in runtime: Runtime<State>, at point: Vec2
    ) -> Range<Int>? {
        geometry(in: runtime).character(at: point)
    }
}
