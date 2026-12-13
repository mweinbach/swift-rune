import Foundation
import Rune
import RunePerf
#if os(WASI) && RUNE_BROWSER_ASSETS
import CRuneMathEmbedded
#endif

#if canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText
#endif

/// Host-side KaTeX font rasteriser for validated `RM01` display lists
/// (`crates/rune-kit/src/math/raster.rs`).
///
/// - Zero startup cost: `katex-fonts.pack.deflate` is inflated lazily on first math rasterisation,
///   and each of the 20 KaTeX TrueType fonts is parsed lazily on first use.
/// - Hard texture and memory bounds: `pxW <= 4096`, `pxH <= 4096`, `pxW * pxH <= 1_048_576`,
///   `logicalW <= 4096`, `logicalH <= 1024`, `maxDashes = 2048`.
/// - Uses CoreText/CoreGraphics on Apple platforms, Canvas2D in browser reactors,
///   and a pure-Swift TrueType outline + winding scanline rasteriser elsewhere.
internal enum MathRaster: Sendable {
    internal static let maxTextureDim: UInt32 = 4096
    internal static let maxCanvasPixels: UInt64 = 1_048_576
    internal static let maxLogicalWidth: Float = 4096.0
    internal static let maxLogicalHeight: Float = 1024.0
    internal static let maxDashes = 2048
    internal static let rasterMarginPt: Float = 2.0
    internal static let katexEmRatio: Float = 1.21
    internal static let maxFontPackBytes = 1024 * 1024

    internal struct Rasterized: Sendable {
        internal let pixels: Pixels
        internal let widthPt: Float
        internal let heightPt: Float
        internal let baselinePt: Float
        internal let marginPt: Float
        internal let byteLen: Int
    }

    private static let fontNames: [String] = [
        "AMS-Regular",
        "Caligraphic-Bold",
        "Caligraphic-Regular",
        "Fraktur-Bold",
        "Fraktur-Regular",
        "Main-Bold",
        "Main-BoldItalic",
        "Main-Italic",
        "Main-Regular",
        "Math-BoldItalic",
        "Math-Italic",
        "SansSerif-Bold",
        "SansSerif-Italic",
        "SansSerif-Regular",
        "Script-Regular",
        "Size1-Regular",
        "Size2-Regular",
        "Size3-Regular",
        "Size4-Regular",
        "Typewriter-Regular",
    ]

    private static let mainRegularIdx = 8

    private static func fontIndex(_ name: String) -> Int? {
        var stripped = name[...]
        if stripped.hasPrefix("KaTeX_") {
            stripped = stripped.dropFirst(6)
        }
        if stripped.hasSuffix(".ttf") {
            stripped = stripped.dropLast(4)
        }
        return fontNames.firstIndex(where: { $0 == stripped })
    }

    @inline(__always)
    private static func resolveColor(_ itemColor: MathRGBA8, defaultInk: Color) -> MathRGBA8 {
        // RaTeX leaves unstyled items at opaque black (0, 0, 0, 255); recolour those to theme `ink`
        // while preserving explicit `\color{...}` colours.
        if itemColor == .opaqueBlack {
            return MathRGBA8(
                r: MathRGBA8.channel(defaultInk.r),
                g: MathRGBA8.channel(defaultInk.g),
                b: MathRGBA8.channel(defaultInk.b),
                a: MathRGBA8.channel(defaultInk.a)
            )
        }
        return itemColor
    }

    // MARK: - Pure-Swift TrueType Charmap (+ Outline Tables for Non-Apple)

    private struct CmapFormat4Segment: Sendable {
        var startCode: UInt16
        var endCode: UInt16
        var idDelta: Int16
        var idRangeOffset: UInt16
        var rangeOffsetPos: Int
    }

    private struct CmapFormat12Group: Sendable {
        var startCharCode: UInt32
        var endCharCode: UInt32
        var startGlyphID: UInt32
    }

    private final class ParsedFont: @unchecked Sendable {
        let bytes: [UInt8]
        let unitsPerEm: UInt16
        let cmap4Segments: [CmapFormat4Segment]
        let cmap12Groups: [CmapFormat12Group]

        #if canImport(CoreGraphics) && canImport(CoreText)
        let ctFont: CTFont
        #endif
        let indexToLocFormat: Int16
        let locaOffset: Int
        let locaLength: Int
        let glyfOffset: Int
        let glyfLength: Int
        let numGlyphs: Int

        init?(fontBytes: [UInt8]) {
            guard fontBytes.count >= 12 else { return nil }
            let numTables = Int(readBE16(fontBytes, 4))
            guard 12 + numTables * 16 <= fontBytes.count else { return nil }

            var tables: [UInt32: (offset: Int, length: Int)] = [:]
            tables.reserveCapacity(numTables)
            for i in 0..<numTables {
                let rec = 12 + i * 16
                let tag = readBE32(fontBytes, rec)
                let off = Int(readBE32(fontBytes, rec + 8))
                let len = Int(readBE32(fontBytes, rec + 12))
                guard off >= 0 && len >= 0 && off + len <= fontBytes.count else { continue }
                tables[tag] = (off, len)
            }

            // Parse `head`
            guard let head = tables[fourCC("head")], head.length >= 54 else { return nil }
            let upem = readBE16(fontBytes, head.offset + 18)
            guard upem > 0 else { return nil }
            self.unitsPerEm = upem

            // Parse `cmap` (prefer format 12 Unicode full, also parse format 4 BMP)
            var segs4: [CmapFormat4Segment] = []
            var groups12: [CmapFormat12Group] = []
            if let cmap = tables[fourCC("cmap")], cmap.length >= 4 {
                let subCount = Int(readBE16(fontBytes, cmap.offset + 2))
                var bestFmt4Off: Int? = nil
                var bestFmt12Off: Int? = nil
                for s in 0..<subCount {
                    let rec = cmap.offset + 4 + s * 8
                    guard rec + 8 <= cmap.offset + cmap.length else { break }
                    let pid = readBE16(fontBytes, rec)
                    let eid = readBE16(fontBytes, rec + 2)
                    let relOff = Int(readBE32(fontBytes, rec + 4))
                    let subOff = cmap.offset + relOff
                    guard subOff + 2 <= fontBytes.count else { continue }
                    let fmt = readBE16(fontBytes, subOff)
                    let isUnicode = (pid == 0) || (pid == 3 && (eid == 1 || eid == 10))
                    if !isUnicode { continue }
                    if fmt == 12 && bestFmt12Off == nil {
                        bestFmt12Off = subOff
                    } else if fmt == 4 && bestFmt4Off == nil {
                        bestFmt4Off = subOff
                    }
                }
                if let off12 = bestFmt12Off, off12 + 16 <= fontBytes.count {
                    let nGroups = Int(readBE32(fontBytes, off12 + 12))
                    if off12 + 16 + nGroups * 12 <= fontBytes.count {
                        groups12.reserveCapacity(nGroups)
                        for g in 0..<nGroups {
                            let base = off12 + 16 + g * 12
                            groups12.append(CmapFormat12Group(
                                startCharCode: readBE32(fontBytes, base),
                                endCharCode: readBE32(fontBytes, base + 4),
                                startGlyphID: readBE32(fontBytes, base + 8)
                            ))
                        }
                    }
                }
                if let off4 = bestFmt4Off, off4 + 14 <= fontBytes.count {
                    let segCountX2 = Int(readBE16(fontBytes, off4 + 6))
                    let segCount = segCountX2 / 2
                    let endCodesStart = off4 + 14
                    let startCodesStart = endCodesStart + segCountX2 + 2
                    let idDeltaStart = startCodesStart + segCountX2
                    let idRangeOffsetStart = idDeltaStart + segCountX2
                    if idRangeOffsetStart + segCountX2 <= fontBytes.count {
                        segs4.reserveCapacity(segCount)
                        for i in 0..<segCount {
                            let endCode = readBE16(fontBytes, endCodesStart + i * 2)
                            let startCode = readBE16(fontBytes, startCodesStart + i * 2)
                            let idDelta = Int16(bitPattern: readBE16(fontBytes, idDeltaStart + i * 2))
                            let roPos = idRangeOffsetStart + i * 2
                            let idRangeOffset = readBE16(fontBytes, roPos)
                            segs4.append(CmapFormat4Segment(
                                startCode: startCode,
                                endCode: endCode,
                                idDelta: idDelta,
                                idRangeOffset: idRangeOffset,
                                rangeOffsetPos: roPos
                            ))
                        }
                    }
                }
            }
            self.bytes = fontBytes
            self.cmap4Segments = segs4
            self.cmap12Groups = groups12

            #if canImport(CoreGraphics) && canImport(CoreText)
            let cfData = Data(fontBytes) as CFData
            guard let provider = CGDataProvider(data: cfData),
                  let cgFont = CGFont(provider)
            else {
                return nil
            }
            self.ctFont = CTFontCreateWithGraphicsFont(cgFont, CGFloat(upem), nil, nil)
            #endif
            self.indexToLocFormat = Int16(bitPattern: readBE16(fontBytes, head.offset + 50))
            guard let loca = tables[fourCC("loca")],
                  let glyf = tables[fourCC("glyf")],
                  let maxp = tables[fourCC("maxp")],
                  maxp.length >= 6
            else {
                return nil
            }
            self.locaOffset = loca.offset
            self.locaLength = loca.length
            self.glyfOffset = glyf.offset
            self.glyfLength = glyf.length
            self.numGlyphs = Int(readBE16(fontBytes, maxp.offset + 4))
        }

        /// Maps a Unicode scalar to a non-zero TrueType glyph ID, or `nil` if unmapped.
        func mapGlyph(_ codePoint: UInt32) -> UInt16? {
            if !cmap12Groups.isEmpty {
                var lo = 0
                var hi = cmap12Groups.count - 1
                while lo <= hi {
                    let mid = (lo + hi) >> 1
                    let g = cmap12Groups[mid]
                    if codePoint < g.startCharCode {
                        hi = mid - 1
                    } else if codePoint > g.endCharCode {
                        lo = mid + 1
                    } else {
                        let gid = g.startGlyphID &+ (codePoint &- g.startCharCode)
                        return (gid > 0 && gid <= UInt32(UInt16.max)) ? UInt16(gid) : nil
                    }
                }
            }
            if codePoint <= 0xFFFF && !cmap4Segments.isEmpty {
                let cp = UInt16(codePoint)
                var lo = 0
                var hi = cmap4Segments.count - 1
                while lo <= hi {
                    let mid = (lo + hi) >> 1
                    let seg = cmap4Segments[mid]
                    if cp < seg.startCode {
                        hi = mid - 1
                    } else if cp > seg.endCode {
                        lo = mid + 1
                    } else {
                        if seg.startCode == 0xFFFF && seg.endCode == 0xFFFF {
                            return nil
                        }
                        let gid: UInt16
                        if seg.idRangeOffset == 0 {
                            gid = UInt16(truncatingIfNeeded: Int32(cp) &+ Int32(seg.idDelta))
                        } else {
                            let idxPos = seg.rangeOffsetPos + Int(seg.idRangeOffset) + Int(cp - seg.startCode) * 2
                            guard idxPos + 2 <= bytes.count else { return nil }
                            let raw = readBE16(bytes, idxPos)
                            if raw == 0 { return nil }
                            gid = UInt16(truncatingIfNeeded: Int32(raw) &+ Int32(seg.idDelta))
                        }
                        return gid == 0 ? nil : gid
                    }
                }
            }
            return nil
        }

        /// Extracts TrueType outline contours in font units (Y-up) for `gid`.
        func glyphOutline(gid: UInt16, depth: Int = 0) -> [[OutlineCmd]] {
            guard depth < 8 else { return [] }
            let idx = Int(gid)
            guard idx >= 0 && idx < numGlyphs else { return [] }
            let startOff: Int
            let endOff: Int
            if indexToLocFormat == 0 {
                let p = locaOffset + idx * 2
                guard p + 4 <= locaOffset + locaLength else { return [] }
                startOff = Int(readBE16(bytes, p)) * 2
                endOff = Int(readBE16(bytes, p + 2)) * 2
            } else {
                let p = locaOffset + idx * 4
                guard p + 8 <= locaOffset + locaLength else { return [] }
                startOff = Int(readBE32(bytes, p))
                endOff = Int(readBE32(bytes, p + 4))
            }
            guard endOff > startOff && endOff <= glyfLength else { return [] }
            let gPos = glyfOffset + startOff
            let gEnd = glyfOffset + endOff
            guard gPos + 10 <= gEnd else { return [] }
            let numberOfContours = Int(Int16(bitPattern: readBE16(bytes, gPos)))
            if numberOfContours >= 0 {
                return parseSimpleGlyph(gPos: gPos, gEnd: gEnd, numberOfContours: numberOfContours)
            } else {
                return parseCompoundGlyph(gPos: gPos, gEnd: gEnd, depth: depth + 1)
            }
        }

        private func parseSimpleGlyph(gPos: Int, gEnd: Int, numberOfContours: Int) -> [[OutlineCmd]] {
            guard numberOfContours > 0 else { return [] }
            var p = gPos + 10
            guard p + numberOfContours * 2 + 2 <= gEnd else { return [] }
            var endPts: [Int] = []
            endPts.reserveCapacity(numberOfContours)
            for _ in 0..<numberOfContours {
                endPts.append(Int(readBE16(bytes, p)))
                p += 2
            }
            let numPoints = (endPts.last ?? -1) + 1
            guard numPoints > 0 && numPoints <= 16_384 else { return [] }
            let instLen = Int(readBE16(bytes, p))
            p += 2 + instLen
            guard p <= gEnd else { return [] }

            var flags: [UInt8] = []
            flags.reserveCapacity(numPoints)
            while flags.count < numPoints {
                guard p < gEnd else { return [] }
                let f = bytes[p]; p += 1
                flags.append(f)
                if (f & 0x08) != 0 {
                    guard p < gEnd else { return [] }
                    let rep = Int(bytes[p]); p += 1
                    for _ in 0..<rep {
                        if flags.count < numPoints { flags.append(f) }
                    }
                }
            }

            var xs = [Float](repeating: 0, count: numPoints)
            var xAcc: Int32 = 0
            for i in 0..<numPoints {
                let f = flags[i]
                if (f & 0x02) != 0 {
                    guard p < gEnd else { return [] }
                    let d = Int32(bytes[p]); p += 1
                    xAcc += (f & 0x10) != 0 ? d : -d
                } else if (f & 0x10) == 0 {
                    guard p + 2 <= gEnd else { return [] }
                    let d = Int32(Int16(bitPattern: readBE16(bytes, p))); p += 2
                    xAcc += d
                }
                xs[i] = Float(xAcc)
            }

            var ys = [Float](repeating: 0, count: numPoints)
            var yAcc: Int32 = 0
            for i in 0..<numPoints {
                let f = flags[i]
                if (f & 0x04) != 0 {
                    guard p < gEnd else { return [] }
                    let d = Int32(bytes[p]); p += 1
                    yAcc += (f & 0x20) != 0 ? d : -d
                } else if (f & 0x20) == 0 {
                    guard p + 2 <= gEnd else { return [] }
                    let d = Int32(Int16(bitPattern: readBE16(bytes, p))); p += 2
                    yAcc += d
                }
                ys[i] = Float(yAcc)
            }

            var contours: [[OutlineCmd]] = []
            contours.reserveCapacity(numberOfContours)
            var start = 0
            for end in endPts {
                guard end >= start && end < numPoints else { break }
                let count = end - start + 1
                var cmds: [OutlineCmd] = []
                if count >= 2 {
                    // Find first on-curve point or synthesize midpoint between last & first.
                    let firstOn = (flags[start] & 1) != 0
                    let lastOn = (flags[end] & 1) != 0
                    let startPt: (Float, Float)
                    var idx: Int
                    if firstOn {
                        startPt = (xs[start], ys[start])
                        idx = 1
                    } else if lastOn {
                        startPt = (xs[end], ys[end])
                        idx = 0
                    } else {
                        startPt = ((xs[end] + xs[start]) * 0.5, (ys[end] + ys[start]) * 0.5)
                        idx = 0
                    }
                    cmds.append(.moveTo(startPt.0, startPt.1))
                    let totalSteps = firstOn ? count : (lastOn ? count - 1 : count)
                    var step = 0
                    while step < totalSteps {
                        let pi = start + ((idx + step) % count)
                        let on = (flags[pi] & 1) != 0
                        if on {
                            cmds.append(.lineTo(xs[pi], ys[pi]))
                            step += 1
                        } else {
                            let cx = xs[pi], cy = ys[pi]
                            if step + 1 < totalSteps {
                                let ni = start + ((idx + step + 1) % count)
                                if (flags[ni] & 1) != 0 {
                                    cmds.append(.quadTo(cx, cy, xs[ni], ys[ni]))
                                    step += 2
                                } else {
                                    cmds.append(.quadTo(cx, cy, (cx + xs[ni]) * 0.5, (cy + ys[ni]) * 0.5))
                                    step += 1
                                }
                            } else {
                                cmds.append(.quadTo(cx, cy, startPt.0, startPt.1))
                                step += 1
                            }
                        }
                    }
                    cmds.append(.close)
                    contours.append(cmds)
                }
                start = end + 1
            }
            return contours
        }

        private func parseCompoundGlyph(gPos: Int, gEnd: Int, depth: Int) -> [[OutlineCmd]] {
            var p = gPos + 10
            var result: [[OutlineCmd]] = []
            while p + 4 <= gEnd {
                let flags = readBE16(bytes, p); p += 2
                let compGid = readBE16(bytes, p); p += 2
                let dx: Float
                let dy: Float
                if (flags & 0x0001) != 0 { // ARG_1_AND_2_ARE_WORDS
                    guard p + 4 <= gEnd else { break }
                    dx = Float(Int16(bitPattern: readBE16(bytes, p)))
                    dy = Float(Int16(bitPattern: readBE16(bytes, p + 2)))
                    p += 4
                } else {
                    guard p + 2 <= gEnd else { break }
                    dx = Float(Int8(bitPattern: bytes[p]))
                    dy = Float(Int8(bitPattern: bytes[p + 1]))
                    p += 2
                }
                var a: Float = 1, b: Float = 0, c: Float = 0, d: Float = 1
                if (flags & 0x0008) != 0 { // WE_HAVE_A_SCALE
                    guard p + 2 <= gEnd else { break }
                    let s = Float(Int16(bitPattern: readBE16(bytes, p))) / 16384.0
                    p += 2
                    a = s; d = s
                } else if (flags & 0x0040) != 0 { // WE_HAVE_AN_X_AND_Y_SCALE
                    guard p + 4 <= gEnd else { break }
                    a = Float(Int16(bitPattern: readBE16(bytes, p))) / 16384.0
                    d = Float(Int16(bitPattern: readBE16(bytes, p + 2))) / 16384.0
                    p += 4
                } else if (flags & 0x0080) != 0 { // WE_HAVE_A_TWO_BY_TWO
                    guard p + 8 <= gEnd else { break }
                    a = Float(Int16(bitPattern: readBE16(bytes, p))) / 16384.0
                    b = Float(Int16(bitPattern: readBE16(bytes, p + 2))) / 16384.0
                    c = Float(Int16(bitPattern: readBE16(bytes, p + 4))) / 16384.0
                    d = Float(Int16(bitPattern: readBE16(bytes, p + 6))) / 16384.0
                    p += 8
                }
                let tx = (flags & 0x0002) != 0 ? dx : 0
                let ty = (flags & 0x0002) != 0 ? dy : 0
                let sub = glyphOutline(gid: compGid, depth: depth)
                for contour in sub {
                    result.append(contour.map { cmd in
                        switch cmd {
                        case .moveTo(let x, let y):
                            return .moveTo(a * x + c * y + tx, b * x + d * y + ty)
                        case .lineTo(let x, let y):
                            return .lineTo(a * x + c * y + tx, b * x + d * y + ty)
                        case .quadTo(let x1, let y1, let x, let y):
                            return .quadTo(
                                a * x1 + c * y1 + tx, b * x1 + d * y1 + ty,
                                a * x + c * y + tx, b * x + d * y + ty
                            )
                        case .cubicTo(let x1, let y1, let x2, let y2, let x, let y):
                            return .cubicTo(
                                a * x1 + c * y1 + tx, b * x1 + d * y1 + ty,
                                a * x2 + c * y2 + tx, b * x2 + d * y2 + ty,
                                a * x + c * y + tx, b * x + d * y + ty
                            )
                        case .close:
                            return .close
                        }
                    })
                }
                if (flags & 0x0020) == 0 { break } // MORE_COMPONENTS
            }
            return result
        }
    }

    // MARK: - Lazy Font Store

    private final class FontStore: @unchecked Sendable {
        let pack: [UInt8]
        let lease: MemoryLease
        let ranges: [(Int, Int)?]
        private let lock = NSLock()
        private var parsed: [ParsedFont?]
        private var attempted: [Bool]

        init?(pack: [UInt8]) {
            guard pack.count >= 8,
                  pack[0] == 0x4B, pack[1] == 0x46, pack[2] == 0x30, pack[3] == 0x31 // "KF01"
            else {
                return nil
            }
            let count = Int(
                UInt32(pack[4])
                    | (UInt32(pack[5]) << 8)
                    | (UInt32(pack[6]) << 16)
                    | (UInt32(pack[7]) << 24)
            )
            guard count == MathRaster.fontNames.count else { return nil }
            var pos = 8
            var ranges = [(Int, Int)?](repeating: nil, count: count)
            for _ in 0..<count {
                guard pos < pack.count else { return nil }
                let nameLen = Int(pack[pos])
                pos += 1
                guard pos + nameLen + 4 <= pack.count else { return nil }
                let name = String(decoding: pack[pos..<(pos + nameLen)], as: UTF8.self)
                pos += nameLen
                let dataLen = Int(
                    UInt32(pack[pos])
                        | (UInt32(pack[pos + 1]) << 8)
                        | (UInt32(pack[pos + 2]) << 16)
                        | (UInt32(pack[pos + 3]) << 24)
                )
                pos += 4
                let (dataEnd, ov) = pos.addingReportingOverflow(dataLen)
                guard !ov && dataEnd <= pack.count else { return nil }
                if let idx = MathRaster.fontIndex(name) {
                    ranges[idx] = (pos, dataEnd)
                }
                pos = dataEnd
            }
            self.pack = pack
            self.lease = MathCacheLimits.gauge.track(Int64(pack.capacity))
            self.ranges = ranges
            self.parsed = [ParsedFont?](repeating: nil, count: count)
            self.attempted = [Bool](repeating: false, count: count)
        }

        func fontAt(_ idx: Int) -> ParsedFont? {
            guard idx >= 0 && idx < ranges.count else { return nil }
            lock.lock()
            defer { lock.unlock() }
            if attempted[idx] { return parsed[idx] }
            attempted[idx] = true
            guard let (start, end) = ranges[idx] else { return nil }
            let font = ParsedFont(fontBytes: Array(pack[start..<end]))
            parsed[idx] = font
            return font
        }

        func resolveFont(_ name: String) -> ParsedFont? {
            if let idx = MathRaster.fontIndex(name), let f = fontAt(idx) {
                return f
            }
            return fontAt(MathRaster.mainRegularIdx)
        }
    }

    private final class SharedFontStoreBox: @unchecked Sendable {
        private let lock = NSLock()
        private var store: FontStore?

        static let shared = SharedFontStoreBox()

        func get() -> FontStore? {
            if let cached = lock.withLock({ store }) { return cached }
            guard let compressed = MathResources.loadResource(name: "katex-fonts.pack", ext: "deflate") else {
                return nil
            }
            return load(compressed)
        }

        func load(_ compressed: [UInt8]) -> FontStore? {
            guard let pack = MathDeflate.inflateRawDeflate(compressed, maxBytes: MathRaster.maxFontPackBytes),
                  let loaded = FontStore(pack: pack) else { return nil }
            return lock.withLock {
                if let store { return store }
                store = loaded
                return loaded
            }
        }

        var bytes: Int { lock.withLock { Int(store?.lease.bytes ?? 0) } }

        func take() -> FontStore? {
            lock.withLock {
                defer { store = nil }
                return store
            }
        }
    }

    static func prepareWebFonts(_ compressed: [UInt8]) -> Bool {
        SharedFontStoreBox.shared.load(compressed) != nil
    }

    internal static var fontStoreBytes: Int { SharedFontStoreBox.shared.bytes }

    internal static func takeFontStore() -> AnyObject? { SharedFontStoreBox.shared.take() }

    internal static func clearFontStore() { _ = takeFontStore() }

    internal static func prewarm() {
        _ = SharedFontStoreBox.shared.get()
    }

    // MARK: - Rasterization Entry Point

    /// Rasterises a validated `DisplayList` into straight-alpha RGBA8 `Pixels`.
    /// Returns `nil` if dimensions exceed host texture/pixel caps or a printable glyph is unsupported.
    internal static func rasterize(
        _ dl: MathWire.DisplayList,
        bodyPt: Float,
        ink: Color,
        scale: Float
    ) -> Rasterized? {
        let emPt = min(max(bodyPt * katexEmRatio, 8.0), 72.0)
        let clampedScale = min(max(scale, 0.5), 3.0)
        guard clampedScale.isFinite else { return nil }
        let logicalW = dl.width * emPt + 2.0 * rasterMarginPt
        let logicalH = (dl.height + dl.depth) * emPt + 2.0 * rasterMarginPt
        guard logicalW.isFinite, logicalH.isFinite,
              logicalW > 0.0, logicalH > 0.0,
              logicalW <= maxLogicalWidth, logicalH <= maxLogicalHeight
        else {
            return nil
        }

        let pxW = UInt32(ceil(logicalW * clampedScale))
        let pxH = UInt32(ceil(logicalH * clampedScale))
        guard pxW > 0, pxH > 0,
              pxW <= maxTextureDim, pxH <= maxTextureDim,
              UInt64(pxW) * UInt64(pxH) <= maxCanvasPixels
        else {
            return nil
        }

        #if !os(WASI) || !RUNE_BROWSER_ASSETS
        guard let store = SharedFontStoreBox.shared.get() else {
            return nil
        }
        let top = rasterMarginPt * clampedScale
        #endif

        let emPx = emPt * clampedScale
        let marginPx = rasterMarginPt * clampedScale
        let canvasW = Float(pxW)
        let canvasH = Float(pxH)
        let byteLen = Int(pxW) * Int(pxH) * 4

        #if os(WASI) && RUNE_BROWSER_ASSETS
        guard rune_math_canvas(0, pxW, pxH, emPx, nil, 0, nil) != 0 else { return nil }
        defer { _ = rune_math_canvas(3, 0, 0, 0, nil, 0, nil) }
        guard canvasBatches(dl, emPx: emPx, marginPx: marginPx, canvasW: canvasW, canvasH: canvasH, ink: ink,
                            emit: { words in
            words.withUnsafeBufferPointer { data in
                rune_math_canvas(1, 0, 0, 0, data.baseAddress, data.count, nil) != 0
            }
        }) else { return nil }
        // Canvas ImageData is already straight-alpha RGBA.
        var out = [UInt8](repeating: 0, count: byteLen)
        let read = out.withUnsafeMutableBufferPointer { bytes in
            rune_math_canvas(2, 0, 0, 0, nil, 0, bytes.baseAddress)
        }
        guard read != 0 else { return nil }
        #else
        #if canImport(CoreGraphics) && canImport(CoreText)
        guard let premul = rasterizeCoreGraphics(
            dl: dl,
            store: store,
            pxW: Int(pxW),
            pxH: Int(pxH),
            emPx: emPx,
            marginPx: marginPx,
            top: top,
            canvasW: canvasW,
            canvasH: canvasH,
            ink: ink
        ) else {
            return nil
        }
        #else
        guard let premul = rasterizeSoftware(
            dl: dl,
            store: store,
            pxW: Int(pxW),
            pxH: Int(pxH),
            emPx: emPx,
            marginPx: marginPx,
            top: top,
            canvasW: canvasW,
            canvasH: canvasH,
            ink: ink
        ) else {
            return nil
        }
        #endif

        // Unpremultiply premultiplied RGBA8 into straight RGBA8 expected by `Rune.Pixels`.
        var out = [UInt8](repeating: 0, count: byteLen)
        var i = 0
        while i < byteLen {
            let a = premul[i &+ 3]
            if a == 255 {
                out[i] = premul[i]
                out[i &+ 1] = premul[i &+ 1]
                out[i &+ 2] = premul[i &+ 2]
                out[i &+ 3] = 255
            } else if a != 0 {
                let inv = 255.0 / Float(a)
                out[i] = UInt8(min(UInt32((Float(premul[i]) * inv).rounded()), 255))
                out[i &+ 1] = UInt8(min(UInt32((Float(premul[i &+ 1]) * inv).rounded()), 255))
                out[i &+ 2] = UInt8(min(UInt32((Float(premul[i &+ 2]) * inv).rounded()), 255))
                out[i &+ 3] = a
            }
            i &+= 4
        }
        #endif

        let pixels = Pixels()
        pixels.set(width: pxW, height: pxH, rgba: out)
        return Rasterized(
            pixels: pixels,
            widthPt: Float(pxW) / clampedScale,
            heightPt: Float(pxH) / clampedScale,
            baselinePt: rasterMarginPt + dl.height * emPt,
            marginPt: rasterMarginPt,
            byteLen: byteLen
        )
    }

    // MARK: - Apple CoreGraphics + CoreText Backend

    #if canImport(CoreGraphics) && canImport(CoreText)
    private static func rasterizeCoreGraphics(
        dl: MathWire.DisplayList,
        store: FontStore,
        pxW: Int,
        pxH: Int,
        emPx: Float,
        marginPx: Float,
        top: Float,
        canvasW: Float,
        canvasH: Float,
        ink: Color
    ) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: pxW * pxH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let ok: Bool = buf.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: pxW,
                      height: pxH,
                      bitsPerComponent: 8,
                      bytesPerRow: pxW * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }

            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            // Flip to top-left origin, Y downward to match `raster.rs`.
            ctx.translateBy(x: 0, y: CGFloat(pxH))
            ctx.scaleBy(x: 1, y: -1)

            for item in dl.items {
                switch item {
                case .glyph(let x, let y, let gScale, let charCode, let color, let fontName):
                    guard let scalar = Unicode.Scalar(charCode) else { return false }
                    if scalar.properties.isWhitespace { continue }
                    guard let primary = store.resolveFont(fontName) else { return false }
                    let face: ParsedFont
                    let gid: UInt16
                    if let g = primary.mapGlyph(charCode) {
                        face = primary
                        gid = g
                    } else if let fallback = store.fontAt(mainRegularIdx),
                              let g = fallback.mapGlyph(charCode)
                    {
                        face = fallback
                        gid = g
                    } else {
                        return false
                    }

                    let gx = marginPx + x * emPx
                    let gy = top + y * emPx
                    if gx < -emPx * 4.0 || gx > canvasW + emPx * 4.0 || gy < -emPx * 4.0 || gy > canvasH + emPx * 4.0 {
                        continue
                    }
                    let fontPx = min(max(gScale * emPx, 1.0), 512.0)
                    let s = CGFloat(fontPx) / CGFloat(face.unitsPerEm)
                    // CoreText glyph paths are Y-up; negate Y in our Y-down context so `(x, y) -> (gx + s*x, gy - s*y)`.
                    var transform = CGAffineTransform(a: s, b: 0, c: 0, d: -s, tx: CGFloat(gx), ty: CGFloat(gy))
                    guard let path = CTFontCreatePathForGlyph(face.ctFont, CGGlyph(gid), &transform) else {
                        continue
                    }
                    let c = resolveColor(color, defaultInk: ink)
                    ctx.setFillColor(
                        red: CGFloat(c.r) / 255.0,
                        green: CGFloat(c.g) / 255.0,
                        blue: CGFloat(c.b) / 255.0,
                        alpha: CGFloat(c.a) / 255.0
                    )
                    ctx.addPath(path)
                    ctx.fillPath(using: .winding)

                case .line(let x, let y, let width, let thickness, let color, let dashed):
                    let lx = marginPx + x * emPx
                    let lw = width * emPx
                    let lh = max(thickness * emPx, 1.0)
                    let ly = top + y * emPx - lh * 0.5
                    let x0 = max(lx, 0.0)
                    let x1 = min(lx + lw, canvasW)
                    let y0 = max(ly, 0.0)
                    let y1 = min(ly + lh, canvasH)
                    if x1 <= x0 || y1 <= y0 { continue }

                    let c = resolveColor(color, defaultInk: ink)
                    ctx.setFillColor(
                        red: CGFloat(c.r) / 255.0,
                        green: CGFloat(c.g) / 255.0,
                        blue: CGFloat(c.b) / 255.0,
                        alpha: CGFloat(c.a) / 255.0
                    )
                    if dashed {
                        let dash = max(0.18 * emPx, 2.0)
                        let gap = max(0.12 * emPx, 1.5)
                        let period = dash + gap
                        let startK = max(floor((x0 - lx) / period), 0.0)
                        var cx = lx + startK * period
                        for _ in 0..<maxDashes {
                            if cx >= x1 { break }
                            let seg0 = max(cx, x0)
                            let seg1 = min(cx + dash, x1)
                            if seg1 > seg0 {
                                ctx.fill(CGRect(
                                    x: CGFloat(seg0),
                                    y: CGFloat(y0),
                                    width: CGFloat(seg1 - seg0),
                                    height: CGFloat(y1 - y0)
                                ))
                            }
                            cx += period
                        }
                    } else {
                        ctx.fill(CGRect(
                            x: CGFloat(x0),
                            y: CGFloat(y0),
                            width: CGFloat(x1 - x0),
                            height: CGFloat(y1 - y0)
                        ))
                    }

                case .rect(let x, let y, let width, let height, let color):
                    let rx = marginPx + x * emPx
                    let ry = top + y * emPx
                    let rw = width * emPx
                    let rh = height * emPx
                    let x0 = max(rx, 0.0)
                    let y0 = max(ry, 0.0)
                    let x1 = min(rx + rw, canvasW)
                    let y1 = min(ry + rh, canvasH)
                    if x1 > x0 && y1 > y0 {
                        let c = resolveColor(color, defaultInk: ink)
                        ctx.setFillColor(
                            red: CGFloat(c.r) / 255.0,
                            green: CGFloat(c.g) / 255.0,
                            blue: CGFloat(c.b) / 255.0,
                            alpha: CGFloat(c.a) / 255.0
                        )
                        ctx.fill(CGRect(
                            x: CGFloat(x0),
                            y: CGFloat(y0),
                            width: CGFloat(x1 - x0),
                            height: CGFloat(y1 - y0)
                        ))
                    }

                case .path(let x, let y, let fill, let color, let commands):
                    let ox = marginPx + x * emPx
                    let oy = top + y * emPx
                    let path = CGMutablePath()
                    var hasSubpath = false
                    for cmd in commands {
                        switch cmd {
                        case .moveTo(let px, let py):
                            path.move(to: CGPoint(x: CGFloat(ox + px * emPx), y: CGFloat(oy + py * emPx)))
                            hasSubpath = true
                        case .lineTo(let px, let py):
                            if !hasSubpath {
                                path.move(to: CGPoint(x: CGFloat(ox + px * emPx), y: CGFloat(oy + py * emPx)))
                                hasSubpath = true
                            } else {
                                path.addLine(to: CGPoint(x: CGFloat(ox + px * emPx), y: CGFloat(oy + py * emPx)))
                            }
                        case .quadTo(let x1, let y1, let px, let py):
                            if !hasSubpath {
                                path.move(to: CGPoint(x: CGFloat(ox + px * emPx), y: CGFloat(oy + py * emPx)))
                                hasSubpath = true
                            } else {
                                path.addQuadCurve(
                                    to: CGPoint(x: CGFloat(ox + px * emPx), y: CGFloat(oy + py * emPx)),
                                    control: CGPoint(x: CGFloat(ox + x1 * emPx), y: CGFloat(oy + y1 * emPx))
                                )
                            }
                        case .cubicTo(let x1, let y1, let x2, let y2, let px, let py):
                            if !hasSubpath {
                                path.move(to: CGPoint(x: CGFloat(ox + px * emPx), y: CGFloat(oy + py * emPx)))
                                hasSubpath = true
                            } else {
                                path.addCurve(
                                    to: CGPoint(x: CGFloat(ox + px * emPx), y: CGFloat(oy + py * emPx)),
                                    control1: CGPoint(x: CGFloat(ox + x1 * emPx), y: CGFloat(oy + y1 * emPx)),
                                    control2: CGPoint(x: CGFloat(ox + x2 * emPx), y: CGFloat(oy + y2 * emPx))
                                )
                            }
                        case .close:
                            if hasSubpath { path.closeSubpath() }
                        }
                    }
                    guard !path.isEmpty else { continue }
                    let c = resolveColor(color, defaultInk: ink)
                    if fill {
                        ctx.setFillColor(
                            red: CGFloat(c.r) / 255.0,
                            green: CGFloat(c.g) / 255.0,
                            blue: CGFloat(c.b) / 255.0,
                            alpha: CGFloat(c.a) / 255.0
                        )
                        ctx.addPath(path)
                        ctx.fillPath(using: .winding)
                    } else {
                        ctx.setStrokeColor(
                            red: CGFloat(c.r) / 255.0,
                            green: CGFloat(c.g) / 255.0,
                            blue: CGFloat(c.b) / 255.0,
                            alpha: CGFloat(c.a) / 255.0
                        )
                        ctx.setLineWidth(CGFloat(max(0.04 * emPx, 1.0)))
                        ctx.setLineCap(.butt)
                        ctx.setLineJoin(.miter)
                        ctx.setMiterLimit(4.0)
                        ctx.addPath(path)
                        ctx.strokePath()
                    }
                }
            }
            return true
        }
        return ok ? buf : nil
    }
    #endif

    // MARK: - Portable Pure-Swift Software Rasterizer (Linux / Windows / Android / WASI)

    /// Exposes the portable pure-Swift TrueType outline + scanline rasterizer for cross-platform verification.
    internal static func rasterizeSoftwareFallback(
        _ dl: MathWire.DisplayList,
        bodyPt: Float,
        ink: Color,
        scale: Float
    ) -> Rasterized? {
        let emPt = min(max(bodyPt * katexEmRatio, 8.0), 72.0)
        let clampedScale = min(max(scale, 0.5), 3.0)
        guard clampedScale.isFinite else { return nil }
        let logicalW = dl.width * emPt + 2.0 * rasterMarginPt
        let logicalH = (dl.height + dl.depth) * emPt + 2.0 * rasterMarginPt
        guard logicalW.isFinite, logicalH.isFinite,
              logicalW > 0.0, logicalH > 0.0,
              logicalW <= maxLogicalWidth, logicalH <= maxLogicalHeight
        else { return nil }
        let pxW = UInt32(ceil(logicalW * clampedScale))
        let pxH = UInt32(ceil(logicalH * clampedScale))
        guard pxW > 0, pxH > 0,
              pxW <= maxTextureDim, pxH <= maxTextureDim,
              UInt64(pxW) * UInt64(pxH) <= maxCanvasPixels,
              let store = SharedFontStoreBox.shared.get()
        else { return nil }
        let emPx = emPt * clampedScale
        let marginPx = rasterMarginPt * clampedScale
        guard let premul = rasterizeSoftware(
            dl: dl,
            store: store,
            pxW: Int(pxW),
            pxH: Int(pxH),
            emPx: emPx,
            marginPx: marginPx,
            top: marginPx,
            canvasW: Float(pxW),
            canvasH: Float(pxH),
            ink: ink
        ) else { return nil }
        let byteLen = Int(pxW) * Int(pxH) * 4
        var out = [UInt8](repeating: 0, count: byteLen)
        var i = 0
        while i < byteLen {
            let a = premul[i &+ 3]
            if a == 255 {
                out[i] = premul[i]; out[i &+ 1] = premul[i &+ 1]; out[i &+ 2] = premul[i &+ 2]; out[i &+ 3] = 255
            } else if a != 0 {
                let inv = 255.0 / Float(a)
                out[i] = UInt8(min(UInt32((Float(premul[i]) * inv).rounded()), 255))
                out[i &+ 1] = UInt8(min(UInt32((Float(premul[i &+ 1]) * inv).rounded()), 255))
                out[i &+ 2] = UInt8(min(UInt32((Float(premul[i &+ 2]) * inv).rounded()), 255))
                out[i &+ 3] = a
            }
            i &+= 4
        }
        let pixels = Pixels()
        pixels.set(width: pxW, height: pxH, rgba: out)
        return Rasterized(
            pixels: pixels,
            widthPt: Float(pxW) / clampedScale,
            heightPt: Float(pxH) / clampedScale,
            baselinePt: rasterMarginPt + dl.height * emPt,
            marginPt: rasterMarginPt,
            byteLen: byteLen
        )
    }

    private enum OutlineCmd {
        case moveTo(Float, Float)
        case lineTo(Float, Float)
        case quadTo(Float, Float, Float, Float)
        case cubicTo(Float, Float, Float, Float, Float, Float)
        case close
    }

    private struct Edge {
        var x0: Float
        var y0: Float
        var x1: Float
        var y1: Float
        var dir: Int // +1 down, -1 up
    }

    private static func rasterizeSoftware(
        dl: MathWire.DisplayList,
        store: FontStore,
        pxW: Int,
        pxH: Int,
        emPx: Float,
        marginPx: Float,
        top: Float,
        canvasW: Float,
        canvasH: Float,
        ink: Color
    ) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: pxW * pxH * 4)

        let painted = visitOutlines(
            dl, store: store, emPx: emPx, marginPx: marginPx, top: top, canvasW: canvasW, canvasH: canvasH, ink: ink,
            path: { contours, ox, oy, sx, sy, fill, color in
                var edges: [Edge] = []
                let position = { (x: Float, y: Float) in (ox + x * sx, oy + y * sy) }
                for contour in contours {
                    if fill {
                        flattenOutline(commands: contour, transform: position, edges: &edges)
                    } else {
                        strokeOutline(commands: contour, transform: position,
                                      halfWidth: max(0.04 * emPx, 1.0) * 0.5, edges: &edges)
                    }
                }
                if !edges.isEmpty {
                    fillEdges(edges, width: pxW, height: pxH, color: color, buf: &buf)
                }
                return true
            },
            box: { x0, y0, x1, y1, color in
                fillRect(x0: x0, y0: y0, x1: x1, y1: y1, width: pxW, height: pxH, color: color, buf: &buf)
                return true
            }
        )
        return painted ? buf : nil
    }

    /// Browser and native software drawing share glyph lookup, the coordinate
    /// transform, clipping and the dash budget. Both consume trusted local
    /// contours, never raw drawing instructions from a guest.
    private static func visitOutlines(
        _ dl: MathWire.DisplayList, store: FontStore,
        emPx: Float, marginPx: Float, top: Float, canvasW: Float, canvasH: Float, ink: Color,
        path: ([[OutlineCmd]], Float, Float, Float, Float, Bool, MathRGBA8) -> Bool,
        box: (Float, Float, Float, Float, MathRGBA8) -> Bool
    ) -> Bool {
        for item in dl.items {
            switch item {
            case .glyph(let x, let y, let gScale, let charCode, let color, let fontName):
                guard let scalar = Unicode.Scalar(charCode) else { return false }
                if scalar.properties.isWhitespace { continue }
                guard let primary = store.resolveFont(fontName) else { return false }
                let face: ParsedFont
                let gid: UInt16
                if let g = primary.mapGlyph(charCode) {
                    face = primary
                    gid = g
                } else if let fallback = store.fontAt(mainRegularIdx),
                          let g = fallback.mapGlyph(charCode)
                {
                    face = fallback
                    gid = g
                } else {
                    return false
                }
                let gx = marginPx + x * emPx
                let gy = top + y * emPx
                if gx < -emPx * 4.0 || gx > canvasW + emPx * 4.0 || gy < -emPx * 4.0 || gy > canvasH + emPx * 4.0 {
                    continue
                }
                let fontPx = min(max(gScale * emPx, 1.0), 512.0)
                let s = fontPx / Float(face.unitsPerEm)
                let contours = face.glyphOutline(gid: gid)
                if !contours.isEmpty, !path(contours, gx, gy, s, -s, true, resolveColor(color, defaultInk: ink)) {
                    return false
                }

            case .line(let x, let y, let width, let thickness, let color, let dashed):
                let lx = marginPx + x * emPx
                let lw = width * emPx
                let lh = max(thickness * emPx, 1.0)
                let ly = top + y * emPx - lh * 0.5
                let x0 = max(lx, 0.0)
                let x1 = min(lx + lw, canvasW)
                let y0 = max(ly, 0.0)
                let y1 = min(ly + lh, canvasH)
                if x1 <= x0 || y1 <= y0 { continue }
                let c = resolveColor(color, defaultInk: ink)
                if dashed {
                    let dash = max(0.18 * emPx, 2.0)
                    let gap = max(0.12 * emPx, 1.5)
                    let period = dash + gap
                    let startK = max(floor((x0 - lx) / period), 0.0)
                    var cx = lx + startK * period
                    for _ in 0..<maxDashes {
                        if cx >= x1 { break }
                        let seg0 = max(cx, x0)
                        let seg1 = min(cx + dash, x1)
                        if seg1 > seg0 {
                            if !box(seg0, y0, seg1, y1, c) { return false }
                        }
                        cx += period
                    }
                } else {
                    if !box(x0, y0, x1, y1, c) { return false }
                }

            case .rect(let x, let y, let width, let height, let color):
                let rx = marginPx + x * emPx
                let ry = top + y * emPx
                let x0 = max(rx, 0.0)
                let y0 = max(ry, 0.0)
                let x1 = min(rx + width * emPx, canvasW)
                let y1 = min(ry + height * emPx, canvasH)
                if x1 > x0 && y1 > y0 {
                    let c = resolveColor(color, defaultInk: ink)
                    if !box(x0, y0, x1, y1, c) { return false }
                }

            case .path(let x, let y, let fill, let color, let commands):
                let ox = marginPx + x * emPx
                let oy = top + y * emPx
                let converted: [OutlineCmd] = commands.map {
                    switch $0 {
                    case .moveTo(let a, let b): return .moveTo(a, b)
                    case .lineTo(let a, let b): return .lineTo(a, b)
                    case .quadTo(let a, let b, let c, let d): return .quadTo(a, b, c, d)
                    case .cubicTo(let a, let b, let c, let d, let e, let f): return .cubicTo(a, b, c, d, e, f)
                    case .close: return .close
                    }
                }
                let c = resolveColor(color, defaultInk: ink)
                if !path([converted], ox, oy, emPx, emPx, fill, c) { return false }
            }
        }
        return true
    }

    /// Complete paths in 32-bit words for rune-web-math-raster.mjs. Keep one
    /// compound path per glyph so that its counters use the same winding rule.
    internal static func canvasBatches(
        _ dl: MathWire.DisplayList, emPx: Float, marginPx: Float, canvasW: Float, canvasH: Float, ink: Color,
        emit: ([UInt32]) -> Bool
    ) -> Bool {
        guard let store = SharedFontStoreBox.shared.get() else { return false }
        var words: [UInt32] = []
        func flush() -> Bool {
            guard !words.isEmpty else { return true }
            guard emit(words) else { return false }
            words.removeAll(keepingCapacity: true)
            return true
        }
        func rgba(_ color: MathRGBA8) -> UInt32 {
            UInt32(color.r) | (UInt32(color.g) << 8) | (UInt32(color.b) << 16) | (UInt32(color.a) << 24)
        }
        guard visitOutlines(
            dl, store: store, emPx: emPx, marginPx: marginPx, top: marginPx, canvasW: canvasW, canvasH: canvasH, ink: ink,
            path: { contours, ox, oy, sx, sy, fill, color in
                let start = words.count
                func point(_ x: Float, _ y: Float) {
                    words.append((ox + x * sx).bitPattern)
                    words.append((oy + y * sy).bitPattern)
                }
                for contour in contours {
                    for command in contour {
                        switch command {
                        case let .moveTo(x, y):
                            words.append(1)
                            point(x, y)
                        case let .lineTo(x, y):
                            words.append(2)
                            point(x, y)
                        case let .quadTo(x1, y1, x, y):
                            words.append(3)
                            point(x1, y1)
                            point(x, y)
                        case let .cubicTo(x1, y1, x2, y2, x, y):
                            words.append(4)
                            point(x1, y1)
                            point(x2, y2)
                            point(x, y)
                        case .close:
                            words.append(5)
                        }
                    }
                }
                if words.count != start {
                    words.append(fill ? 6 : 7)
                    words.append(rgba(color))
                }
                return words.count < 16_384 || flush()
            },
            box: { x0, y0, x1, y1, color in
                words.append(8)
                words.append(x0.bitPattern)
                words.append(y0.bitPattern)
                words.append((x1 - x0).bitPattern)
                words.append((y1 - y0).bitPattern)
                words.append(rgba(color))
                return words.count < 16_384 || flush()
            }
        ) else { return false }
        return flush()
    }

    private static func addEdge(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, into edges: inout [Edge]) {
        if abs(y1 - y0) < 1e-5 { return }
        if y0 < y1 {
            edges.append(Edge(x0: x0, y0: y0, x1: x1, y1: y1, dir: 1))
        } else {
            edges.append(Edge(x0: x1, y0: y1, x1: x0, y1: y0, dir: -1))
        }
    }

    private static func flattenOutline(
        commands: [OutlineCmd],
        transform: (Float, Float) -> (Float, Float),
        edges: inout [Edge]
    ) {
        var cur = (Float(0), Float(0))
        var start = (Float(0), Float(0))
        var open = false
        for cmd in commands {
            switch cmd {
            case .moveTo(let x, let y):
                if open {
                    addEdge(cur.0, cur.1, start.0, start.1, into: &edges)
                }
                cur = transform(x, y)
                start = cur
                open = true
            case .lineTo(let x, let y):
                let next = transform(x, y)
                if open { addEdge(cur.0, cur.1, next.0, next.1, into: &edges) } else { start = next; open = true }
                cur = next
            case .quadTo(let cx, let cy, let x, let y):
                let c = transform(cx, cy)
                let p = transform(x, y)
                let steps = 8
                var prev = cur
                for i in 1...steps {
                    let t = Float(i) / Float(steps)
                    let u = 1.0 - t
                    let nx = u * u * cur.0 + 2 * u * t * c.0 + t * t * p.0
                    let ny = u * u * cur.1 + 2 * u * t * c.1 + t * t * p.1
                    addEdge(prev.0, prev.1, nx, ny, into: &edges)
                    prev = (nx, ny)
                }
                cur = p
            case .cubicTo(let c1x, let c1y, let c2x, let c2y, let x, let y):
                let c1 = transform(c1x, c1y)
                let c2 = transform(c2x, c2y)
                let p = transform(x, y)
                let steps = 12
                var prev = cur
                for i in 1...steps {
                    let t = Float(i) / Float(steps)
                    let u = 1.0 - t
                    let nx = u*u*u*cur.0 + 3*u*u*t*c1.0 + 3*u*t*t*c2.0 + t*t*t*p.0
                    let ny = u*u*u*cur.1 + 3*u*u*t*c1.1 + 3*u*t*t*c2.1 + t*t*t*p.1
                    addEdge(prev.0, prev.1, nx, ny, into: &edges)
                    prev = (nx, ny)
                }
                cur = p
            case .close:
                if open {
                    addEdge(cur.0, cur.1, start.0, start.1, into: &edges)
                    cur = start
                    open = false
                }
            }
        }
        if open {
            addEdge(cur.0, cur.1, start.0, start.1, into: &edges)
        }
    }

    private static func strokeOutline(
        commands: [OutlineCmd],
        transform: (Float, Float) -> (Float, Float),
        halfWidth: Float,
        edges: inout [Edge]
    ) {
        var polylines: [[(Float, Float)]] = []
        var current: [(Float, Float)] = []
        var cur = (Float(0), Float(0))
        for cmd in commands {
            switch cmd {
            case .moveTo(let x, let y):
                if current.count >= 2 { polylines.append(current) }
                cur = transform(x, y)
                current = [cur]
            case .lineTo(let x, let y):
                let p = transform(x, y)
                current.append(p)
                cur = p
            case .quadTo(let cx, let cy, let x, let y):
                let c = transform(cx, cy), p = transform(x, y)
                for i in 1...8 {
                    let t = Float(i) / 8.0, u = 1.0 - t
                    current.append((u*u*cur.0 + 2*u*t*c.0 + t*t*p.0, u*u*cur.1 + 2*u*t*c.1 + t*t*p.1))
                }
                cur = p
            case .cubicTo(let c1x, let c1y, let c2x, let c2y, let x, let y):
                let c1 = transform(c1x, c1y), c2 = transform(c2x, c2y), p = transform(x, y)
                for i in 1...12 {
                    let t = Float(i) / 12.0, u = 1.0 - t
                    current.append((
                        u*u*u*cur.0 + 3*u*u*t*c1.0 + 3*u*t*t*c2.0 + t*t*t*p.0,
                        u*u*u*cur.1 + 3*u*u*t*c1.1 + 3*u*t*t*c2.1 + t*t*t*p.1
                    ))
                }
                cur = p
            case .close:
                if let first = current.first { current.append(first) }
            }
        }
        if current.count >= 2 { polylines.append(current) }
        for line in polylines {
            for i in 0..<(line.count - 1) {
                let p0 = line[i], p1 = line[i + 1]
                let dx = p1.0 - p0.0, dy = p1.1 - p0.1
                let len = (dx * dx + dy * dy).squareRoot()
                if len < 1e-4 { continue }
                let nx = -dy / len * halfWidth
                let ny = dx / len * halfWidth
                let a = (p0.0 + nx, p0.1 + ny)
                let b = (p1.0 + nx, p1.1 + ny)
                let c = (p1.0 - nx, p1.1 - ny)
                let d = (p0.0 - nx, p0.1 - ny)
                addEdge(a.0, a.1, b.0, b.1, into: &edges)
                addEdge(b.0, b.1, c.0, c.1, into: &edges)
                addEdge(c.0, c.1, d.0, d.1, into: &edges)
                addEdge(d.0, d.1, a.0, a.1, into: &edges)
            }
        }
    }

    private static func fillRect(
        x0: Float, y0: Float, x1: Float, y1: Float,
        width: Int, height: Int, color: MathRGBA8, buf: inout [UInt8]
    ) {
        let minX = max(0, Int(floor(x0)))
        let maxX = min(width - 1, Int(ceil(x1)) - 1)
        let minY = max(0, Int(floor(y0)))
        let maxY = min(height - 1, Int(ceil(y1)) - 1)
        guard minX <= maxX && minY <= maxY else { return }
        for py in minY...maxY {
            let cy = min(y1, Float(py + 1)) - max(y0, Float(py))
            if cy <= 0 { continue }
            for px in minX...maxX {
                let cx = min(x1, Float(px + 1)) - max(x0, Float(px))
                let cov = cx * cy
                if cov > 0 {
                    blendPremul(&buf, offset: (py * width + px) * 4, color: color, cov: cov)
                }
            }
        }
    }

    private static func fillEdges(
        _ edges: [Edge], width: Int, height: Int, color: MathRGBA8, buf: inout [UInt8]
    ) {
        var minYf = Float(height)
        var maxYf = Float(0)
        for e in edges {
            if e.y0 < minYf { minYf = e.y0 }
            if e.y1 > maxYf { maxYf = e.y1 }
        }
        let yStart = max(0, Int(floor(minYf)))
        let yEnd = min(height - 1, Int(ceil(maxYf)) - 1)
        guard yStart <= yEnd else { return }

        let subSamples = 4
        let invSub = 1.0 / Float(subSamples)
        var rowCov = [Float](repeating: 0, count: width)
        var xings: [(x: Float, dir: Int)] = []

        for py in yStart...yEnd {
            for i in 0..<width { rowCov[i] = 0 }
            for s in 0..<subSamples {
                let sy = Float(py) + (Float(s) + 0.5) * invSub
                xings.removeAll(keepingCapacity: true)
                for e in edges {
                    if sy >= e.y0 && sy < e.y1 {
                        let t = (sy - e.y0) / (e.y1 - e.y0)
                        xings.append((e.x0 + t * (e.x1 - e.x0), e.dir))
                    }
                }
                if xings.count < 2 { continue }
                xings.sort { $0.x < $1.x }
                var wind = 0
                var i = 0
                while i + 1 < xings.count {
                    wind += xings[i].dir
                    if wind != 0 {
                        let a = max(0.0, xings[i].x)
                        let b = min(Float(width), xings[i + 1].x)
                        if b > a {
                            let x0 = Int(floor(a))
                            let x1 = min(width - 1, Int(ceil(b)) - 1)
                            if x0 <= x1 {
                                for px in x0...x1 {
                                    let seg = min(b, Float(px + 1)) - max(a, Float(px))
                                    if seg > 0 { rowCov[px] += seg * invSub }
                                }
                            }
                        }
                    }
                    i += 1
                }
            }
            let rowBase = py * width * 4
            for px in 0..<width {
                let cov = min(rowCov[px], 1.0)
                if cov > 0.001 {
                    blendPremul(&buf, offset: rowBase + px * 4, color: color, cov: cov)
                }
            }
        }
    }

    @inline(__always)
    private static func blendPremul(_ buf: inout [UInt8], offset: Int, color: MathRGBA8, cov: Float) {
        let sa = (Float(color.a) / 255.0) * cov
        if sa <= 0 { return }
        let sr = (Float(color.r) / 255.0) * sa
        let sg = (Float(color.g) / 255.0) * sa
        let sb = (Float(color.b) / 255.0) * sa
        let invSa = 1.0 - sa
        let dr = Float(buf[offset]) / 255.0
        let dg = Float(buf[offset + 1]) / 255.0
        let db = Float(buf[offset + 2]) / 255.0
        let da = Float(buf[offset + 3]) / 255.0
        buf[offset] = UInt8(min(max(((sr + dr * invSa) * 255.0).rounded(), 0), 255))
        buf[offset + 1] = UInt8(min(max(((sg + dg * invSa) * 255.0).rounded(), 0), 255))
        buf[offset + 2] = UInt8(min(max(((sb + db * invSa) * 255.0).rounded(), 0), 255))
        buf[offset + 3] = UInt8(min(max(((sa + da * invSa) * 255.0).rounded(), 0), 255))
    }
}

@inline(__always)
private func readBE16(_ b: [UInt8], _ o: Int) -> UInt16 {
    (UInt16(b[o]) << 8) | UInt16(b[o + 1])
}

@inline(__always)
private func readBE32(_ b: [UInt8], _ o: Int) -> UInt32 {
    (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
}

@inline(__always)
private func fourCC(_ s: StaticString) -> UInt32 {
    s.withUTF8Buffer { buf in
        (UInt32(buf[0]) << 24) | (UInt32(buf[1]) << 16) | (UInt32(buf[2]) << 8) | UInt32(buf[3])
    }
}
