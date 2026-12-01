import Testing
import Foundation
@testable import Rune
#if canImport(simd)
import simd
#endif
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("Pass 2 Upstream Sync: Text, Edit, Paint/Render, Image, Media, and GPU")
struct Pass2TextMediaGPURenderTests {

    // MARK: - Synthetic OpenType SFNT / TTC Helpers (`e642c7d9e`)

    private struct SyntheticNameRecord {
        let platformID: UInt16
        let encodingID: UInt16
        let languageID: UInt16
        let nameID: UInt16
        let text: String
    }

    private static func appendU16BE(_ value: UInt16, to out: inout [UInt8]) {
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8(value & 0xFF))
    }

    private static func appendU32BE(_ value: UInt32, to out: inout [UInt8]) {
        out.append(UInt8((value >> 24) & 0xFF))
        out.append(UInt8((value >> 16) & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8(value & 0xFF))
    }

    private static func makeSFNT(records: [SyntheticNameRecord]) -> Data {
        var stringPool: [UInt8] = []
        var encodedRecords: [(SyntheticNameRecord, UInt16, UInt16)] = []
        for rec in records {
            let offset = UInt16(stringPool.count)
            let bytes: [UInt8]
            if rec.platformID == 1 && rec.encodingID == 0 {
                bytes = Array(rec.text.utf8)
            } else {
                var utf16: [UInt8] = []
                for unit in rec.text.utf16 {
                    appendU16BE(unit, to: &utf16)
                }
                bytes = utf16
            }
            stringPool.append(contentsOf: bytes)
            encodedRecords.append((rec, UInt16(bytes.count), offset))
        }

        var nameTable: [UInt8] = []
        let storageOffset = UInt16(6 + encodedRecords.count * 12)
        appendU16BE(0, to: &nameTable) // format 0
        appendU16BE(UInt16(encodedRecords.count), to: &nameTable)
        appendU16BE(storageOffset, to: &nameTable)
        for (rec, len, off) in encodedRecords {
            appendU16BE(rec.platformID, to: &nameTable)
            appendU16BE(rec.encodingID, to: &nameTable)
            appendU16BE(rec.languageID, to: &nameTable)
            appendU16BE(rec.nameID, to: &nameTable)
            appendU16BE(len, to: &nameTable)
            appendU16BE(off, to: &nameTable)
        }
        nameTable.append(contentsOf: stringPool)

        var sfnt: [UInt8] = []
        appendU32BE(0x0001_0000, to: &sfnt) // sfntVersion
        appendU16BE(1, to: &sfnt) // numTables
        appendU16BE(16, to: &sfnt) // searchRange
        appendU16BE(0, to: &sfnt) // entrySelector
        appendU16BE(0, to: &sfnt) // rangeShift
        sfnt.append(contentsOf: Array("name".utf8))
        appendU32BE(0, to: &sfnt) // checksum
        appendU32BE(UInt32(12 + 16), to: &sfnt) // offset = 28
        appendU32BE(UInt32(nameTable.count), to: &sfnt)
        sfnt.append(contentsOf: nameTable)
        return Data(sfnt)
    }

    private static func makeTTC(faces: [[SyntheticNameRecord]]) -> Data {
        var faceBlobs: [Data] = []
        let headerSize = 12 + faces.count * 4
        var offsets: [UInt32] = []
        var cursor = headerSize
        for records in faces {
            // Re-encode SFNT with absolute table offset from start of TTC container.
            let standalone = makeSFNT(records: records)
            var patched = Array(standalone)
            let tableOffset = UInt32(cursor + 28)
            patched[20] = UInt8((tableOffset >> 24) & 0xFF)
            patched[21] = UInt8((tableOffset >> 16) & 0xFF)
            patched[22] = UInt8((tableOffset >> 8) & 0xFF)
            patched[23] = UInt8(tableOffset & 0xFF)
            offsets.append(UInt32(cursor))
            faceBlobs.append(Data(patched))
            cursor += patched.count
        }
        var ttc: [UInt8] = []
        ttc.append(contentsOf: Array("ttcf".utf8))
        appendU16BE(1, to: &ttc)
        appendU16BE(0, to: &ttc)
        appendU32BE(UInt32(faces.count), to: &ttc)
        for off in offsets {
            appendU32BE(off, to: &ttc)
        }
        for blob in faceBlobs {
            ttc.append(contentsOf: blob)
        }
        return Data(ttc)
    }

    // MARK: - 1. Text: OpenType Localized Font Aliases (`e642c7d9e`)

    @Test("OpenType FamilyAliases indexes localized ID 16/21/1 names, guards subfamily ID 1, and handles TTC")
    func openTypeFamilyAliasesResolution() {
        var aliases = FamilyAliases()

        // PingFang SC with en-US + zh-CN ID 1 names.
        let pingFang = Self.makeSFNT(records: [
            SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0409, nameID: 1, text: "PingFang SC"),
            SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0804, nameID: 1, text: "苹方-简"),
        ])
        let pfCanonicals = aliases.recordFontData(pingFang)
        #expect(pfCanonicals == ["PingFang SC"])
        #expect(aliases.resolveCanonical("苹方-简") == "PingFang SC")
        #expect(aliases.resolveCanonical("pingfang sc") == "PingFang SC")

        // ID 16 typographic family present with subfamily-suffixed ID 1 ("Noto Sans Black"):
        // must NOT alias "Noto Sans Black" to "Noto Sans" because ID 1 lacks canonical "Noto Sans".
        let notoBlack = Self.makeSFNT(records: [
            SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0409, nameID: 16, text: "Noto Sans"),
            SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0804, nameID: 16, text: "思源黑体"),
            SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0409, nameID: 1, text: "Noto Sans Black"),
        ])
        let notoCanonicals = aliases.recordFontData(notoBlack)
        #expect(notoCanonicals == ["Noto Sans"])
        #expect(aliases.resolveCanonical("思源黑体") == "Noto Sans")
        #expect(aliases.resolveCanonical("Noto Sans Black") == nil)

        // ID 21 WWS family name aliases cleanly.
        let wwsFont = Self.makeSFNT(records: [
            SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0409, nameID: 16, text: "Work Sans"),
            SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0409, nameID: 21, text: "Work Sans WWS"),
        ])
        aliases.recordFontData(wwsFont)
        #expect(aliases.resolveCanonical("work sans wws") == "Work Sans")

        // TTC container indexes multiple faces.
        let ttc = Self.makeTTC(faces: [
            [
                SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0409, nameID: 1, text: "Hiragino Sans"),
                SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0411, nameID: 1, text: "ヒラギノ角ゴシック"),
            ],
            [
                SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0409, nameID: 1, text: "Hiragino Mincho"),
                SyntheticNameRecord(platformID: 3, encodingID: 1, languageID: 0x0411, nameID: 1, text: "ヒラギノ明朝"),
            ],
        ])
        let ttcCanonicals = aliases.recordFontData(ttc)
        #expect(ttcCanonicals == ["Hiragino Sans", "Hiragino Mincho"])
        #expect(aliases.resolveCanonical("ヒラギノ角ゴシック") == "Hiragino Sans")
        #expect(aliases.resolveCanonical("ヒラギノ明朝") == "Hiragino Mincho")

        // Platform requested alias: succeeds only for a single unambiguous canonical family.
        let recordedSingle = aliases.recordRequested("ChineseUI", addedCanonicalFamilies: ["PingFang SC"])
        #expect(recordedSingle)
        #expect(aliases.resolveCanonical("chineseui") == "PingFang SC")
        let recordedAmbiguous = aliases.recordRequested("AmbiguousUI", addedCanonicalFamilies: ["PingFang SC", "Noto Sans"])
        #expect(!recordedAmbiguous)
        #expect(aliases.resolveCanonical("AmbiguousUI") == nil)

        // Scoped FontFamiliesRegistry + TextSystem integration.
        let resolved: String? = FontFamiliesRegistry.withFonts([pingFang], sans: "苹方-简", mono: "") {
            FontFamiliesRegistry.resolveFamilyName("苹方-简")
        }
        #expect(resolved == "PingFang SC")
    }

    // MARK: - 2. Text & Edit Bounds, Elision, MaskCache, Icons, Word Motion (`46dfcd834`, `7ab84d67d`, `eeb2a18f3`)

    @Test("TextElision.inlineBoxes shifts boxes at or past empty cut (head == tail < contentLength) past 3-byte ellipsis")
    func textElisionEmptyCutInlineBoxes() {
        let box = InlineBox(width: 12, height: 12)
        // Empty cut at byte 4 inside a 10-byte string: boxes at 4 and 8 shift by +3 bytes ("…" is 3 UTF-8 bytes).
        let emptyCut = TextElision(head: 4, tail: 4)
        let runs = [
            InlineBoxRun(offset: 1, box: box),
            InlineBoxRun(offset: 4, box: box),
            InlineBoxRun(offset: 8, box: box),
        ]
        let mapped = emptyCut.inlineBoxes(runs, contentLength: 10)
        #expect(mapped.map(\.offset) == [1, 7, 11])

        // No-op cut at end (head == tail == contentLength) leaves offsets unchanged.
        let noCut = TextElision(head: 10, tail: 10)
        #expect(noCut.inlineBoxes(runs, contentLength: 10).map(\.offset) == [1, 4, 8])

        // Non-empty cut drops boxes inside head..<tail and shifts boxes at >= tail.
        let middleCut = TextElision(head: 2, tail: 6)
        let middleMapped = middleCut.inlineBoxes(runs, contentLength: 10)
        #expect(middleMapped.map(\.offset) == [1, 7])
    }

    @Test("TextSystem colorGlyph(0), GaneshIcon oversized guard, and MaskCache corrupt table validation")
    func textBoundsAndCacheValidation() {
        let ts = TextSystem()
        #expect(ts.colorGlyphOpt(0) == nil)
        let emptyGlyph = ts.colorGlyphOrEmpty(0)
        #expect(emptyGlyph == .empty)
        #expect(emptyGlyph.rgba.isEmpty)
        #expect(emptyGlyph.pixelSize == .zero)

        // GaneshIcon / TextSystem icon coverage rejects <= 0 and > 8192 px without allocating huge buffers.
        let icon = SVGIcon(paths: ["M0 0 L10 10 Z"])
        #expect(IconSwapRegistry.iconCoverageAt(icon: icon, pixelSize: 0).isEmpty)
        #expect(IconSwapRegistry.iconCoverageAt(icon: icon, pixelSize: GaneshIcon.maxIconPx + 1).isEmpty)
        #expect(IconSwapRegistry.iconCoveragePlaced(icon: icon, pixelSize: GaneshIcon.maxIconPx + 100, origin: .zero).isEmpty)

        // MaskCache rejects corrupt entry counts that overflow tableEnd.
        var badCount: [UInt8] = Array("RUNEMSK1".utf8)
        func appendLE32(_ v: UInt32, to arr: inout [UInt8]) {
            arr.append(UInt8(v & 0xFF))
            arr.append(UInt8((v >> 8) & 0xFF))
            arr.append(UInt8((v >> 16) & 0xFF))
            arr.append(UInt8((v >> 24) & 0xFF))
        }
        func appendLE64(_ v: UInt64, to arr: inout [UInt8]) {
            for shift in stride(from: 0, to: 64, by: 8) {
                arr.append(UInt8((v >> shift) & 0xFF))
            }
        }
        appendLE32(MaskCache.format, to: &badCount)
        appendLE64(1, to: &badCount) // stamp
        appendLE32(UInt32.max, to: &badCount) // bogus count -> overflow/past EOF
        #expect(MaskCache.decode(badCount, stamp: 1) == nil)
    }

    @Test("TextEdit clamps stale multi-carets, drops extra carets on pill/rich paste, floors secure mid-char index, and validates history")
    func editSoundnessAndPerfFixes() {
        // 1. Stale extra carets clamped safely to UTF-8 scalar boundary when text is shorter/multi-byte.
        var edit = TextEdit("hé") // 3 UTF-8 bytes: 'h'(0), 'é'(1..3)
        edit.applyMultiReplace(
            [(primary: true, range: (2, 2), text: "!"), (primary: false, range: (11, 11), text: "?")],
            kind: .other
        )
        #expect(edit.text.contains("!"))
        #expect(edit.text.contains("?"))
        #expect(edit.cursor <= edit.text.utf8.count)

        // 2. replaceWithPill drops extra carets.
        var richEdit = TextEdit("alpha beta gamma").rich(true)
        _ = richEdit.addCaret(10)
        #expect(!richEdit.extraCarets.isEmpty)
        richEdit.replaceWithPill(range: 0..<5, id: "p1", label: "Alpha")
        #expect(richEdit.extraCarets.isEmpty)

        // 3. pasteHTML drops extra carets.
        var pasteEdit = TextEdit("one two").rich(true)
        _ = pasteEdit.addCaret(5)
        #expect(!pasteEdit.extraCarets.isEmpty)
        pasteEdit.pasteHTML("<b>bold</b>", plain: "bold")
        #expect(pasteEdit.extraCarets.isEmpty)

        // 4. Secure field displayIndex floors mid-char UTF-8 byte offsets instead of trapping (`•` is 3 UTF-8 bytes).
        var secure = TextEdit("a😀b") // 'a'(0), '😀'(1..5), 'b'(5)
        secure.isSecure = true
        #expect(secure.displayIndex(forUTF8Offset: 0) == 0)
        #expect(secure.displayIndex(forUTF8Offset: 2) == 3) // mid-'😀' floors to 1 bullet (3 UTF-8 bytes)
        #expect(secure.displayIndex(forUTF8Offset: 4) == 3)
        #expect(secure.displayIndex(forUTF8Offset: 5) == 6) // 2 bullets (6 UTF-8 bytes)

        // 5. History metadata rejects soft-break indices exceeding UInt32.max.
        let badMeta: [String: Any] = [
            "a": 0,
            "f": 0,
            "m": [Any](),
            "k": [Any](),
            "s": [UInt64(UInt32.max) + 1],
        ]
        #expect(TextEdit.historyMetaFrom(badMeta) == nil)

        // 6. Word motion over 100k spaces finishes cleanly and matches boundaries.
        let spaces = String(repeating: " ", count: 100_000) + "end"
        #expect(nextWordIn(spaces, from: 0, platform: .mac) == spaces.utf8.count)
        #expect(prevWordIn(spaces, from: spaces.utf8.count) == 100_000)
    }

    // MARK: - 3. Paint & Render (`b21a08132`, `59471bc8e`, `d248a58a7`, `5cbe0f9c7`, `eeb2a18f3`, `b5d991dda`)

    @Test("PixelSnap 1/64 px quantization, icon/inline image snapping, hairline stability, and relative shadow bands")
    func paintQuantizationAndSnapping() {
        // Quantization keeps offsets on exact 1/64 px grid.
        #expect(PixelSnap.quantizePx(1.5) == 1.5)
        #expect(PixelSnap.quantizePx(1.0 / 3.0) == (Float(1.0 / 3.0) * 64.0).rounded() / 64.0)

        // Rigid translation invariance for iconOnGrid and onGridQuantized across integer scroll shifts.
        let baseRigid: Float = 10.25
        let baseIcon = PixelSnap.iconOnGrid(lo: 24.4 + baseRigid, span: 16.0, exact: 16.0, rigid: baseRigid)
        for shift in [1, 17, 512, 4096] {
            let s = Float(shift)
            let movedIcon = PixelSnap.iconOnGrid(
                lo: 24.4 + baseRigid + s,
                span: 16.0,
                exact: 16.0,
                rigid: baseRigid + s
            )
            #expect(movedIcon - baseIcon == s)

            let baseGrid = PixelSnap.onGridQuantized(13.3 + baseRigid, rigid: baseRigid)
            let movedGrid = PixelSnap.onGridQuantized(13.3 + baseRigid + s, rigid: baseRigid + s)
            #expect(movedGrid - baseGrid == s)
        }

        // Inline image snapping: near-1:1 resting snaps to exact native texels and integer origin.
        let resting = PixelSnap.inlineImageRect(
            at: SIMD2(10.3, 20.6),
            drawn: SIMD2(32.02, 32.02),
            size: SIMD2(32.0, 32.0),
            resting: true
        )
        #expect(resting.z == 32.0 && resting.w == 32.0)
        #expect(resting.x == floor(resting.x) && resting.y == floor(resting.y))

        // Moving image keeps continuous sub-pixel placement.
        let moving = PixelSnap.inlineImageRect(
            at: SIMD2(10.3, 20.6),
            drawn: SIMD2(32.02, 32.02),
            size: SIMD2(32.0, 32.0),
            resting: false
        )
        #expect(abs(moving.z - 32.02) < 1e-4)

        // Hairline snap width invariance across whole-pixel translations at fractional scales (4/3, 5/3).
        for scale in [Float(4.0 / 3.0), Float(5.0 / 3.0)] {
            let base = snapHairlineRect(
                SIMD4(0, 10, 100, 11),
                exact: SIMD4(0, 10, 100, 10 + 1.0 * scale)
            )
            let shifted = snapHairlineRect(
                SIMD4(0, 2010, 100, 2011),
                exact: SIMD4(0, 2010, 100, 2010 + 1.0 * scale)
            )
            #expect((base.edges.w - base.edges.y) == (shifted.edges.w - shifted.edges.y))
            #expect(base.alpha == shifted.alpha)
        }

        // Relative shadow bands produce identical uv slices across large world-coordinate binades.
        var instNear = RenderInstance()
        instNear.rect = SIMD4(10, 20, 300, 200)
        instNear.params = SIMD4(0, 0, 8, 0)
        var instFar = instNear
        instFar.rect = SIMD4(10_010, 20_020, 300, 200)

        let casterRel = SIMD4<Float>(0, -4, 300, 200)
        var nearOut: [RenderInstance] = []
        var nearMarks: [UInt32] = []
        PaintBands.pushShadowRel(into: &nearOut, marks: &nearMarks, inst: instNear, casterRel: casterRel, radii: .zero)

        var farOut: [RenderInstance] = []
        var farMarks: [UInt32] = []
        PaintBands.pushShadowRel(into: &farOut, marks: &farMarks, inst: instFar, casterRel: casterRel, radii: .zero)

        #expect(nearOut.count == 4 && farOut.count == 4)
        for i in 0..<4 {
            #expect(nearOut[i].uv == farOut[i].uv)
        }
    }

    @Test("RetainedLabelDraws translationDelta handles whole-pixel X+Y shifts and rejects fractional/unsafe/empty translated shifts")
    func retainedLabelDrawsTranslationDelta() {
        let visible = SIMD4<Float>(0, 0, 800, 600)
        let bounds = SIMD4<Float>(20, 30, 120, 50)
        let sample = RetainedLabelDraws.Draw(
            instance: RenderInstance(
                rect: SIMD4(20, 30, 12, 16),
                radii: .zero,
                fill: SIMD4(1, 1, 1, 1),
                border: .zero,
                params: SIMD4(0, KIND_GLYPH, 0, 1),
                uv: SIMD4(0, 0, 0.1, 0.1),
                clip: visible,
                fade: .zero
            ),
            page: 0
        )
        let delta = RetainedLabelDraws.translationDelta(
            from: SIMD2(10, 20),
            to: SIMD2(45, 80),
            bounds: bounds,
            draws: [sample],
            visible: visible
        )
        #expect(delta == SIMD2<Float>(35, 60))

        // Empty entries match only at exact recorded origin (`64e388254`).
        let emptySame = RetainedLabelDraws.translationDelta(
            from: SIMD2(10, 20),
            to: SIMD2(10, 20),
            bounds: bounds,
            draws: [],
            visible: visible
        )
        #expect(emptySame == SIMD2<Float>(0, 0))
        let emptyMoved = RetainedLabelDraws.translationDelta(
            from: SIMD2(10, 20),
            to: SIMD2(45, 80),
            bounds: bounds,
            draws: [],
            visible: visible
        )
        #expect(emptyMoved == nil)

        // Fractional shift rejected.
        let frac = RetainedLabelDraws.translationDelta(
            from: SIMD2(10, 20),
            to: SIMD2(10.5, 20),
            bounds: bounds,
            draws: [sample],
            visible: visible
        )
        #expect(frac == nil)
    }

    @Test("LayerPlanner hides unclosed scopes, skips empty layers, falls back inline past maxTarget, and CpuBoot handles short drift/nested pool")
    func renderLayerAndCpuBootSafety() {
        // Unclosed outer layer hides both outer and completed inner layer (`b5d991dda`).
        let outer = LayerPlanScope(
            begin: 0, end: 0, parent: nil,
            edges: SIMD4(0, 0, 100, 100), vis: SIMD4(0, 0, 100, 100)
        )
        let inner = LayerPlanScope(
            begin: 1, end: 3, parent: 0,
            edges: SIMD4(10, 10, 50, 50), vis: SIMD4(10, 10, 50, 50)
        )
        var plan = [outer, inner]
        var open = [0]
        LayerPlannerConstants.hideUnclosed(plan: &plan, open: &open, instanceCount: 6)
        #expect(open.isEmpty)
        #expect(plan[0].end == 5)
        #expect(plan[0].planned == .hidden)
        #expect(plan[1].planned == .hidden)

        // Empty layer skipped; layer exceeding maxTarget falls back to .inline (`b5d991dda`).
        let emptyLayer = LayerPlanScope(
            begin: 0, end: 1, parent: nil,
            edges: .zero, vis: .zero
        )
        let hugeLayer = LayerPlanScope(
            begin: 2, end: 3, parent: nil,
            edges: SIMD4(0, 0, 2048, 2048), vis: SIMD4(0, 0, 2048, 2048),
            opacity: 0.5
        )
        var planner = LayerPlanner()
        let pools = LayerPoolSnapshot<LayerHeld>()
        planner.decide(
            plan: [emptyLayer, hugeLayer],
            pools: pools,
            budget: 64 * 1024 * 1024,
            isolate: true,
            maxDim: 4096,
            maxTarget: 512
        )
        #expect(planner.dispositions == [.skip, .inline])

        // CpuBootDriftMeter treats truncated buffers as zero without trapping.
        let shortPixels = CpuBootPixels.bgra([255, 0, 0, 255], width: 4, height: 4, stride: 16)
        let zeroPixels = CpuBootPixels.bgra([UInt8](repeating: 0, count: 64), width: 4, height: 4, stride: 16)
        let drift = CpuBootDriftMeter.drift(shortPixels, zeroPixels)
        #expect(drift.pixels == 16)
        #expect(drift.differ == 1)
        #expect(drift.max == 255)

        // CpuBootPool nested run executes in place without deadlock.
        let pool = CpuBootPool(threads: 2)
        let lock = NSLock()
        nonisolated(unsafe) var innerRan = 0
        pool.run(extra: 1) {
            pool.run(extra: 1) {
                lock.withLock { innerRan += 1 }
            }
        }
        #expect(lock.withLock { innerRan } >= 1)
    }

    // MARK: - 4. Image (`5a228fe80`, `c8220e45f`)

    @Test("ImageSVGSecurity rejects >256B entity names and overflowing layer bounds; AvifLimits checks compatible brands")
    func imageSecurityAndAvifBrands() {
        // >256-byte entity reference name refused.
        let longName = String(repeating: "a", count: 257)
        let maliciousSVG = "<!DOCTYPE svg [<!ENTITY x \"ok\">]><svg>&\(longName);</svg>"
        #expect(ImageSVGSecurity.svgExceedsDepth(maliciousSVG))

        // Numeric character references remain valid.
        let numericSVG = "<!DOCTYPE svg [<!ENTITY x \"ok\">]><svg>&#x1F600;</svg>"
        #expect(!ImageSVGSecurity.svgExceedsDepth(numericSVG))

        // Layer bounds checked against Int32/UInt32 overflow and non-finite floats.
        let validBounds = ImageSVGSecurity.checkedLayerBounds(x: 10, y: 20, width: 100, height: 50, pad: 4)
        #expect(validBounds?.x == 6 && validBounds?.y == 16 && validBounds?.width == 108 && validBounds?.height == 58)
        #expect(ImageSVGSecurity.checkedLayerBounds(x: Float(Int32.min), y: 0, width: 10, height: 10, pad: 1) == nil)
        #expect(ImageSVGSecurity.checkedLayerBounds(x: .nan, y: 0, width: 10, height: 10, pad: 0) == nil)
        #expect(ImageSVGSecurity.checkedLayerBounds(x: 0, y: 0, width: 0, height: 10, pad: 0) == nil)

        // AVIF ftyp recognition checks compatible brands and prefers `avis` over `avif`.
        func makeFtyp(major: String, compatible: [String]) -> [UInt8] {
            let size = UInt32(16 + compatible.count * 4)
            var out: [UInt8] = []
            Self.appendU32BE(size, to: &out)
            out.append(contentsOf: Array("ftyp".utf8))
            out.append(contentsOf: Array(major.utf8))
            Self.appendU32BE(0, to: &out)
            for brand in compatible {
                out.append(contentsOf: Array(brand.utf8))
            }
            return out
        }
        let mif1Avif = makeFtyp(major: "mif1", compatible: ["miaf", "avif"])
        #expect(AvifLimits.ftypBrand(mif1Avif) == .still)
        #expect(AvifLimits.isAvif(Data(mif1Avif)))

        let avifWithAvis = makeFtyp(major: "avif", compatible: ["mif1", "avis"])
        #expect(AvifLimits.ftypBrand(avifWithAvis) == .sequence)

        let nonAvif = makeFtyp(major: "isom", compatible: ["mp41", "avc1"])
        #expect(AvifLimits.ftypBrand(nonAvif) == nil)
        #expect(!AvifLimits.isAvif(Data(nonAvif)))
    }

    @Test("Pixels.replace drops mismatched byte lengths without advancing generation; StreamAnimationWorker spawn-failure does not deadlock")
    func pixelsBoundsAndAnimationSpawnFailure() {
        let pixels = Pixels()
        let initialGen = pixels.generation

        // Valid 2x2 frame (16 bytes).
        _ = pixels.replace(width: 2, height: 2, rgba: [UInt8](repeating: 255, count: 16))
        let validGen = pixels.generation
        #expect(validGen > initialGen)
        #expect(pixels.size == (2, 2))

        // Too-short (12 bytes) and overlong (20 bytes) frames are dropped without changing state or generation.
        _ = pixels.replace(width: 2, height: 2, rgba: [UInt8](repeating: 1, count: 12))
        #expect(pixels.generation == validGen)
        _ = pixels.replace(width: 2, height: 2, rgba: [UInt8](repeating: 2, count: 20))
        #expect(pixels.generation == validGen)

        // StreamAnimationWorker spawn-failure path does not deadlock when draining stale queue.
        let stream = StreamAnimationMotion(
            format: .gif,
            encodedBytes: Data(),
            maxPx: nil,
            limits: .new(),
            iccTransform: nil,
            ends: [0.1, 0.2],
            plays: nil
        )
        StreamAnimationWorker.enqueueWith(stream: stream, generation: 1) { false }
    }

    // MARK: - 5. Media (`3462ac124`, `7dc84dbc0`)

    private final class MockDropAudioState: @unchecked Sendable {
        let lock = NSLock()
        let cond = NSCondition()
        var latency: UInt64 = 480
        var failNextWriteWithLoss: Bool = false
        var writes: Int = 0
        var deviceDropped: Bool = false

        func waitForWrites(_ target: Int, timeout: Double = 3.0) -> Bool {
            cond.lock()
            defer { cond.unlock() }
            let deadline = Date().addingTimeInterval(timeout)
            while lock.withLock({ writes }) < target {
                if !cond.wait(until: deadline) { return false }
            }
            return true
        }

        func waitForDeviceDrop(timeout: Double = 3.0) -> Bool {
            cond.lock()
            defer { cond.unlock() }
            let deadline = Date().addingTimeInterval(timeout)
            while !lock.withLock({ deviceDropped }) {
                if !cond.wait(until: deadline) { return false }
            }
            return true
        }
    }

    private final class MockDropAudioDevice: AudioSinkDevice, @unchecked Sendable {
        let backend: AudioBackend = .silent
        let state: MockDropAudioState

        init(state: MockDropAudioState) {
            self.state = state
        }

        func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
            let shouldLose: Bool = state.lock.withLock {
                if state.failNextWriteWithLoss { return true }
                state.writes += 1
                return false
            }
            if shouldLose {
                return .failure(.lost("unplugged"))
            }
            state.cond.lock()
            state.cond.broadcast()
            state.cond.unlock()
            return .success(pcm.count)
        }

        func latencyFrames() -> Result<UInt64, AudioSinkError> {
            .success(state.lock.withLock { state.latency })
        }

        func flush() -> Result<Void, AudioSinkError> { .success(()) }

        deinit {
            state.lock.withLock { state.deviceDropped = true }
            state.cond.lock()
            state.cond.broadcast()
            state.cond.unlock()
        }
    }

    @Test("Dropping the last AudioOutput inside its own waker callback exits worker without self-join deadlock")
    func audioOutputSelfDropInsideWaker() throws {
        #if !os(WASI)
        // Case 1: Ended callback drops sole remaining AudioOutput on worker thread.
        do {
            let state = MockDropAudioState()
            let spec = AudioOutputSpec(format: .i16, sampleRate: 48_000, channels: 2, bufferDurationSeconds: 0.2)
            var audio: AudioOutput? = try AudioOutput.fromDevice(
                spec,
                device: MockDropAudioDevice(state: state),
                clock: { 0.0 }
            )
            let slotLock = NSLock()
            nonisolated(unsafe) var slot: AudioOutput? = nil
            audio?.setWaker(Waker {
                let toDrop: AudioOutput? = slotLock.withLock {
                    if let cur = slot, cur.state == .ended {
                        slot = nil
                        return cur
                    }
                    return nil
                }
                _ = toDrop
            })
            _ = audio?.pushI16([Int16](repeating: 1, count: 480 * 2))
            audio?.play()
            audio?.finish()
            #expect(state.waitForWrites(1))
            slotLock.withLock { slot = audio }
            audio = nil
            state.lock.withLock { state.latency = 0 }

            #expect(state.waitForDeviceDrop(timeout: 3.0))
            #expect(slotLock.withLock { slot == nil })
        }

        // Case 2: DeviceLost callback drops sole remaining AudioOutput on worker thread.
        do {
            let state = MockDropAudioState()
            state.failNextWriteWithLoss = true
            let spec = AudioOutputSpec(format: .i16, sampleRate: 48_000, channels: 2, bufferDurationSeconds: 0.2)
            var audio: AudioOutput? = try AudioOutput.fromDevice(
                spec,
                device: MockDropAudioDevice(state: state),
                clock: { 0.0 }
            )
            let slotLock = NSLock()
            nonisolated(unsafe) var slot: AudioOutput? = nil
            audio?.setWaker(Waker {
                let dropped: AudioOutput? = slotLock.withLock {
                    let cur = slot
                    slot = nil
                    return cur
                }
                _ = dropped
            })
            slotLock.withLock { slot = audio }
            _ = audio?.pushI16([Int16](repeating: 1, count: 480 * 2))
            audio?.play()
            audio = nil

            #expect(state.waitForDeviceDrop(timeout: 3.0))
            #expect(slotLock.withLock { slot == nil })
        }
        #endif
    }

    @Test("Media rate clamping, Windows Anchor/aperture/NV12 bounds, ByteFrame.synthetic clamping, and degraded completion worker")
    func mediaBoundsAndClamping() {
        // VideoPlayer & VideoPhases.Machine clamp positive finite speeds to 0.01...64.0.
        let player = VideoPlayer(source: .synthetic(pattern: .colorBars, width: 16, height: 16, fps: 30, durationSeconds: 2.0))
        player.setRate(0.0001)
        #expect(player.rate == 0.01)
        player.setRate(500.0)
        #expect(player.rate == 64.0)
        player.setRate(-2.0)
        #expect(player.rate == 64.0)
        player.setRate(.nan)
        #expect(player.rate == 64.0)

        var machine = VideoPhases.Machine()
        _ = machine.apply(.setRate(0.0005), at: 0)
        #expect(machine.rate == 0.01)
        _ = machine.apply(.setRate(128.0), at: 0)
        #expect(machine.rate == 64.0)
        _ = machine.apply(.setRate(0.0), at: 0)
        #expect(machine.rate == 64.0)

        // WindowsVideoState.Anchor overflow/non-positive safety.
        let at: Double = 100.0
        let normal = WindowsVideoState.Anchor(at: at, pos: 2.0, rate: 2.0)
        #expect(abs(normal.when(5.0) - 101.5) < 1e-9)
        for badRate in [1e-22, 0.0, -1.0, Double.nan, Double.infinity, -Double.infinity] {
            let anchor = WindowsVideoState.Anchor(at: at, pos: 1.0, rate: badRate)
            for pos in [0.0, 2.0, -1e20, 1e20, Double.nan, Double.infinity, -Double.infinity] {
                #expect(anchor.when(pos).isFinite)
            }
        }
        let unitAnchor = WindowsVideoState.Anchor(at: at, pos: 1.0, rate: 1.0)
        #expect(unitAnchor.when(.nan) == at)
        #expect(unitAnchor.when(.infinity) == at)
        #expect(unitAnchor.when(-1e20) == at)

        // WindowsVideoState.clampAperture clamps offsets without underflow.
        #expect(WindowsVideoState.clampAperture(coded: (1920, 1088), offsetX: 0, offsetY: 0, width: 1920, height: 1080) == (0, 0, 1920, 1080))
        #expect(WindowsVideoState.clampAperture(coded: (640, 480), offsetX: 2000, offsetY: 3000, width: 640, height: 480) == (638, 478, 2, 2))
        #expect(WindowsVideoState.clampAperture(coded: (641, 481), offsetX: 640, offsetY: 480, width: 1, height: 1) == (638, 478, 2, 2))
        #expect(WindowsVideoState.clampAperture(coded: (2, 2), offsetX: .max, offsetY: .max, width: .max, height: .max) == (0, 0, 2, 2))
        #expect(WindowsVideoState.clampAperture(coded: (640, 480), offsetX: -12, offsetY: -8, width: 320, height: 240) == (0, 0, 320, 240))
        #expect(WindowsVideoState.clampAperture(coded: (640, 480), offsetX: 0, offsetY: 0, width: 0, height: 480) == (0, 0, 640, 480))

        // WindowsVideoState.nv12LumaRows checks pitch, even crop, and byte length.
        #expect(WindowsVideoState.nv12LumaRows(pitch: 1920, avail: 1920 * 1080 * 3 / 2, codedHeight: 1088, crop: (0, 0, 1920, 1080)) == 1080)
        #expect(WindowsVideoState.nv12LumaRows(pitch: 1920, avail: 1920 * 1088 * 3 / 2, codedHeight: 1088, crop: (0, 0, 1920, 1080)) == 1088)
        #expect(WindowsVideoState.nv12LumaRows(pitch: 640, avail: 640 * 480, codedHeight: 480, crop: (0, 0, 640, 480)) == nil)
        #expect(WindowsVideoState.nv12LumaRows(pitch: 320, avail: 1_000_000, codedHeight: 480, crop: (0, 0, 640, 480)) == nil)
        #expect(WindowsVideoState.nv12LumaRows(pitch: 0, avail: 1_000_000, codedHeight: 480, crop: (0, 0, 640, 480)) == nil)
        #expect(WindowsVideoState.nv12LumaRows(pitch: -640, avail: 1_000_000, codedHeight: 480, crop: (0, 0, 640, 480)) == nil)
        #expect(WindowsVideoState.maxEmptyStillReads == 64)
        #expect(WindowsVideoState.wasapiStartupTimeoutSeconds == 0.75)

        // ByteFrame.synthetic clamps 0, odd, and oversized dimensions to even 2...16_384.
        let zeroFrame = ByteFrame.synthetic(width: 0, height: 0, index: 0)
        #expect(zeroFrame.width == 2 && zeroFrame.height == 2)
        let oddFrame = ByteFrame.synthetic(width: 15, height: 13, index: 0)
        #expect(oddFrame.width == 14 && oddFrame.height == 12)
        let wideFrame = ByteFrame.synthetic(width: 70_000, height: 2, index: UInt64.max)
        #expect(wideFrame.width == 16_384 && wideFrame.height == 2)

        // Degraded SurfaceCompletionWorker stops/wakes cleanly without blocking.
        let degraded = SurfaceCompletionWorker.degradedStopped()
        degraded.wake()
        #expect(degraded.wakeHandle.isStopped)
        #expect(degraded.wakeHandle.waitStopped(timeoutSeconds: 0.5))
        degraded.stop()
    }

    // MARK: - 6. GPU (`ed8e5d46b`, `c0111a857`, `c9a418d3e`)

    @Test("MetalCommandRetirementQueue reap frees keep lists without running callbacks; poll/submit runs callbacks once")
    func metalReapVsRetireNoCallbackReentrancy() {
        let queue = MetalCommandRetirementQueue()
        let resource = MetalResourceUseCounter()
        let callerLock = NSLock()
        let ranLock = NSLock()
        nonisolated(unsafe) var ranCount = 0
        nonisolated(unsafe) var reentered = false

        let serial = queue.submit(keep: [resource])
        #expect(resource.activeCount == 1)

        queue.onSubmittedWorkDone {
            if !callerLock.try() {
                ranLock.withLock { reentered = true }
            } else {
                callerLock.unlock()
            }
            ranLock.withLock { ranCount += 1 }
        }

        queue.markCompleted(serial)
        #expect(queue.pendingCount == 1)

        // Simulate Queue.writeBuffer / writeTexture while holding callerLock:
        // writeIdle reaps completed work without invoking callbacks, so callerLock never deadlocks.
        var wroteInPlace = false
        callerLock.withLock {
            wroteInPlace = queue.writeIdle(resource: resource) {
                // In-place write executes safely.
            }
            #expect(ranLock.withLock { ranCount } == 0)
        }
        #expect(wroteInPlace)
        #expect(resource.activeCount == 0)
        #expect(queue.pendingCount == 0)
        #expect(queue.queuedCallbackCount == 1)

        // Device.poll runs the queued callback exactly once.
        queue.poll()
        #expect(ranLock.withLock { ranCount } == 1)
        #expect(ranLock.withLock { !reentered })
        #expect(queue.queuedCallbackCount == 0)
    }

    @Test("GPU timestamp counter-set check, raw texture clamping, staging math bounds, and immediates 4KB cap")
    func gpuLimitsStagingAndImmediates() {
        // Timestamp queries require BOTH stage-boundary sampling AND "timestamp" counter set.
        #expect(!MetalTimestampSupport.isSupported(stageBoundary: true, counterSetNames: ["stageUtilization"]))
        #expect(!MetalTimestampSupport.isSupported(stageBoundary: false, counterSetNames: ["timestamp"]))
        #expect(MetalTimestampSupport.isSupported(stageBoundary: true, counterSetNames: ["stageUtilization", "timestamp"]))

        // textureFromRaw clamps 0 mips & 0 layers to 1; viewRange never underflows.
        let rawMeta = MetalRawTextureMetadata(width: 4, height: 4, depthOrArrayLayers: 0, mipLevelCount: 0)
        #expect(rawMeta.mips == 1 && rawMeta.layers == 1)
        let view = rawMeta.viewRange()
        #expect(view == LazyTextureInit.SubresourceRange(baseMip: 0, mips: 1, baseLayer: 0, layers: 1))
        let clampedView = rawMeta.viewRange(baseMipLevel: 5, mipLevelCount: nil, baseArrayLayer: 5, arrayLayerCount: nil)
        #expect(clampedView.mips == 1 && clampedView.layers == 1)

        // Staging math: saturating paddedRowBytes, safe unpadRows, saturating GrowBuffer, rect validation.
        let align = GpuStagingMath.copyBytesPerRowAlignment
        let maxAligned = (UInt32.max / align) * align
        #expect(GpuStagingMath.paddedRowBytes(width: UInt32.max, bytesPerPixel: 4) == maxAligned)
        #expect(GpuStagingMath.paddedRowBytes(width: 64, bytesPerPixel: 4) == 256)

        let padded: [UInt8] = [1, 2, 3, 4, 9, 9, 9, 9, 5, 6]
        #expect(GpuStagingMath.unpadRows(padded, rowBytes: 4, height: 3, paddedRow: 8) == [1, 2, 3, 4])
        #expect(GpuStagingMath.unpadRows(padded, rowBytes: Int.max, height: 2, paddedRow: 8).isEmpty)

        let hugeCount = (Int.max >> 1) + 2
        #expect(GpuStagingMath.growCapacity(for: hugeCount) == hugeCount)
        #expect(GpuStagingMath.growBufferByteSize(capacity: Int.max, stride: 16, minBytes: 64) == UInt64.max)
        #expect(GpuStagingMath.readbackRowBytes(width: 4096, bytesPerPixel: 4) == 16_384)

        // Combined depth-stencil and out-of-range staging rects are rejected.
        #expect(GpuStagingMath.validateTextureRect(
            format: .depth24PlusStencil8, textureWidth: 16, textureHeight: 16,
            x: 0, y: 0, width: 4, height: 4, dataLength: 64
        ) == nil)
        #expect(GpuStagingMath.validateTextureRect(
            format: .rgba8Unorm, textureWidth: 32, textureHeight: 16,
            x: 30, y: 0, width: 4, height: 4, dataLength: 64
        ) == nil)
        #expect(GpuStagingMath.validateTextureRect(
            format: .rgba8Unorm, textureWidth: 32, textureHeight: 16,
            x: 28, y: 12, width: 4, height: 4, dataLength: 64
        ) == 64)
    }

    @Test("GPU error scopes capture underivable layouts & failed pipelines; passes unbind failed pipelines and reset depth-stencil without nil")
    func gpuErrorScopesPipelineUnbindAndDepthStencilReset() {
        let scopes = GpuErrorScopeStack()
        let factory = MetalPipelineFactory()

        let brokenShader = MetalShaderIR(label: "unparsed", parseError: "missing_symbol")
        let goodCompute = MetalShaderIR(label: "good_cs", entryPoints: [
            MetalShaderEntryPoint(name: "main", stage: .compute, bindGroups: [0], immediateSize: 16),
        ])
        let goodRender = MetalShaderIR(label: "good_rs", entryPoints: [
            MetalShaderEntryPoint(name: "vs", stage: .vertex, bindGroups: [], immediateSize: 8),
            MetalShaderEntryPoint(name: "fs", stage: .fragment, bindGroups: [], immediateSize: 0),
        ])

        // 1. Underivable compute layout (broken shader + missing entry point) captured in Validation scope.
        let s1 = scopes.push(.validation)
        let badCompute = try? factory.createComputePipeline(
            label: "unparsed compute", layout: nil, module: brokenShader, entryPoint: "main", scopes: scopes
        ).get()
        let e1 = scopes.pop(s1)
        #expect(badCompute?.isValid == false)
        #expect(badCompute?.layout == .empty)
        #expect(e1?.filter == .validation)

        let s2 = scopes.push(.validation)
        let missingEntryCompute = try? factory.createComputePipeline(
            label: "missing entry", layout: nil, module: goodCompute, entryPoint: "nope", scopes: scopes
        ).get()
        let e2 = scopes.pop(s2)
        #expect(missingEntryCompute?.isValid == false)
        #expect(e2?.filter == .validation)

        // 2. Compute pass skips dispatches after setting a failed pipeline and clamps immediates to 4 KB & layout size.
        let validCompute = try! factory.createComputePipeline(
            label: "valid cs", layout: nil, module: goodCompute, entryPoint: "main", scopes: scopes
        ).get()
        var cpass = MetalComputePassState()
        cpass.setPipeline(validCompute)
        let immOk = cpass.setImmediates(offset: 0, data: [UInt8](repeating: 7, count: 32))
        let immOverflow = cpass.setImmediates(offset: 4090, data: [UInt8](repeating: 1, count: 16))
        #expect(immOk)
        #expect(!immOverflow) // > 4 KB ignored
        let flushed = cpass.flushImmediates()
        #expect(flushed?.count == 16) // clamped to layout.immediateSize (16)
        let d1 = cpass.dispatchWorkgroups(x: 1, y: 1, z: 1)
        #expect(d1)
        cpass.setPipeline(badCompute!)
        let d2 = cpass.dispatchWorkgroups(x: 1, y: 1, z: 1)
        #expect(!d2) // failed pipeline unbinds previous valid one
        cpass.setPipeline(validCompute)
        let d3 = cpass.dispatchWorkgroups(x: 1, y: 1, z: 1)
        #expect(d3)
        #expect(cpass.dispatchCount == 2)

        // 3. Render pass unbinds failed pipeline and requests cached default depth-stencil ONLY when needed.
        let validDepth = try! factory.createRenderPipeline(
            label: "valid depth",
            vertex: goodRender,
            vertexEntry: "vs",
            fragment: (goodRender, "fs"),
            hasDepthStencil: true,
            depthClip: .clamp,
            scopes: scopes
        ).get()
        let validNoDepth = try! factory.createRenderPipeline(
            label: "valid no depth",
            vertex: goodRender,
            vertexEntry: "vs",
            fragment: (goodRender, "fs"),
            hasDepthStencil: false,
            depthClip: .clip,
            scopes: scopes
        ).get()
        let s3 = scopes.push(.validation)
        let brokenRender = try! factory.createRenderPipeline(
            label: "broken render",
            layout: nil,
            vertex: brokenShader,
            vertexEntry: "vs",
            scopes: scopes
        ).get()
        #expect(scopes.pop(s3)?.filter == .validation)
        #expect(!brokenRender.isValid)

        var rpass = MetalRenderPassState()
        let action1 = rpass.setPipeline(validDepth)
        #expect(action1 == .bindPipelineState)
        let draw1 = rpass.draw(vertexCount: 3)
        #expect(draw1)
        // Unbinding a depth-stencil pipeline via a broken pipeline resets using cached default state (never nil).
        let action2 = rpass.setPipeline(brokenRender)
        #expect(action2 == .bindCachedDefault)
        #expect(rpass.depthStencilDefaultResetCount == 1)
        #expect(rpass.depthClipResetCount == 1)
        let draw2 = rpass.draw(vertexCount: 3)
        #expect(!draw2) // broken pipeline draws nothing
        // Switching from depth-stencil pipeline to non-depth pipeline also resets with cached default.
        let action3 = rpass.setPipeline(validDepth)
        #expect(action3 == .bindPipelineState)
        let action4 = rpass.setPipeline(validNoDepth)
        #expect(action4 == .bindCachedDefault)
        #expect(rpass.depthStencilDefaultResetCount == 2)
        // Unbinding a non-depth pipeline does NOT redundantly reset depth-stencil.
        let action5 = rpass.setPipeline(brokenRender)
        #expect(action5 == .none)
        #expect(rpass.depthStencilDefaultResetCount == 2)
        #expect(rpass.drawCount == 1)

        // 4. Live Metal encoder test: cached default MTLDepthStencilState commits cleanly with zero errors (`c9a418d3e`).
        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice(),
           let commandQueue = device.makeCommandQueue() {
            let cache = MetalDefaultDepthStencilCache()
            let ds1 = cache.state(for: device)
            let ds2 = cache.state(for: device)
            #expect(ds1 != nil)
            if let ds1, let ds2 {
                #expect((ds1 as AnyObject) === (ds2 as AnyObject))
            }

            let colorDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: 8, height: 4, mipmapped: false
            )
            colorDesc.usage = [.renderTarget, .shaderRead]
            colorDesc.storageMode = .shared

            // Checked replaceTextureRect returns false for out-of-bounds / combined depth-stencil without asserting.
            if let colorTex = device.makeTexture(descriptor: colorDesc) {
                #expect(!MetalDeviceCapabilities.replaceTextureRect(
                    texture: colorTex, format: .rgba8Unorm, x: 6, y: 0, width: 4, height: 4,
                    data: [UInt8](repeating: 0, count: 64)
                ))
                #expect(MetalDeviceCapabilities.replaceTextureRect(
                    texture: colorTex, format: .rgba8Unorm, x: 4, y: 0, width: 4, height: 4,
                    data: [UInt8](repeating: 9, count: 64)
                ))

                let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .depth32Float, width: 8, height: 4, mipmapped: false
                )
                depthDesc.usage = [.renderTarget]
                depthDesc.storageMode = .private
                if let depthTex = device.makeTexture(descriptor: depthDesc),
                   let cb = commandQueue.makeCommandBuffer() {
                    let rp = MTLRenderPassDescriptor()
                    rp.colorAttachments[0].texture = colorTex
                    rp.colorAttachments[0].loadAction = .clear
                    rp.colorAttachments[0].storeAction = .store
                    rp.depthAttachment.texture = depthTex
                    rp.depthAttachment.loadAction = .clear
                    rp.depthAttachment.storeAction = .dontCare
                    if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                        var livePass = MetalRenderPassState()
                        let customDSDesc = MTLDepthStencilDescriptor()
                        customDSDesc.isDepthWriteEnabled = true
                        customDSDesc.depthCompareFunction = .lessEqual
                        let customDS = device.makeDepthStencilState(descriptor: customDSDesc)
                        _ = livePass.applyPipeline(
                            validDepth, renderState: nil, depthStencilState: customDS,
                            encoder: enc, device: device, defaultDepthStencilCache: cache
                        )
                        _ = livePass.applyPipeline(
                            brokenRender, renderState: nil, depthStencilState: nil,
                            encoder: enc, device: device, defaultDepthStencilCache: cache
                        )
                        enc.endEncoding()
                    }
                    cb.commit()
                    cb.waitUntilCompleted()
                    #expect(cb.status == .completed)
                    #expect(cb.error == nil)
                }
            }
        }
        #endif
    }
}
