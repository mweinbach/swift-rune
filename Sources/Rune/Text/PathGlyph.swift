import Foundation
import RuneMotion
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#endif

/// A mask or color quad with its pen relative to a shaped cluster's horizontal
/// midpoint. Distances and the quad's rectangle are in raster pixels.
public struct PathGlyph: Sendable {
    public var quad: PositionedGlyph
    public var clusterMid: Float
    public var penOffset: Vec2

    public init(quad: PositionedGlyph, clusterMid: Float, penOffset: Vec2) {
        self.quad = quad
        self.clusterMid = clusterMid
        self.penOffset = penOffset
    }
}

private struct PathAtom {
    var left: Float
    var right: Float
    var midpoint: Float { left + (right - left) * 0.5 }

    init(_ x0: Float, _ x1: Float) {
        left = min(x0, x1)
        right = max(x0, x1)
    }

    mutating func include(_ other: Self) {
        left = min(left, other.left)
        right = max(right, other.right)
    }
}

/// Build atoms in visual coordinates. Consecutive continuation cells can
/// precede their owning glyph in an RTL run, so join on the owner's byte.
private struct PathLine {
    var originX: Float = 0
    var atoms: [Int: PathAtom] = [:]
    var owner: [Int: Int] = [:]
    var nativeGlyphs: [PositionedGlyph]?

    mutating func include(byte: Int, cluster: Int, _ a: Float, _ b: Float) {
        guard a.isFinite && b.isFinite else { return }
        let range = PathAtom(a, b)
        if let i = atoms.index(forKey: cluster) {
            atoms.values[i].include(range)
        } else {
            atoms[cluster] = range
        }
        if byte != cluster { owner[byte] = cluster }
    }

    init(_ shape: ShapedText, scale: Float, atlas: GlyphAtlas) {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if let line = shape.lineStrings.first, let ctLine = line.ctLine {
            originX = line.originX * scale
            var bytes: [Int] = []
            var offset = line.utf8Start
            for scalar in line.text.unicodeScalars {
                bytes.append(offset)
                if scalar.value > 0xffff { bytes.append(offset) }
                offset += scalar.utf8.count
            }
            bytes.append(offset)
            for run in CTLineGetGlyphRuns(ctLine) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                let all = CFRange(location: 0, length: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                var advances = [CGSize](repeating: .zero, count: count)
                var indices = [CFIndex](repeating: 0, count: count)
                CTRunGetPositions(run, all, &positions)
                CTRunGetAdvances(run, all, &advances)
                CTRunGetStringIndices(run, all, &indices)
                for i in 0..<count {
                    let authored = shape.markerMap.authU16(forShapedU16: indices[i])
                    guard bytes.indices.contains(authored) else { continue }
                    let start = Float(positions[i].x)
                    include(byte: bytes[authored], cluster: bytes[authored], start, start + Float(advances[i].width))
                }
            }
            return
        }
        #endif
        guard let line = shape.portableLines.first else { return }
        originX = line.originX * scale
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        let retained = shape.desktopRestingText?.pathLine
        if let native = retained?.native ?? shape.desktopParagraph?.fragments.first ?? nil {
            for cell in native.cells.values {
                include(byte: cell.byte, cluster: native.clusterByte(for: cell), cell.left * scale, cell.right * scale)
            }
            #if os(Linux)
            // Pango can return one complete mask for a ligature. The
            // separately clipped editing cells must turn as a single atom.
            if !owner.isEmpty, let retained {
                nativeGlyphs = native.ownedGlyphs(originX: retained.originX, baselineY: retained.baselineY,
                    atlas: atlas, cache: true, glide: .zero, restingXPx: nil, rasterWindow: nil)
            }
            #endif
            return
        }
        #endif
        if let cells = shape.portableBidiCells[0] {
            for cell in cells where !cell.range.isEmpty {
                let byte = cell.range.lowerBound
                include(byte: byte, cluster: byte, cell.left * scale, (cell.left + cell.width) * scale)
            }
        } else {
            var start = 0
            for character in line.text {
                let end = start + character.utf8.count
                guard end < line.charOffsets.count else { break }
                let byte = start + line.utf8Start
                include(byte: byte, cluster: byte, line.charOffsets[start] * scale, line.charOffsets[end] * scale)
                start = end
            }
        }
    }
}

extension TextSystem {
    /// Projects the first shaped line. Each glyph in a ligature or a mark
    /// cluster gets the same midpoint so all parts take the same tangent.
    @discardableResult
    public func pathGlyphsForLayout(_ layout: ShapedText, _ scale: Float, _ output: inout [PathGlyph]) -> Float {
        output.removeAll(keepingCapacity: true)
        guard layout.lineCount > 0, scale.isFinite, scale > 0 else { return 0 }
        let line = PathLine(layout, scale: scale, atlas: glyphAtlas)
        let baseline = layout.lineBaselinesPx.first ?? 0
        let glyphs: ArraySlice<PositionedGlyph>
        if let owned = line.nativeGlyphs {
            glyphs = owned[...]
        } else if let range = layout.lineGlyphRanges.first, range.upperBound <= layout.glyphs.count {
            glyphs = layout.glyphs[range]
        } else {
            glyphs = layout.glyphs[...]
        }
        output.reserveCapacity(glyphs.count)
        for var glyph in glyphs {
            let cluster = line.owner[glyph.utf8Offset] ?? glyph.utf8Offset
            let r = glyph.rect * scale
            let x = r.x - line.originX
            let atom = line.atoms[cluster] ?? PathAtom(x, x + r.z)
            glyph.rect = SIMD4(x - atom.left, r.y - baseline, r.z, r.w)
            glyph.utf8Offset = cluster
            output.append(PathGlyph(quad: glyph, clusterMid: atom.midpoint,
                                    penOffset: Vec2(atom.left - atom.midpoint, 0)))
        }
        return layout.lineAdvancesPx.first?.widthPx ?? layout.size.x * scale
    }
}

/// Geometry shared by the native and reference renderers.
struct TextPathPaint {
    struct Draw {
        var glyph: PositionedGlyph
        let rect: SIMD4<Float>
        let angle: Float
    }
    var draws: [Draw] = []
    var size: Vec2 = .zero
    let smoothing: FontSmoothing

    init(system: TextSystem, spec: TextPath, source: ElResolvedText, compact: TextSpanInkMap?,
         ink: Color, origin: Vec2, bounds: Vec2, pixelsPerPoint: Float, raster: Float, clip: SIMD4<Float>) {
        // Select a one-channel raster locally, leaving the renderer and the
        // next ordinary label's requested LCD layout completely untouched.
        let requested = source.style.fontSmoothing == .systemDefault ? system.smoothing : source.style.fontSmoothing
        switch requested {
        case .windfoilRgb: smoothing = .windfoilChromium
        case .clearType: smoothing = .directWrite
        default: smoothing = requested
        }
        guard raster.isFinite, raster > 0, pixelsPerPoint.isFinite, pixelsPerPoint > 0 else { return }
        let pathScale: Vec2
        if let vb = spec.viewBoxSize {
            guard bounds.x > 0, bounds.y > 0 else { return }
            pathScale = Vec2(bounds.x / vb.x, bounds.y / vb.y)
        } else {
            pathScale = Vec2(pixelsPerPoint, pixelsPerPoint)
        }
        let sampler = spec.path.transformedSampler(origin: origin, scale: pathScale)
        guard sampler.length > 0 else { return }

        var label = source
        label.style.fontSmoothing = smoothing
        label.style.wrap = .noWrap
        label.style.maxLines = 0
        label.style.align = .leading
        label.truncateFade = false
        label.advanceRun = nil
        let inks = compact ?? TextSpanInkMap(source.spans)
        var pieces: [PathGlyph] = []
        let (advance, measured) = GlyphAtlas.withBaseInk(ink, mode: smoothing, system: system) {
            let shape = label.shape(using: system, maxWidth: nil, pixelScale: raster, emitGlyphs: true)
            return (system.pathGlyphsForLayout(shape, raster, &pieces), shape.size)
        }
        size = measured
        let zoom = pixelsPerPoint / raster
        let start = spec.resolveStartPx(sampler.length, advance * zoom, pixelsPerPoint)
        let rise = spec.baseline * pixelsPerPoint
        draws.reserveCapacity(pieces.count)
        for item in pieces {
            guard let sample = sampler.sampleAt(start + item.clusterMid * zoom) else { continue }
            var glyph = item.quad
            let rect = glyph.rect * zoom
            guard rect.z.isFinite && rect.w.isFinite && rect.z > 0 && rect.w > 0 else { continue }
            let x = item.penOffset.x * zoom + rect.x + 0.5 * rect.z
            let y = item.penOffset.y * zoom + rect.y + 0.5 * rect.w + rise
            let c = sample.tangent.x, s = sample.tangent.y
            let cx = sample.point.x + c * x - s * y, cy = sample.point.y + s * x + c * y
            guard cx.isFinite && cy.isFinite else { continue }
            let dx = (rect.z * abs(c) + rect.w * abs(s)) / 2, dy = (rect.z * abs(s) + rect.w * abs(c)) / 2
            guard cx + dx >= clip.x && cy + dy >= clip.y && cx - dx <= clip.z && cy - dy <= clip.w else { continue }
            let angle: Float = abs(sample.angle) >= 1e-6 ? sample.angle : 0
            glyph.color = inks.color(at: glyph.utf8Offset) ?? glyph.color
            draws.append(Draw(glyph: glyph, rect: SIMD4(cx - 0.5 * rect.z, cy - 0.5 * rect.w, rect.z, rect.w), angle: angle))
        }
    }
}
