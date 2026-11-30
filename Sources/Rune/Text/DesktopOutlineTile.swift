import Foundation

/// Shaped glyphs share one shelf placement, but each cell reports the exact
/// covered rows of its own column slice (including marks and overhangs).
final class DesktopOutlineTile: @unchecked Sendable {
    struct Component: Sendable {
        let rect: SIMD4<Int>
        let fill: OutlineFillParams
    }

    let generation: UInt64
    let components: [Component]
    /// Subpixel packing factor along X (`3` for packed horizontal LCD tiles, `1` otherwise).
    let horizontalScale: Int
    /// Subpixel packing factor along Y (`3` for packed vertical LCD tiles, `1` otherwise).
    let verticalScale: Int
    private let lock = NSLock()
    private var rowBounds: [Range<Int>: Range<Int>] = [:]

    /// Whether any component requests LCD subpixel coverage (`2`, `3`, or `5...9`).
    var hasLCD: Bool {
        components.contains { Self.isLCDCoverage($0.fill.coverage) }
    }

    static func isLCDCoverage(_ coverage: UInt32) -> Bool {
        coverage == 2 || coverage == 3 || (coverage >= 5 && coverage <= 9)
    }

    static func isHorizontalLCDCoverage(_ coverage: UInt32) -> Bool {
        coverage == 3 || coverage == 5 || coverage == 6
    }

    static func isVerticalLCDCoverage(_ coverage: UInt32) -> Bool {
        coverage == 7 || coverage == 8 || coverage == 9
    }

    init?(group: TextOutlineGroup, width: Int, height: Int) {
        generation = group.generation
        horizontalScale = 1
        verticalScale = 1
        components = group.glyphs.compactMap { glyph in
            let b = glyph.rect
            let x = max(0, Int(floorf(b.x))), y = max(0, Int(floorf(b.y)))
            let right = min(width, Int(ceilf(b.x + b.z))), bottom = min(height, Int(ceilf(b.y + b.w)))
            guard right > x && bottom > y else { return nil }
            let g = glyph.outline
            let fill = OutlineFillParams(record: g.record, hint: g.hint, scale: g.scale, radius: g.radius,
                pen: g.pen - SIMD2(Float(x), Float(y)), coverage: g.coverage)
            return Component(rect: SIMD4(x, y, right - x, bottom - y), fill: fill)
        }
        if components.isEmpty { return nil }
    }

    /// Builds a 3×-packed LCD tile (`3*logicalWidth × logicalHeight` for horizontal modes `3, 5, 6`,
    /// or `logicalWidth × 3*logicalHeight` for vertical modes `7, 8, 9`) from a logical-space group.
    /// Automatically expands each component's logical crop by the FIR padding (`+1 px` on the
    /// subpixel axis for 5-tap FIR modes `5, 6, 8, 9`) clamped to `[0, logicalWidth] × [0, logicalHeight]`.
    init?(group: TextOutlineGroup, logicalWidth: Int, logicalHeight: Int, lcdCoverage: UInt32) {
        let horiz = Self.isHorizontalLCDCoverage(lcdCoverage)
        let vert = Self.isVerticalLCDCoverage(lcdCoverage)
        guard horiz || vert, logicalWidth > 0, logicalHeight > 0 else { return nil }
        let sx = horiz ? 3 : 1
        let sy = vert ? 3 : 1
        let pad = GlyphOutline.firPadding(forCoverage: lcdCoverage)
        let padX = Int(pad.padX)
        let padY = Int(pad.padY)
        let packedWidth = logicalWidth * sx
        let packedHeight = logicalHeight * sy
        generation = group.generation
        horizontalScale = sx
        verticalScale = sy
        components = group.glyphs.compactMap { glyph in
            let b = glyph.rect
            let lx0 = max(0, Int(floorf(b.x)) - padX)
            let ly0 = max(0, Int(floorf(b.y)) - padY)
            let lx1 = min(logicalWidth, Int(ceilf(b.x + b.z)) + padX)
            let ly1 = min(logicalHeight, Int(ceilf(b.y + b.w)) + padY)
            let x = lx0 * sx
            let y = ly0 * sy
            let right = min(packedWidth, lx1 * sx)
            let bottom = min(packedHeight, ly1 * sy)
            guard right > x && bottom > y else { return nil }
            let g = glyph.outline
            let packedPen = SIMD2(g.pen.x * Float(sx) - Float(x), g.pen.y * Float(sy) - Float(y))
            let fill = OutlineFillParams(record: g.record, hint: g.hint, scale: g.scale, radius: g.radius,
                pen: packedPen, coverage: lcdCoverage)
            return Component(rect: SIMD4(x, y, right - x, bottom - y), fill: fill)
        }
        if components.isEmpty { return nil }
    }

    func coveredRows(columns: Range<Int>, store: OutlineStore) -> Range<Int>? {
        guard !columns.isEmpty, generation == store.generation else { return nil }
        let sx = horizontalScale
        let sy = verticalScale
        let rows = lock.withLock {
            if let cached = rowBounds[columns] { return cached }
            let texCols = (columns.lowerBound * sx)..<(columns.upperBound * sx)
            let candidates = components.filter { part in
                part.rect.x < texCols.upperBound && part.rect.x + part.rect.z > texCols.lowerBound
            }
            let top = candidates.map(\.rect.y).min() ?? 0
            let bottom = candidates.map { $0.rect.y + $0.rect.w }.max() ?? top
            func containsInk(_ y: Int) -> Bool {
                candidates.contains { part in
                    let b = part.rect
                    guard y >= b.y && y < b.y + b.w else { return false }
                    let slice = max(0, texCols.lowerBound - b.x)..<min(b.z, texCols.upperBound - b.x)
                    return OutlineMaskFiller.hasInk(store: store, fill: part.fill, columns: slice, row: y - b.y)
                }
            }
            var covered = 0..<0
            if let first = (top..<bottom).first(where: containsInk) {
                let last = ((first + 1)..<bottom).last(where: containsInk) ?? first
                covered = (first / sy)..<((last / sy) + 1)
            }
            rowBounds[columns] = covered
            return covered
        }
        return rows.isEmpty ? nil : rows
    }

}
