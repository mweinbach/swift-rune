import Foundation

/// The ordering of the three samples does not affect an alpha readback.
/// Accept both stripe orientations, including Swift's 2D panel modes.
struct GlyphMaskReadback {
    let pixels: [UInt8]
    let width: Int
    let height: Int
    let coverage: UInt32

    func copy(into output: inout [UInt8], lcd: Bool, verticalLCD: Bool) -> SIMD2<Int>? {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        let vertical = verticalLCD || DesktopOutlineTile.isVerticalLCDCoverage(coverage)
        let horizontal = !vertical && (lcd || DesktopOutlineTile.isHorizontalLCDCoverage(coverage))
        let w = horizontal ? width / 3 : width, h = vertical ? height / 3 : height
        guard w > 0 && h > 0 else { return nil }
        if !vertical && !horizontal {
            output = pixels
            return SIMD2(w, h)
        }
        guard pixels.count == w * h * 3 else { return nil }
        output.removeAll(keepingCapacity: true)
        output.reserveCapacity(w * h)
        let step = vertical ? width : 1
        for y in 0..<h {
            for x in 0..<w {
                let base = vertical ? 3 * y * width + x : y * width + 3 * x
                let sum = Int(pixels[base]) + Int(pixels[base + step]) + Int(pixels[base + 2 * step])
                output.append(UInt8((sum + 1) / 3))
            }
        }
        return SIMD2(w, h)
    }
}

extension GlyphAtlas {
    /// Copy one resident glyph's coverage into a tightly packed grayscale
    /// mask. Use the text system to recover an outline already sent to a GPU.
    @discardableResult
    public func copyGlyphMask(
        _ glyph: PositionedGlyph, into output: inout [UInt8], lcd: Bool = false, verticalLCD: Bool = false
    ) -> SIMD2<Int>? {
        readback(glyph, recover: false)?.copy(into: &output, lcd: lcd, verticalLCD: verticalLCD)
    }

    @discardableResult
    public func copyGlyphMask(
        _ entry: Entry, into output: inout [UInt8], lcd: Bool = false, verticalLCD: Bool = false
    ) -> SIMD2<Int>? {
        readback(entry, recover: false)?.copy(into: &output, lcd: lcd, verticalLCD: verticalLCD)
    }

    fileprivate func readback(_ entry: Entry, recover: Bool) -> GlyphMaskReadback? {
        readMask(page: Int(entry.page), origin: entry.pixelOrigin, size: entry.pixelSize, recover: recover)
    }

    func readback(_ glyph: PositionedGlyph, recover: Bool) -> GlyphMaskReadback? {
        guard glyph.colorGlyphIndex == nil, glyph.rect.z.isFinite, glyph.rect.w.isFinite,
              glyph.rect.z > 0, glyph.rect.w > 0 else { return nil }
        let size = pagePixelSize
        let uv = glyph.uv * SIMD4(Float(size.x), Float(size.y), Float(size.x), Float(size.y))
        guard let x = Int(exactly: uv.x.rounded()), let y = Int(exactly: uv.y.rounded()),
              let right = Int(exactly: uv.z.rounded()), let bottom = Int(exactly: uv.w.rounded()),
              x >= 0, y >= 0, x < right, y < bottom, right <= size.x, bottom <= size.y else { return nil }
        return readMask(page: Int(glyph.atlasPage), origin: SIMD2(x, y), size: SIMD2(right - x, bottom - y),
                        recover: recover)
    }
}

extension TextSystem {
    /// Returns the mask's physical pixel dimensions. Released GPU outlines
    /// are replayed in a private store without mutating the resident atlas.
    @discardableResult
    public func copyGlyphMask(
        _ glyph: PositionedGlyph, into output: inout [UInt8], lcd: Bool = false, verticalLCD: Bool = false
    ) -> SIMD2<Int>? {
        glyphAtlas.readback(glyph, recover: true)?.copy(into: &output, lcd: lcd, verticalLCD: verticalLCD)
    }

    @discardableResult
    public func copyGlyphMask(
        _ entry: GlyphAtlas.Entry, into output: inout [UInt8], lcd: Bool = false, verticalLCD: Bool = false
    ) -> SIMD2<Int>? {
        glyphAtlas.readback(entry, recover: true)?.copy(into: &output, lcd: lcd, verticalLCD: verticalLCD)
    }
}
