// East Asian cell widths and centered fallback glyphs, from
// rune-text/src/layout/mono_cells.rs.
enum MonoCells {
    static let spanMask: UInt32 = 0x001F_FFFF
    static let shiftMask: UInt32 = 0x7FE0_0000

    /// The packed representation also bounds the displacement of an
    /// unusually narrow or oversized fallback to less than one em.
    static func encodeShift(_ px: Float, fontPx: Float) -> UInt32 {
        guard px.isFinite, fontPx.isFinite, fontPx > 0 else { return 0 }
        let units = ((px / fontPx) * 512).rounded()
        guard units != 0 else { return 0 }
        let field = UInt32(min(511, abs(units))) | (units < 0 ? 512 : 0)
        return field << 21
    }

    static func shiftPx(_ brush: UInt32, fontPx: Float) -> Float {
        let field = (brush & shiftMask) >> 21
        if field == 0 { return 0 }
        return (field & 512 != 0 ? -1 : 1) * Float(field & 511) * (fontPx / 512)
    }

    static func count(_ cluster: Character) -> Int? {
        guard !cluster.isASCII else { return nil }
        let scalars = cluster.unicodeScalars
        guard let first = scalars.first(where: {
            switch $0.value {
            case 0...31, 127...159, 0x200C, 0x200D, 0xFE00...0xFE0F, 0xE0100...0xE01EF:
                return false
            default:
                return !RunTypography.isFormatControl($0)
            }
        }) else { return nil }
        if (0x1F1E6...0x1F1FF).contains(first.value) {
            return scalars.lazy.filter { (0x1F1E6...0x1F1FF).contains($0.value) }.prefix(2).count
        }
        switch category(first) {
        case 1: return scalars.contains("\u{fe0f}") ? 2 : 1
        case 2: return 2
        case 3: return scalars.contains("\u{fe0e}") ? 1 : 2
        case 4: return 1
        case 5: return scalars.contains("\u{fe0f}") ? 2 : nil
        default: return nil
        }
    }

    static func tabColumns(_ cluster: Character) -> Int {
        if cluster.isASCII { return 1 }
        if let width = count(cluster) { return width }
        return cluster.unicodeScalars.allSatisfy {
            $0.properties.generalCategory == .control || RunTypography.isFormatControl($0)
        } ? 0 : 1
    }

    /// Advance includes authored tracking. Only the visible ink is
    /// displaced, leaving both caret edges at exact cell boundaries.
    static func fit(_ cluster: Character, fontPx: Float, cellPx: Float,
                    advancePx: Float, spacingPx: Float, trackingPx: Float)
        -> (advance: Float, shift: Float)? {
        guard cluster != "\u{a0}", let cells = count(cluster),
              advancePx > 0, advancePx.isFinite else { return nil }
        let target = Float(cells) * (cellPx + trackingPx)
        guard target.isFinite, target > 0, abs(target - advancePx) > 0.001 else { return nil }
        let visual = advancePx - spacingPx
        let packed = encodeShift((target - visual) * 0.5, fontPx: fontPx)
        return (target, shiftPx(packed, fontPx: fontPx))
    }
}
