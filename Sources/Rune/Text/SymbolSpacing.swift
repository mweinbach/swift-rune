// Adjacent symbol clearance and stacked diacritics from
// rune-text/src/layout/symbol_spacing.rs.
enum SymbolSpacing {
    static func guarded(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x20E3, 0x2190...0x23FF, 0x2600...0x27FF, 0x2900...0x2AFF: true
        default: false
        }
    }

    static func needed(_ text: String) -> Bool {
        text.utf8.contains(0xe2) && text.unicodeScalars.contains(where: guarded)
    }

    static func extra(leftEnd: Float, rightStart: Float, smallerFont: Float) -> Float {
        let overlap = leftEnd + max(1, 0.08 * smallerFont) - rightStart
        return overlap.isFinite && overlap > 0.25 ? overlap : 0
    }

    /// Coordinates increase downwards from the run's baseline. A base
    /// glyph resets the occupied extent. Above and below marks expand
    /// the respective edge without displacing overlay marks.
    struct Marks {
        private var top: Float = 0
        private var bottom: Float = 0
        private var active: Bool = false

        mutating func offset(top: Float, bottom: Float, fontPx: Float, advance: Float) -> Float {
            guard top.isFinite, bottom.isFinite, top < bottom, fontPx > 0 else {
                if advance > 0 { active = false }
                return 0
            }
            if advance > 0 {
                self.top = top
                self.bottom = bottom
                active = true
                return 0
            }
            if !active { return 0 }
            let gap = max(1, 0.06 * fontPx)
            let above = -0.48 * fontPx, below = -0.02 * fontPx
            var dy: Float = 0
            if bottom <= above {
                if bottom + gap > self.top && top < self.bottom && self.top < above {
                    dy = self.top - gap - bottom
                }
                self.top = min(self.top, top + dy)
            } else if top >= below {
                if top - gap < self.bottom && bottom > self.top && self.bottom > below {
                    dy = self.bottom + gap - top
                }
                self.bottom = max(self.bottom, bottom + dy)
            }
            return dy
        }
    }
}
