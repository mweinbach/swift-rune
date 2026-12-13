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
    /// Subpixel packing factor along X (`3` for packed horizontal LCD / 2D subpixel tiles, `1` otherwise).
    let horizontalScale: Int
    /// Subpixel packing factor along Y (`3` for packed vertical LCD tiles, `1` otherwise).
    let verticalScale: Int
    /// 2D subpixel geometry parameters for modes `10...12` (`.none` for grayscale and 1D LCD modes).
    let subpixel2D: OutlineSubpixel2D
    private let lock = NSLock()
    private var rowBounds: [Range<Int>: Range<Int>] = [:]

    /// Whether any component requests LCD or 2D subpixel coverage (`2`, `3`, or `5...12`).
    var hasLCD: Bool {
        components.contains { Self.isLCDCoverage($0.fill.coverage) }
    }

    /// Whether any component requests 2D geometry-aware subpixel coverage (`10...12`).
    var has2DSubpixel: Bool {
        components.contains { Self.is2DSubpixelCoverage($0.fill.coverage) }
    }

    static func isLCDCoverage(_ coverage: UInt32) -> Bool {
        coverage == 2 || coverage == 3 || coverage == COVERAGE_LCD_BGR || (coverage >= 5 && coverage <= 12)
    }

    static func isHorizontalLCDCoverage(_ coverage: UInt32) -> Bool {
        coverage == 3 || coverage == COVERAGE_LCD_BGR || coverage == 5 || coverage == 6 || (coverage >= 10 && coverage <= 12)
    }

    static func isVerticalLCDCoverage(_ coverage: UInt32) -> Bool {
        coverage == 7 || coverage == 8 || coverage == 9
    }

    static func is2DSubpixelCoverage(_ coverage: UInt32) -> Bool {
        coverage >= 10 && coverage <= 12
    }

    init?(group: TextOutlineGroup, width: Int, height: Int) {
        generation = group.generation
        horizontalScale = 1
        verticalScale = 1
        subpixel2D = .none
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

    /// Builds a 3×-packed LCD tile (`3*logicalWidth × logicalHeight` for horizontal modes `3, 5, 6`
    /// and 2D subpixel modes `10, 11, 12`, or `logicalWidth × 3*logicalHeight` for vertical modes
    /// `7, 8, 9`) from a logical-space group. Automatically expands each component's logical crop
    /// by `GlyphOutline.firPadding(forCoverage:)` (`+1 px` on the subpixel axis for 5-tap FIR modes
    /// `5, 6, 8, 9` and `+1 px` on both axes for 2D subpixel modes `10, 11, 12`) clamped to
    /// `[0, logicalWidth] × [0, logicalHeight]`.
    init?(
        group: TextOutlineGroup,
        logicalWidth: Int,
        logicalHeight: Int,
        lcdCoverage: UInt32,
        subpixel2D: OutlineSubpixel2D = .none
    ) {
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
        let resolvedSubpixel2D = Self.is2DSubpixelCoverage(lcdCoverage) ? subpixel2D : .none
        generation = group.generation
        horizontalScale = sx
        verticalScale = sy
        self.subpixel2D = resolvedSubpixel2D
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
                pen: packedPen, coverage: lcdCoverage, subpixel2D: resolvedSubpixel2D)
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
            // One local replay per intersecting component, shared by every row
            // probe. A previous GPU upload may already have released its bands.
            let candidates = components.compactMap { part -> (Component, OutlineStore)? in
                guard part.rect.x < texCols.upperBound, part.rect.x + part.rect.z > texCols.lowerBound else { return nil }
                guard store.requiresRebuild(part.fill) else { return (part, store) }
                guard let (local, fill) = store.rebuiltFill(part.fill) else { return nil }
                return (Component(rect: part.rect, fill: fill), local)
            }
            let top = candidates.map { $0.0.rect.y }.min() ?? 0
            let bottom = candidates.map { $0.0.rect.y + $0.0.rect.w }.max() ?? top
            func containsInk(_ y: Int) -> Bool {
                candidates.contains { part, store in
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
