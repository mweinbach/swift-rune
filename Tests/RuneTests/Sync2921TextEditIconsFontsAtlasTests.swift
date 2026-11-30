import Foundation
import Testing
@testable import Rune

@Suite("Sync2921TextEdit: SVG Clip/Dash/ViewBox/StrokeScale, Fonts, Android XML, Atlas & Gamma")
struct Sync2921TextEditIconsFontsAtlasTests {

    // MARK: - 1. SVG ViewBox, StrokeScale, Dash, ClipPath

    @Test("SVGViewBox resolves non-square and non-zero-origin viewBoxes with xMidYMid meet")
    func svgViewBoxAndMeetTransform() throws {
        let wide = try #require(SVGViewBox.resolve(body: #"<svg viewBox="10 20 40 20"><rect x="10" y="20" width="40" height="20"/></svg>"#, view: 24))
        #expect(wide == SVGViewBox.Rect(minX: 10, minY: 20, width: 40, height: 20))
        let (scale, tx, ty) = SVGViewBox.meetTransform(wide, size: 40)
        #expect(abs(scale - 1.0) < 1e-4)
        #expect(abs(tx - (-10.0)) < 1e-4)
        #expect(abs(ty - (-10.0)) < 1e-4) // oy=(40-20)/2=10, ty=10 - 20*1 = -10

        // Invalid viewBox disables rendering.
        #expect(SVGViewBox.resolve(body: #"<svg viewBox="0 0 0 20"></svg>"#, view: 24) == nil)
        #expect(SVGViewBox.resolve(body: #"<svg viewBox="bad"></svg>"#, view: 24) == nil)

        // Fallback to icon.view when body has no root <svg viewBox>.
        let fallback = try #require(SVGViewBox.resolve(body: #"<path d="M0 0L10 10"/>"#, view: 24))
        #expect(fallback == SVGViewBox.Rect(minX: 0, minY: 0, width: 24, height: 24))

        // SVG document rewrite preserves custom attrs and normalizes viewBox/width/height.
        let doc = SVGViewBox.svgDocument(body: #"<svg viewBox="0 0 40 20" fill="none"><rect/></svg>"#, viewBox: wide, px: 32)
        #expect(doc.contains(#"width="32" height="32""#))
        #expect(doc.contains(#"fill="none""#))
    }

    @Test("SVGStrokeScale quantizes, rewrites SVG stroke-width while preserving non-scaling-stroke")
    func svgStrokeScaleParity() {
        #expect(SVGStrokeScale.quantize(1.0) == (256, 1.0))
        #expect(SVGStrokeScale.quantize(.nan) == (256, 1.0))
        #expect(SVGStrokeScale.quantize(-2.0) == (256, 1.0))
        #expect(SVGStrokeScale.quantize(2.0) == (512, 2.0))
        #expect(SVGStrokeScale.quantize(100.0).scale == 64.0)

        #expect(SVGStrokeScale.scaleLengthValue("2px", scale: 1.5) == "3px")
        #expect(SVGStrokeScale.scaleLengthValue("initial", scale: 2.0) == "2")
        #expect(SVGStrokeScale.scaleLengthValue("inherit", scale: 2.0) == nil)

        let src = #"<svg><path stroke-width="2" d="M0 0L10 0"/><path stroke-width="2" vector-effect="non-scaling-stroke" d="M0 5L10 5"/></svg>"#
        let scaled = SVGStrokeScale.scaleSVGStrokes(src, scale: 1.5)
        #expect(scaled.contains(#"<svg stroke-width="1.5">"#))
        #expect(scaled.contains(#"stroke-width="3""#))
        #expect(scaled.contains(#"stroke-width="2" vector-effect="non-scaling-stroke""#))

        // Inline style before presentation attr, ancestor stroke-width on non-scaling-stroke, and <style> block.
        let complex = """
        <svg stroke-width="2">
          <style>.a { stroke-width: 4px; }</style>
          <path style="stroke-width: 2" stroke-width="2" d="M0 0L10 0"/>
          <path vector-effect="non-scaling-stroke" d="M0 5L10 5"/>
        </svg>
        """
        let scaledComplex = SVGStrokeScale.scaleSVGStrokes(complex, scale: 2.0)
        #expect(scaledComplex.contains(#"<svg stroke-width="4">"#))
        #expect(scaledComplex.contains("stroke-width: 8px;"))
        #expect(scaledComplex.contains(#"style="stroke-width: 4" stroke-width="4""#))
        #expect(scaledComplex.contains(#"<path vector-effect="non-scaling-stroke" d="M0 5L10 5" stroke-width="2"/>"#))

        // Monochrome icon rasterization reflects strokeScale.
        let lineIcon = SVGIcon(viewBox: 24, paths: ["M 2 12 L 22 12"], strokeWidth: 2)
        let thinCov = GlyphAtlas.rasterizeIconBitmap(lineIcon, pixelSize: 24, strokeScale: 0.5)
        let thickCov = GlyphAtlas.rasterizeIconBitmap(lineIcon, pixelSize: 24, strokeScale: 2.0)
        let thinInk = thinCov.reduce(0) { $0 + Int($1) }
        let thickInk = thickCov.reduce(0) { $0 + Int($1) }
        #expect(thickInk > thinInk)
    }

    @Test("SVGStrokeDash parses odd arrays, interpolates via LCM, and dashes monochrome strokes")
    func svgStrokeDashParity() throws {
        // Odd array repeats to even length.
        let odd = try #require(SVGStrokeDash.parseDashArray("4", diagonal: 24))
        #expect(odd.values == [4, 4])

        // LCM interpolation of length 2 and length 4 -> length 4.
        let a = try #require(SVGStrokeDash.parseDashArray("2 4", diagonal: 24))
        let b = try #require(SVGStrokeDash.parseDashArray("6 8 10 12", diagonal: 24))
        let mid = SVGStrokeDash.interpolate(a, b, t: 0.5)
        #expect(mid.values == [4, 6, 6, 8])

        // Monochrome dashed line covers strictly less ink than solid line.
        let solid = SVGIcon(viewBox: 24, body: #"<line x1="2" y1="12" x2="22" y2="12" stroke="currentColor" stroke-width="4" fill="none"/>"#)
        let dashed = SVGIcon(viewBox: 24, body: #"<line x1="2" y1="12" x2="22" y2="12" stroke="currentColor" stroke-width="4" stroke-dasharray="4 4" fill="none"/>"#)
        let solidInk = GlyphAtlas.rasterizeIconBitmap(solid, pixelSize: 24).reduce(0) { $0 + Int($1) }
        let dashedInk = GlyphAtlas.rasterizeIconBitmap(dashed, pixelSize: 24).reduce(0) { $0 + Int($1) }
        #expect(dashedInk > 0 && dashedInk < solidInk)

        // Tiny negative stroke-dashoffset must normalize without looping.
        let tinyNegDash = SVGIcon(viewBox: 24, body: #"<line x1="2" y1="12" x2="22" y2="12" stroke="currentColor" stroke-width="4" stroke-dasharray="4 4" stroke-dashoffset="-1e-20" fill="none"/>"#)
        let tinyNegInk = GlyphAtlas.rasterizeIconBitmap(tinyNegDash, pixelSize: 24).reduce(0) { $0 + Int($1) }
        #expect(tinyNegInk > 0 && tinyNegInk < solidInk)
    }

    @Test("SVGClipPath clips monochrome icon shapes and handles empty or missing clipPaths")
    func svgClipPathParity() {
        #expect(SVGClipPath.parseClipURL("url(#c1)") == "c1")
        #expect(SVGClipPath.parseClipURL("url('#c2')") == "c2")
        #expect(SVGClipPath.parseClipURL("none") == nil)

        // Full 24×24 rect clipped to left half x=0..12 should have ~half the ink of unclipped rect.
        let full = SVGIcon(viewBox: 24, body: #"<rect x="0" y="0" width="24" height="24" fill="currentColor"/>"#)
        let halfClipped = SVGIcon(viewBox: 24, body: """
        <defs><clipPath id="left"><rect x="0" y="0" width="12" height="24"/></clipPath></defs>
        <rect x="0" y="0" width="24" height="24" fill="currentColor" clip-path="url(#left)"/>
        """)
        let emptyClipped = SVGIcon(viewBox: 24, body: """
        <defs><clipPath id="empty"></clipPath></defs>
        <rect x="0" y="0" width="24" height="24" fill="currentColor" clip-path="url(#empty)"/>
        """)

        let fullInk = GlyphAtlas.rasterizeIconBitmap(full, pixelSize: 24).reduce(0) { $0 + Int($1) }
        let halfInk = GlyphAtlas.rasterizeIconBitmap(halfClipped, pixelSize: 24).reduce(0) { $0 + Int($1) }
        let emptyInk = GlyphAtlas.rasterizeIconBitmap(emptyClipped, pixelSize: 24).reduce(0) { $0 + Int($1) }
        #expect(fullInk > 0)
        #expect(halfInk > 0 && halfInk < fullInk)
        #expect(emptyInk == 0)
    }

    // MARK: - 2. MaskCache Icon Keys, Lazy 256 KiB Atlas Growth, OutlineStore Caps, Gamma & Smoothing

    @Test("MaskCache stores and round-trips icon masks with StableKey.icon")
    func maskCacheIconKeyRoundTrip() throws {
        let icon = SVGIcon(viewBox: 24, paths: ["M 4 12 L 10 18 L 20 6"], strokeWidth: 2)
        let key = MaskCache.StableKey.icon(icon, size: 16)
        #expect(key.font == MaskCache.iconFont)
        #expect(key == MaskCache.StableKey.icon(icon, size: 16))
        #expect(key != MaskCache.StableKey.icon(icon, size: 24))

        let pixels = [UInt8](repeating: 180, count: 16 * 16)
        let encoded = MaskCache.encode(
            stamp: 42,
            items: [MaskCache.SnapshotEntry(key: key, width: 16, height: 16, left: 0, top: 0, bytes: pixels)]
        )
        let decoded = try #require(MaskCache.decode(encoded, stamp: 42))
        #expect(decoded.bytes(for: key).map(Array.init) == pixels)
    }

    @Test("GlyphAtlas grows lazily from 256 KiB (128 rows) in power-of-two row steps")
    func glyphAtlasLazy256KiBGrowth() {
        let atlas = GlyphAtlas()
        #expect(!atlas.hasAllocatedBacking)
        #expect(atlas.allocatedBackingBytes == 0)

        // First small mask allocates 2048 × 128 = 256 KiB (not 4 MiB).
        let e1 = atlas.placeMask(width: 16, height: 16, bitmap: [UInt8](repeating: 255, count: 256))
        #expect(e1 != nil)
        #expect(atlas.allocatedBackingBytes == GlyphAtlas.atlasSize * GlyphAtlas.cpuStartRows)

        // Placing a tall mask that reaches past row 128 doubles backing to 256 rows (512 KiB).
        let e2 = atlas.placeMask(width: 16, height: 140, bitmap: [UInt8](repeating: 255, count: 16 * 140))
        #expect(e2 != nil)
        #expect(atlas.allocatedBackingBytes == GlyphAtlas.atlasSize * 256)
        // GPU-facing `atlas` still reports full 2048×2048 texture dimensions so UVs stay invariant.
        #expect(atlas.atlas.width == GlyphAtlas.atlasSize && atlas.atlas.height == GlyphAtlas.atlasSize)

        // Overflow page compositing preserves non-zero texels from a lazily-grown overflow page (< targetHeight).
        let overflowAtlas = GlyphAtlas(width: 2048, height: 2048)
        let quarterMask = [UInt8](repeating: 200, count: 1020 * 1020)
        for _ in 0..<4 {
            #expect(overflowAtlas.placeMask(width: 1020, height: 1020, bitmap: quarterMask) != nil)
        }
        // Page 0 is now packed across 2×2 shelves (2040 rows); a small mask spills to overflow page 1 (128 rows < 2048).
        let small = [UInt8](repeating: 177, count: 16 * 16)
        let spilled = overflowAtlas.placeMask(width: 16, height: 16, bitmap: small)
        #expect(spilled?.page == 1)
        let composited = overflowAtlas.compositedAtlas()
        let pageBytes = 2048 * 2048
        #expect(composited.texels.count >= 2 * pageBytes)
        let hasNonZeroOnOverflow = composited.texels[pageBytes..<(2 * pageBytes)].contains { $0 == 177 }
        #expect(hasNonZeroOnOverflow)
    }

    @Test("OutlineStore bounds empty glyph misses and respects maxTextureRows")
    func outlineStoreCaps() {
        let store = OutlineStore()
        store.setMaxTextureRows(1)
        #expect(store.maxTextureRows == 1)
        let k = OutlineStore.Key(font: 1, glyph: 1)
        #expect(store.glyph(k, build: { nil }) == .empty)
        #expect(store.cachedEmptyGlyphCount == 1)

        // Pushing an outline that exceeds maxTextureRows * width returns `.full`.
        let oversized = BuiltOutline(
            texels: [SIMD4<UInt32>](repeating: SIMD4<UInt32>(0, 0, 0, 0), count: Int(OutlineStore.width)),
            bbox: SIMD4<Float>(0, 0, 10, 10),
            upem: 1000
        )
        let k2 = OutlineStore.Key(font: 1, glyph: 2)
        #expect(store.glyph(k2, build: { oversized }) == .full)
    }

    @Test("TextCoreTextMatch Windows mid-grey correction, Linux outline gamma, and respectUserFontSmoothing")
    func gammaAndRespectUserFontSmoothing() {
        // Windows mid-grey correction peaks at luma ~92 (#976 / 4bd55ea59).
        #expect(abs(TextCoreTextMatch.windowsCorrection(luma255: 92.0) - 0.177) < 1e-4)
        #expect(TextCoreTextMatch.windowsCorrection(luma255: 200.0) == 0.0)

        // Linux Chromium text gamma applies across all Chromium outline modes (#2727 / 7e6ffa31b).
        let white: [Float] = [1, 1, 1, 1]
        let linuxExp = TextCoreTextMatch.coverageExponent(mode: .windfoilChromium, fill: white, apple: false, windows: false)
        #expect(abs(linuxExp - 0.83) < 1e-4)
        let appleExp = TextCoreTextMatch.coverageExponent(mode: .windfoilChromium, fill: white, apple: true, windows: false)
        #expect(abs(appleExp - 0.45) < 1e-4)

        // TextSystem.respectUserFontSmoothing isolation (#2665 / 193336757).
        let ts = TextSystem()
        #expect(ts.respectUserFontSmoothing)
        _ = ts.setRespectUserFontSmoothing(false)
        #expect(!ts.respectUserFontSmoothing)
        #expect(ts.effectivePipeline(for: .on) == .smoothed)
    }

    // MARK: - 3. InstalledFamily, Android XML Font Config, Switch, Worker, EmojiFamily, addFont

    @Test("InstalledFontsRegistry finalize filters hidden/LastResort, deduplicates, and sorts")
    func installedFamiliesFinalize() {
        let finalized = InstalledFontsRegistry.finalize([
            .init(name: ".AppleSystemUIFont", monospace: false, weights: [400]),
            .init(name: ".LastResort", monospace: false, weights: [400]),
            .init(name: "Menlo", monospace: true, weights: [400, 700]),
            .init(name: "menlo", monospace: false, weights: [400]),
            .init(name: "Arial", monospace: false, weights: [400, 700]),
        ])
        #expect(finalized.map(\.name) == ["Arial", "Menlo"])
        #expect(finalized[1].monospace == true)
        #expect(finalized[1].weights == [400, 700])

        #expect(InstalledFontsRegistry.appleWeightTraitToCSS(0.0) == 400)
        #expect(InstalledFontsRegistry.appleWeightTraitToCSS(0.40) == 700)
        #expect(SystemFontFallbackRules.shouldSkipCoreTextFallback(family: ".LastResort", baseName: ".SF NS", seen: []))
        #expect(SystemFontFallbackRules.shouldSkipCoreTextFallback(family: ".SF NS", baseName: ".SF NS", seen: []))
        #expect(!SystemFontFallbackRules.shouldSkipCoreTextFallback(family: "Menlo", baseName: ".SF NS", seen: []))
    }

    @Test("AndroidFontConfigXML parses Android 5+/15+ familyset, aliases, lang fallbacks, and variable axes")
    func androidXMLFontConfigParser() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <familyset version="23">
            <family name="sans-serif">
                <font weight="400" style="normal">Roboto-Regular.ttf
                    <axis tag="wght" stylevalue="500"/>
                </font>
                <font weight="700" style="normal">Roboto-Bold.ttf</font>
            </family>
            <alias name="arial" to="sans-serif"/>
            <family lang="ja">
                <font weight="400" style="normal">NotoSansCJK-Regular.ttc</font>
            </family>
            <family lang="ar-EG" variant="compact">
                <font weight="400" style="normal">NotoNaskhArabic-Regular.ttf</font>
            </family>
        </familyset>
        """
        let cfg = AndroidFontConfig.parse(xml: xml)
        #expect(cfg.families.count == 3)
        #expect(cfg.aliases.count == 1)

        let resolved = cfg.resolveFamily("Arial")
        #expect(resolved.count == 2)
        #expect(resolved[0].wghtAxisValues == [500])

        let jaPaths = cfg.fallbackPaths(forLanguage: "ja-JP")
        #expect(jaPaths == ["/system/fonts/NotoSansCJK-Regular.ttc"])
        let arPaths = cfg.fallbackPaths(forLanguage: "ar")
        #expect(arPaths == ["/system/fonts/NotoNaskhArabic-Regular.ttf"])

        #expect(AndroidFontConfigXML.decodeEntities("A &amp; B &#65; &#x42;") == "A & B A B")
    }

    @Test("SystemFontsSwitch env parsing, OnDemandFontWorker drains and exits, emojiFamily & withFonts")
    func systemFontsSwitchWorkerEmojiAndWithFonts() {
        #expect(SystemFontsSwitch.isDisabledEnvValue("off"))
        #expect(SystemFontsSwitch.isDisabledEnvValue("0"))
        #expect(SystemFontsSwitch.isDisabledEnvValue("FALSE"))
        #expect(!SystemFontsSwitch.isDisabledEnvValue("1"))
        #expect(!SystemFontsSwitch.isDisabledEnvValue(nil))

        // OnDemandFontWorker invokes each job's own distinct closure even when enqueued while running.
        let worker = OnDemandFontWorker<Int>(name: "test-font-worker")
        let gate = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        final class ResultsBox: @unchecked Sendable {
            let lock = NSLock()
            var values: [Int] = []
        }
        let results = ResultsBox()
        worker.enqueue(10) { x in
            _ = gate.wait(timeout: .now() + 2.0)
            results.lock.withLock { results.values.append(x * 1) }
            done.signal()
        }
        worker.enqueue(20) { x in
            results.lock.withLock { results.values.append(x * 10) }
            done.signal()
        }
        worker.enqueue(30) { x in
            results.lock.withLock { results.values.append(x * 100) }
            done.signal()
        }
        gate.signal()
        for _ in 0..<3 { _ = done.wait(timeout: .now() + 2.0) }
        #expect(results.lock.withLock { results.values } == [10, 200, 3000])

        // emojiFamily & withFonts thread isolation (#2075, #1793).
        let ts = TextSystem()
        #expect(ts.emojiFamily == nil)
        #expect(ts.setEmojiFamily("  Twemoji  "))
        #expect(ts.emojiFamily == "Twemoji")
        #expect(!ts.setEmojiFamily("Twemoji"))
        #expect(ts.setEmojiFamily("   "))
        #expect(ts.emojiFamily == nil)

        let outerEpoch = fontEpoch()
        let innerEpoch: UInt64 = withFonts([], sans: "Menlo", mono: "Menlo") {
            let e = fontEpoch()
            #expect(FontFamiliesRegistry.currentFamilies().sans == "Menlo")
            return e
        }
        #expect(innerEpoch != outerEpoch)
        #expect(fontEpoch() == outerEpoch)

        // SyntheticBoldMap O(log N) lookup.
        let sb = SyntheticBoldMap([(0..<4, true), (2..<6, false)])
        #expect(sb.isBold(at: 1))
        #expect(!sb.isBold(at: 3))
        #expect(!sb.isBold(at: 7))
    }
}
