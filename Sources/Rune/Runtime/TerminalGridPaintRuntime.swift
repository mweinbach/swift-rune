import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef
#if canImport(simd)
import simd
#endif

// MARK: - Terminal Grid Painting (`src/runtime/paint/grid.rs`)

/// Limits of all rounding-sensitive y values relative to the row origin.
/// Cached glyph extents also let a narrower clip discard offscreen glyphs.
struct TerminalRowYBounds {
    private var minimum: Float = .infinity
    private var maximum: Float = -.infinity
    private var earliestBottom: Float = .infinity
    private var latestTop: Float = -.infinity

    mutating func include(_ y: Float) {
        minimum = min(minimum, y)
        maximum = max(maximum, y)
    }

    mutating func includeGlyph(top: Float, bottom: Float, origin: Float) {
        earliestBottom = min(earliestBottom, bottom)
        latestTop = max(latestTop, top)
        if bottom < origin { include(top - origin - 1) }
    }

    func allVisible(dy: Float, clip: SIMD4<Float>) -> Bool {
        earliestBottom + dy >= clip.y && latestTop + dy <= clip.y + clip.w
    }

    /// Integer translations preserve the pen phase when both origins are
    /// representable at 1/256 px and rounding never crosses through zero.
    func translation(from oldY: Float, to newY: Float, radial: Bool) -> Float? {
        if oldY.bitPattern == newY.bitPattern { return 0 }
        let dy = newY - oldY
        guard !radial, dy.isFinite, dy != 0, dy == dy.rounded(.towardZero),
              oldY + dy == newY, abs(oldY) < 16_384, abs(newY) < 16_384,
              (oldY * 256).rounded() == oldY * 256,
              (newY * 256).rounded() == newY * 256 else { return nil }
        if minimum <= maximum {
            guard (oldY + minimum >= 0 && newY + minimum >= 0)
                || (oldY + maximum < 0 && newY + maximum < 0) else { return nil }
        }
        return dy
    }
}

private final class TerminalGridDrawnRowBox: TerminalGridDrawnStorage {
    var retainedBytes: Int {
        var size = VisualFootprint()
        size.add(VisualFootprint.objectHeader)
        size.buffer(primitives)
        size.add(glyphPages.capacity * MemoryLayout<(Int, UInt16)>.stride)
        size.buffer(touchedPages)
        return size.bytes
    }

    let key: UInt64
    let y: Float
    let clipY: SIMD2<Float>
    let bounds: TerminalRowYBounds
    let radial: Bool
    let primitives: [Primitive]
    let glyphPages: [Int: UInt16]
    let touchedPages: [(UInt16, UInt32)]

    init(
        key: UInt64, y: Float, clip: SIMD4<Float>, bounds: TerminalRowYBounds, radial: Bool,
        primitives: [Primitive], glyphPages: [Int: UInt16], touchedPages: [(UInt16, UInt32)]
    ) {
        self.key = key
        self.y = y
        self.clipY = SIMD2(clip.y, clip.w)
        self.bounds = bounds
        self.radial = radial
        self.primitives = primitives
        self.glyphPages = glyphPages
        self.touchedPages = touchedPages
    }

    func replay(
        dy: Float, clip: SIMD4<Float>, atlas: GlyphAtlas, into output: inout [Primitive],
        pages: inout [(index: Int, page: UInt16)], mask: inout UInt32, count: inout Int
    ) {
        for (page, texels) in touchedPages { atlas.touch(page: page, texels: texels) }
        let sameClip = clipY.x.bitPattern == clip.y.bitPattern && clipY.y.bitPattern == clip.w.bitPattern
        let allVisible = bounds.allVisible(dy: dy, clip: clip)
        let start = output.count
        if allVisible { output.append(contentsOf: primitives) }
        for index in primitives.indices {
            var item = primitives[index]
            if dy != 0 {
                item.rect.y += dy
                if item.kind == .segment || item.kind == .triangle {
                    item.uv.y += dy
                    item.uv.w += dy
                    if item.kind == .triangle { item.fadeOrigin.y += dy }
                }
            }
            if let page = glyphPages[index] {
                if !allVisible && (item.rect.y > clip.y + clip.w || item.rect.y + item.rect.w < clip.y) { continue }
                let absolute = allVisible ? start + index : output.count
                if page != 0 { pages.append((absolute, page)) }
                mask |= UInt32(1) << min(UInt32(page), 31)
                count += 1
            }
            if !sameClip {
                item.clip.y = clip.y
                item.clip.w = clip.w
            }
            if !allVisible {
                output.append(item)
            } else if dy != 0 || !sameClip {
                output[start + index] = item
            }
        }
    }
}

private extension TerminalGridRowCacheBox {
    func getDrawnIfMatch(_ key: UInt64) -> TerminalGridDrawnRowBox? {
        lock.lock()
        let existing = (drawnStorage as? TerminalGridDrawnRowBox).flatMap { $0.key == key ? $0 : nil }
        lock.unlock()
        return existing
    }

    func storeDrawn(_ drawn: TerminalGridDrawnRowBox?) {
        lock.lock()
        drawnStorage = drawn
        lock.unlock()
    }
}

extension Runtime {
    /// Paints a `TerminalGrid` node's rows into `primitives`, reusing per-row cached instances when unchanged.
    internal func paintTerminalGrid(
        _ grid: TerminalGrid,
        devRect: SIMD4<Float>,
        exactRectPx rExact: SIMD4<Float>,
        devClip: SIMD4<Float>,
        localAlpha: Float,
        defaultColor: Color = .white,
        flow: Flow = .ltr,
        effRotate: Float,
        useLayer: Bool,
        lcdAvailable: (() -> Bool)? = nil,
        primitives: inout [Primitive],
        glyphPageEntries: inout [(index: Int, page: UInt16)],
        usedGlyphMask: inout UInt32,
        glyphCount: inout Int
    ) {
        let s = max(pixelScale, 0.5)
        let srgb = srgbBlend
        let cw = grid.cellSize.x
        let ch = grid.cellSize.y
        let cols = Float(grid.columns)
        let widthPt = cols * cw
        let rot: Float = useLayer ? 0 : effRotate

        @inline(__always)
        func roundEdge(_ v: Float) -> Float {
            floor(v + 0.5)
        }

        @inline(__always)
        func pxGrid(_ pt: Float) -> Float {
            // 1/64 px device grid alignment matching `rune_motion::snap::grid(pt, s) * s`.
            ((pt * s * 64.0).rounded() / 64.0)
        }

        let shiftX = devRect.x - roundEdge(rExact.x)
        let shiftY = devRect.y - roundEdge(rExact.y)
        let originPtX = rExact.x / s
        let originPtY = rExact.y / s

        @inline(__always)
        func edgeRect(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float) -> SIMD4<Float> {
            let rx0 = roundEdge(x0) + shiftX
            let ry0 = roundEdge(y0) + shiftY
            let rx1 = max(roundEdge(x1), roundEdge(x0) + 1.0) + shiftX
            let ry1 = max(roundEdge(y1), roundEdge(y0) + 1.0) + shiftY
            return SIMD4<Float>(rx0, ry0, rx1, ry1)
        }

        let clipEnd = SIMD2(devClip.x + devClip.z, devClip.y + devClip.w)
        let x0 = pxGrid(originPtX)
        let x1 = pxGrid(originPtX + cols * cw)
        let exactW = x1 - x0
        func resolvedStyle(_ style: TextStyle) -> TextStyle {
            var directed = style
            if !directed.isByteOrder {
                if directed.byParagraphStart != nil { directed.byParagraphStart = flow.textFlow }
                else { directed.direction = flow.textFlow }
            }
            return directed
        }

        var environment = Hasher()
        environment.combine(runtimeId)
        environment.combine(textSystem.currentFontEpoch)
        environment.combine(textSystem.language)
        environment.combine(textSystem.smoothing)
        environment.combine(textSystem.rasterRevision)
        environment.combine(flow)
        for (k, row) in grid.rows.enumerated() {
            let y0 = pxGrid(originPtY + Float(k) * ch)
            let y1 = pxGrid(originPtY + Float(k + 1) * ch)
            if roundEdge(y0) + shiftY > clipEnd.y || roundEdge(y1) + shiftY < devClip.y {
                continue
            }
            let rowR = edgeRect(x0, y0, x1, y1)

            // The row holds shaped glyph UVs. A new atlas or a recycled page requires reshaping.
            var shapeKey = environment
            shapeKey.combine(row.contentFingerprint)
            shapeKey.combine(textSystem.textEpoch)
            shapeKey.combine(textSystem.glyphAtlas.placementClock)
            let contentHash = UInt64(bitPattern: Int64(shapeKey.finalize()))
            let nativeLCD: Bool
            #if os(Windows)
            func wantsLCD(_ mode: FontSmoothing) -> Bool { (mode == .systemDefault ? textSystem.smoothing : mode) == .clearType }
            nativeLCD = lcdAvailable != nil && (wantsLCD(row.style.fontSmoothing) || row.cells.contains { wantsLCD($0.style.fontSmoothing) })
                && lcdAvailable?() == true
            #else
            nativeLCD = false
            #endif
            var hasher = Hasher()
            hasher.combine(contentHash)
            hasher.combine(nativeLCD)
            hasher.combine(rowR.x.bitPattern)
            hasher.combine(rowR.z.bitPattern)
            hasher.combine((rowR.w - rowR.y).bitPattern)
            hasher.combine(y1 > y0)
            hasher.combine(exactW.bitPattern)
            hasher.combine(originPtX.bitPattern)
            hasher.combine(shiftX.bitPattern)
            hasher.combine(cw.bitPattern)
            hasher.combine(grid.columns)
            hasher.combine(devClip.x.bitPattern)
            hasher.combine(devClip.z.bitPattern)
            hasher.combine(localAlpha.bitPattern)
            hasher.combine(defaultColor.r.bitPattern)
            hasher.combine(defaultColor.g.bitPattern)
            hasher.combine(defaultColor.b.bitPattern)
            hasher.combine(defaultColor.a.bitPattern)
            hasher.combine(s.bitPattern)
            hasher.combine(srgb)
            hasher.combine(systemDark)
            hasher.combine(rot.bitPattern)
            func cacheKey() -> UInt64 {
                var key = hasher
                key.combine(textSystem.emitKey())
                return UInt64(bitPattern: Int64(key.finalize()))
            }

            if let cached = row.cache.getDrawnIfMatch(cacheKey()),
               let dy = cached.bounds.translation(from: cached.y, to: rowR.y, radial: cached.radial) {
                cached.replay(dy: dy, clip: devClip, atlas: textSystem.glyphAtlas, into: &primitives,
                              pages: &glyphPageEntries, mask: &usedGlyphMask, count: &glyphCount)
                continue
            }

            let epoch = textSystem.textEpoch
            let placement = textSystem.glyphAtlas.placementStatus
            let laid = row.cache.laidRow(
                pixelScale: s, widthPt: widthPt, contentHash: contentHash,
                canStore: textSystem.glyphAtlas.placementStatus == placement
            ) {
                let lineMaxW: Float? = (row.style.wrap == .noWrap) ? nil : widthPt
                let lineShaped = textSystem.layoutKeyed(
                    text: row.text,
                    spans: row.spans.isEmpty ? nil : row.spans,
                    style: resolvedStyle(row.style),
                    maxWidth: lineMaxW,
                    pixelScale: s,
                    emitGlyphs: true, keep: .owned, countAsRebreak: false
                ).shaped
                let cellShapes = row.cells.map { cell in
                    textSystem.layoutKeyed(
                        text: cell.text,
                        spans: nil,
                        style: resolvedStyle(cell.style),
                        maxWidth: nil,
                        pixelScale: s,
                        emitGlyphs: true, keep: .owned, countAsRebreak: false
                    ).shaped
                }
                return (lineShaped, cellShapes)
            }

            let rowStartIdx = primitives.count
            var bounds = TerminalRowYBounds()
            var radial = false
            var touchedPages: [(UInt16, UInt32)] = []
            var rowGlyphPages: [Int: UInt16] = [:]
            var cacheable = true

            // 1. Background fill runs (`row.fills`).
            for f in row.fills {
                let fx0 = pxGrid(originPtX + Float(f.startColumn) * cw)
                let fx1 = pxGrid(originPtX + Float(f.endColumn) * cw)
                guard fx1 > fx0 && y1 > y0 else { continue }
                let b = edgeRect(fx0, y0, fx1, y1)
                let fill4 = f.color.scaleAlpha(localAlpha).simd4(srgb: srgb)
                if fill4.w > 0.0005 {
                    primitives.append(.roundedRect(
                        rect: SIMD4<Float>(b.x, b.y, b.z - b.x, b.w - b.y),
                        radii: .zero,
                        fill: fill4,
                        clip: devClip,
                        turn: rot
                    ))
                }
            }

            // Helper emitting shaped row/cell text.
            func emitShapedText(
                _ shaped: ShapedText,
                originPtX textOrigX: Float,
                originPtY textOrigY: Float,
                baseColor: Color,
                glyphClip: SIMD4<Float>
            ) {
                let origin = SIMD2<Float>(textOrigX * s, textOrigY * s)
                let baselines = TextBoxGeometry.roundedBaselines(originYPx: origin.y, shaped: shaped)
                if !shaped.glyphs.isEmpty {
                    for baseline in shaped.lineBaselinesPx {
                        bounds.include(baseline - 1)
                        bounds.include(baseline + 1)
                    }
                }
                textSystem.emitTextDecorationsAndPills(
                    shaped: shaped,
                    textOriginX: textOrigX,
                    textOriginY: textOrigY,
                    scaleVec: Vec2(1, 1),
                    pxScale: s,
                    defaultTextColor: baseColor,
                    localAlpha: localAlpha,
                    srgbBlend: srgb,
                    devClip: devClip,
                    rot: rot,
                    roundedBaselines: baselines,
                    insertImage: { self.imagePacker.insert($0) },
                    glyphPage: { index, page in
                        if page != 0 { glyphPageEntries.append((index, page)) }
                        usedGlyphMask |= UInt32(1) << min(UInt32(page), 31)
                    },
                    into: &primitives
                )
                // Image UVs belong to the current image atlas. Reinsert them on each draw.
                if !shaped.inlineIcons.isEmpty || !shaped.pillChips.isEmpty { cacheable = false }
                var line = 0
                for (index, glyph) in shaped.glyphs.enumerated() {
                    let (g, rect) = TextBoxGeometry.paintGlyph(
                        glyph, index: index, shaped: shaped, origin: origin, scale: SIMD2(repeating: 1),
                        pixelScale: s, restsExact: true, baselines: baselines, line: &line, atlas: textSystem.glyphAtlas
                    )
                    let gx0 = rect.x, gy0 = rect.y, gw = rect.z, gh = rect.w
                    if gx0 > clipEnd.x || gx0 + gw < devClip.x { continue }
                    if gy0 > clipEnd.y || gy0 + gh < devClip.y {
                        // A later clip can reveal glyphs which are absent here.
                        cacheable = false
                        continue
                    }
                    bounds.includeGlyph(top: gy0, bottom: gy0 + gh, origin: rowR.y)
                    let gc = (g.color ?? baseColor).scaleAlpha(localAlpha).simd4(srgb: srgb)
                    let absIdx = primitives.count
                    let relIdx = absIdx - rowStartIdx
                    let (primitive, page) = referenceTextPrimitive(g, rect: rect, ink: gc, clip: glyphClip, turn: rot, nativeLCD: nativeLCD)
                    primitives.append(primitive)
                    if primitive.kind == .image {
                        glyphCount += 1
                        cacheable = false
                        continue
                    }
                    let texels = UInt32(max(0, gw * gh * (primitive.radii.x > 0 ? 3 : 1)))
                    if let existingIdx = touchedPages.firstIndex(where: { $0.0 == page }) {
                        touchedPages[existingIdx].1 &+= texels
                    } else {
                        touchedPages.append((page, texels))
                    }
                    if page != 0 { glyphPageEntries.append((absIdx, page)) }
                    usedGlyphMask |= UInt32(1) << min(UInt32(page), 31)
                    rowGlyphPages[relIdx] = page
                    glyphCount += 1
                }
            }

            // 2. Main row text clipped to row bounds if overflowing.
            let lineFullPx = laid.line.size.x * s
            let overflows = lineFullPx > widthPt * s + 0.5 && lineFullPx > max(rowR.z - rowR.x, exactW) + 0.5
            let rtl = laid.line.forcedDirection.map { $0 == .rtl } ?? laid.line.primaryIsRTL
            // Wrapped lines already align within widthPt in the shaper.
            var lineX = rowR.x
            if row.style.wrap == .noWrap {
                let extra = rowR.z - rowR.x - TextBoxGeometry.textWidth(lineFullPx)
                switch row.style.align {
                case .center: lineX += extra * 0.5
                case .leading, .justified: if rtl { lineX += extra }
                case .trailing: if !rtl { lineX += extra }
                }
            }
            var textClip = devClip
            if overflows {
                textClip.x = max(devClip.x, rowR.x)
                textClip.z = max(0, min(clipEnd.x, rowR.z) - textClip.x)
            }
            emitShapedText(
                laid.line,
                originPtX: lineX / s,
                originPtY: rowR.y / s,
                baseColor: defaultColor,
                glyphClip: textClip
            )

            // 3. Pinned wide/fallback cells (`row.cells`).
            for (cell, cellShaped) in zip(row.cells, laid.cells) {
                let cx = roundEdge(pxGrid(originPtX + Float(cell.column) * cw)) + shiftX
                emitShapedText(
                    cellShaped,
                    originPtX: cx / s,
                    originPtY: rowR.y / s,
                    baseColor: cell.color,
                    glyphClip: devClip
                )
            }

            // 4. Optional vector overlay shape (`row.overlayShape`).
            if let shape = row.overlayShape {
                let atX = roundEdge(x0) + shiftX
                let atY = roundEdge(y0) + shiftY
                for op in shape.ops {
                    switch op {
                    case let .rect(rect, _, _), let .rectGradient(rect, _, _):
                        if rect.count >= 4 {
                            bounds.include(rect[1] * s)
                            bounds.include((rect[1] + rect[3]) * s)
                        }
                    default: break
                    }
                    switch op {
                    case .hidden: continue
                    case let .segment(_, _, _, _, color):
                        op.pushReferenceSegment(scale: s, color: color.scaleAlpha(localAlpha).simd4(srgb: srgb),
                            clip: devClip, primitives: &primitives, origin: SIMD2(atX, atY),
                            k: SIMD2(repeating: s), quantize: false, cache: strokeMeshCache)
                    case .fill, .fillCompound, .fillArea, .fillDiagram, .tris:
                        ShapeSolidPaint.pushReference(op,
                            at: { p in SIMD2(atX + p.x * s, atY + p.y * s) },
                            color: { $0.scaleAlpha(localAlpha).simd4(srgb: srgb) },
                            clip: devClip, primitives: &primitives)
                    case let .stroke(points, closed, width, _, col), let .strokeStyled(points, closed, width, _, col):
                        let c4 = col.scaleAlpha(localAlpha).simd4(srgb: srgb)
                        if c4.w <= 0.0005 { continue }
                        if op.pushStrokeMesh(scale: s, color: c4, clip: devClip, primitives: &primitives,
                                             origin: SIMD2(atX, atY), k: SIMD2(repeating: s), quantize: false,
                                             cache: strokeMeshCache) { continue }
                        guard let cap = op.strokeCap else { continue }
                        let strokeW = width * s
                        let roundCap = (cap == .round)
                        let n = points.count
                        guard n >= 2 else { continue }
                        let count = closed ? n : (n - 1)
                        for i in 0..<count {
                            let p0 = points[i]
                            let p1 = points[(i + 1) % n]
                            primitives.append(.segment(
                                from: SIMD2<Float>(atX + p0.x * s, atY + p0.y * s),
                                to: SIMD2<Float>(atX + p1.x * s, atY + p1.y * s),
                                width: strokeW,
                                color: c4,
                                roundCap: roundCap,
                                clip: devClip
                            ))
                        }
                    case let .rect(r, radii, col):
                        guard r.count >= 4 else { continue }
                        let c4 = col.scaleAlpha(localAlpha).simd4(srgb: srgb)
                        if c4.w <= 0.0005 { continue }
                        let r4 = SIMD4<Float>(
                            (radii.count > 0 ? radii[0] : 0) * s,
                            (radii.count > 1 ? radii[1] : 0) * s,
                            (radii.count > 2 ? radii[2] : 0) * s,
                            (radii.count > 3 ? radii[3] : 0) * s
                        )
                        primitives.append(.roundedRect(
                            rect: SIMD4<Float>(atX + r[0] * s, atY + r[1] * s, r[2] * s, r[3] * s),
                            radii: r4,
                            fill: c4,
                            clip: devClip
                        ))
                    case let .fillGradient(_, gradient), let .fillCompoundGradient(_, _, gradient),
                         let .fillAreaGradient(_, gradient), let .rectGradient(_, _, gradient):
                        if case .radial = gradient.kind { radial = true }
                        _ = ShapeGradientPaint.pushReference(op, at: { p in SIMD2<Float>(atX + p.x * s, atY + p.y * s) }, opacity: localAlpha, srgb: srgb, clip: devClip, primitives: &primitives)
                    }
                }
            }

            if cacheable && textSystem.textEpoch == epoch && textSystem.glyphAtlas.placementStatus == placement {
                row.cache.storeDrawn(TerminalGridDrawnRowBox(
                    key: cacheKey(), y: rowR.y, clip: devClip, bounds: bounds, radial: radial,
                    primitives: Array(primitives[rowStartIdx...]), glyphPages: rowGlyphPages,
                    touchedPages: touchedPages
                ))
            } else {
                row.cache.storeDrawn(nil)
            }
        }
    }

    /// Encode the same snapped rows, shaped text and decorations used by the reference paint path.
    internal func paintTerminalGridInstances(
        _ grid: TerminalGrid, snappedRect: SIMD4<Float>, exactRect: SIMD4<Float>,
        clip: SIMD4<Float>, fade: SIMD4<UInt32>,
        opacity: Float, defaultColor: Color, flow: Flow = .ltr,
        into instances: inout [RenderInstance], marks: inout [UInt32],
        glyphFixups: inout [(index: Int, normUV: SIMD4<Float>, texW: Float, texH: Float, page: UInt16, forceScaled: Bool)],
        imageFixups: inout [(index: Int, texelEdges: SIMD4<Float>, imgW: Float, imgH: Float)],
        lcdAvailable: @escaping () -> Bool, usedLCD: inout Bool
    ) {
        var primitives: [Primitive] = []
        var glyphPages: [(index: Int, page: UInt16)] = []
        var mask: UInt32 = 0
        var count = 0
        // Reference primitives use x/y/width/height, device instances use clip edges.
        let scissor = SIMD4(clip.x, clip.y, max(0, clip.z - clip.x), max(0, clip.w - clip.y))
        paintTerminalGrid(grid, devRect: snappedRect, exactRectPx: exactRect, devClip: scissor,
                          localAlpha: opacity, defaultColor: defaultColor, flow: flow, effRotate: 0, useLayer: false,
                          lcdAvailable: lcdAvailable,
                          primitives: &primitives, glyphPageEntries: &glyphPages, usedGlyphMask: &mask, glyphCount: &count)
        let pages = Dictionary(uniqueKeysWithValues: glyphPages.map { ($0.index, $0.page) })
        func premultiply(_ c: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4<Float>(c.x * c.w, c.y * c.w, c.z * c.w, c.w)
        }
        for (index, p) in primitives.enumerated() {
            let edges = p.clip == scissor ? clip : SIMD4(p.clip.x, clip.y, p.clip.x + p.clip.z, clip.w)
            var i = RenderInstance(rect: p.rect, radii: p.radii, fill: premultiply(p.fill), border: premultiply(p.border),
                                   params: SIMD4<Float>(p.params.x, KIND_RECT, 0, 1), uv: p.uv, clip: edges, fade: fade)
            switch p.kind {
            case .roundedRect:
                break
            case .glyph:
                usedLCD = usedLCD || p.radii.x == 1
                i.params = SIMD4<Float>(0, KIND_GLYPH, 0, p.params.w)
                glyphFixups.append((instances.count, p.uv, p.rect.z, p.rect.w, pages[index] ?? 0, false))
            case .image:
                i.params = SIMD4<Float>(Float(p.imagePage), KIND_IMAGE, 0, 1)
                imageFixups.append((instances.count, p.uv, p.rect.z, p.rect.w))
            case .segment:
                i.radii = p.uv
                i.params = SIMD4<Float>(max(0.25, p.params.x * 0.5), KIND_SEGMENT, p.params.z, 1)
                i.uv = .zero
            case .triangle:
                i.radii = p.uv
                i.params = SIMD4<Float>(p.params.x, KIND_TRIANGLE, 0, 1)
                i.uv = SIMD4<Float>(p.fadeOrigin.x, p.fadeOrigin.y, 0, 0)
            default:
                assertionFailure("Unexpected terminal row primitive")
                continue
            }
            instances.append(i)
            marks.append(0)
        }
    }
}
