import Foundation
import Testing
@testable import Rune
#if canImport(CoreText)
import CoreText
#endif

@Suite("Windows direct-file font fallback")
struct WindowsFontFallbackTests {
    @Test func localesAndNearestStyles() {
        for tag in ["zh", "ZH_cn", "zh-CN", "zh-Hans-SG", "zh-Hans"] {
            #expect(WindowsFontSlot.simplifiedChinese(tag))
        }
        for tag in [nil, "", "ja", "ko", "en", "zh-HANT", "zh-HK", "zh_tw", "zh-MO"] {
            #expect(!WindowsFontSlot.simplifiedChinese(tag))
        }
        #expect(WindowsFontVariants.yahei(.nan) == .regular)
        #expect(WindowsFontVariants.yahei(345) == .yaheiLight)
        #expect(WindowsFontVariants.yahei(346) == .regular)
        #expect(WindowsFontVariants.yahei(549) == .regular)
        #expect(WindowsFontVariants.yahei(550) == .bold)
        for (weight, bit) in [(325, 3), (326, 4), (375, 4), (376, 0), (499, 0), (500, 2), (649, 2), (650, 1)] {
            #expect(WindowsFontVariants.segoe(Float(weight), italic: false).rawValue == 1 << bit)
            #expect(WindowsFontVariants.segoe(Float(weight), italic: true).rawValue == 1 << (bit + 5))
        }
    }

    @Test func pendingRequestsHoldBackUntilTheLastStyleSettles() {
        var state = WindowsFontLoadState()
        #expect(state.request(.regular) == .load(.regular, symbols: false))
        state.enqueue(.regular, symbols: false)
        #expect(state.request(.regular) == .holdBack)
        #expect(state.request([.regular, .bold]) == .load(.bold, symbols: false))
        state.enqueue(.bold, symbols: false)
        let first = state.complete(.regular, registered: true)
        #expect(first.newlyLoaded && !first.relayoutHeldBack)
        #expect(state.request(.regular) == .settled)
        #expect(state.request(.bold) == .holdBack)
        let last = state.complete(.bold, registered: false)
        #expect(last.newlyLoaded && last.relayoutHeldBack)
        #expect(state.registered && state.pending.isEmpty)
        let duplicate = state.complete(.bold, registered: false)
        #expect(!duplicate.newlyLoaded && !duplicate.relayoutHeldBack)
    }

    @Test func textSymbolsDeduplicateAndAnEmptySettlementStillReflows() {
        var state = WindowsFontLoadState()
        #expect(state.request(.regular, symbols: true) == .load(.regular, symbols: true))
        state.enqueue(.regular, symbols: true)
        #expect(state.symbolsPending)
        #expect(state.request(.bold, symbols: true) == .holdBack)
        #expect(state.request(.bold) == .load(.bold, symbols: false))
        let settlement = state.complete(.regular, registered: false, checkedSymbols: true)
        #expect(settlement.relayoutHeldBack)
        #expect(!state.symbolsPending)
        #expect(state.request(.bold, symbols: true) == .load(.bold, symbols: true))
        state.enqueue(.bold, symbols: true)
        _ = state.complete(.bold, registered: true, checkedSymbols: true, loadedSymbols: true)
        #expect(state.request(.yaheiLight, symbols: true) == .settled)
    }

    #if !os(WASI)
    private func directory() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    @Test func cachedOnlyTtfAndMissingWeightFallback() throws {
        let cache = SystemFontFiles()
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let regular = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        try regular.write(to: dir.appendingPathComponent("msyh.ttf"))
        let request = WindowsFontLoad(slot: .yahei, variants: [.bold, .yaheiLight], symbols: false,
                                      directory: dir.path)
        #expect(request.resolve(cachedOnly: true, cache: cache) == nil)
        let loaded = try #require(request.resolve(cachedOnly: false, cache: cache))
        #expect(loaded.count == 1)
        #expect(loaded.first?.file.path.hasSuffix("msyh.ttf") == true)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("msyh.ttf"))
        let cached = try #require(request.resolve(cachedOnly: true, cache: cache))
        #expect(cached.first?.file == loaded.first?.file)
        #expect(cached.first?.data == regular)
    }

    @Test func syncAndAsyncVariantsMergeWithoutLosingLocale() throws {
        guard systemFontsEnabled() else { return }
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try FullFontFaceTests.subset(0x6f22, 292)
        try data.write(to: dir.appendingPathComponent("msyh.ttf"))
        try data.write(to: dir.appendingPathComponent("msyhbd.ttf"))
        let ts = TextSystem(config: FontConfig().language("zh-Hans"))
        ts.asyncSystemFonts.windowsDirectory = dir.path
        let e0 = ts.currentFontEpoch
        ts.prepareSystemFonts("漢", style: .init(size: 18), spans: nil)
        #expect(ts.currentFontEpoch != e0)
        #expect(ts.loadedSystemFontFiles.count == 1)
        #expect(ts.privateSystemFontBytes > 0)
        #expect(ts.asyncSystemFonts.registered(mono: false, language: "zh-CN")["Hani"] == ["Microsoft YaHei"])
        #expect(ts.asyncSystemFonts.registered(mono: false, language: "ja")["Hani"] == nil)
        let e1 = ts.currentFontEpoch
        let semaphore = DispatchSemaphore(value: 0)
        ts.setAsyncFallbackWaker { semaphore.signal() }
        let bold = [TextSpan("漢", weight: 700)]
        ts.prepareSystemFonts("漢", style: .init(size: 18), spans: bold)
        ts.prepareSystemFonts("漢", style: .init(size: 18), spans: bold)
        #expect(semaphore.wait(timeout: .now() + 5) == .success)
        #expect(ts.currentFontEpoch == e1)
        #expect(ts.followAsyncFallbacks())
        #expect(ts.currentFontEpoch != e1)
        #expect(ts.loadedSystemFontFiles.count == 2)
        #expect(!ts.followAsyncFallbacks())
        #expect(ts.loadedSystemFontFiles.familyNames == ["Microsoft YaHei"])
    }

    @Test func inlineMonoUsesTheAppCJKFaceFromItsSansSlot() throws {
        let cjk = try FullFontFaceTests.subset(0x4e00, 292)
        let mono = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "IBMPlexMono-Regular")))
        let system = TextSystem(config: FontConfig().fonts([cjk, mono])
            .families("Puaux", "IBM Plex Mono").systemFonts(false))
        let style = TextStyle(size: 24)
        #expect(system.shapingScriptFamilies(style, text: "一")["Hani"] == ["Puaux"])
        #if os(Linux) || canImport(CoreText)
        let expected = system.shape(text: "一", style: style, maxWidth: nil, pixelScale: 1)
        let inline = system.shape(text: "一", spans: [TextSpan("一", monospace: true)], style: style,
                                  maxWidth: nil, pixelScale: 1)
        var rangeStyle = style
        rangeStyle.spanStyles = [SpanStyle(0, 3).family(.mono)]
        let styled = system.shape(text: "一", style: rangeStyle, maxWidth: nil, pixelScale: 1)
        // The same glyph now centers within two primary-face mono cells.
        // Check its actual face and ink separately from the adjusted advance.
        let zero = system.shape(text: "0", style: style.mono(), maxWidth: nil, pixelScale: 1)
        let whole = system.shape(text: "一", style: style.mono(), maxWidth: nil, pixelScale: 1)
        let glyph = try #require(expected.glyphs.first)
        #expect(expected.glyphs.count == 1)
        #expect(abs(expected.size.x - 2 * zero.size.x) > 1)
        for run in [inline, styled, whole] {
            let found = try #require(run.glyphs.first)
            #expect(run.glyphs.count == 1)
            #expect(abs(run.size.x - 2 * zero.size.x) < 0.25)
            #if canImport(CoreText)
            let reference = try #require(expected.glyphPens.first)
            let placed = try #require(run.glyphPens.first)
            #expect(placed.glyph == reference.glyph)
            #expect(CTFontCopyPostScriptName(placed.font) as String == CTFontCopyPostScriptName(reference.font) as String)
            // CoreText uses quantized device pens, so a fractional displacement
            // can select a different subpixel mask for this same glyph.
            #expect(abs((found.rect.x - glyph.rect.x) - (run.size.x - expected.size.x) / 2) <= 1)
            #else
            var original: [UInt8] = [], centered: [UInt8] = []
            let dimensions = try #require(system.copyGlyphMask(glyph, into: &original))
            #expect(system.copyGlyphMask(found, into: &centered) == dimensions)
            #expect(centered == original && centered.contains { $0 != 0 })
            #expect(abs((found.rect.x - glyph.rect.x) - (run.size.x - expected.size.x) / 2) < 0.25)
            #endif
        }
        #endif
    }
    #endif
}

extension WindowsFontFallbackTests {
    @Test func regionalArabicUsesBaseThenInvariantWithoutDuplicatingTags() {
        let arabic: [Unicode.Scalar] = ["ن", "پ"]
        #expect(WindowsScriptFallback.retryLocales(for: arabic, locale: "pa-Arab-PK") == ["ar", ""])
        #expect(WindowsScriptFallback.retryLocales(for: arabic, locale: "AR") == [""])
        #expect(WindowsScriptFallback.retryLocales(for: arabic, locale: "") == ["ar"])
        #expect(WindowsScriptFallback.retryLocales(for: ["א", "अ", "ক", "ก"], locale: nil)
            == ["he", "hi", "bn", "th", ""])
        var tried = [String]()
        let selected = WindowsScriptFallback.localFace(for: "پ", locale: "pa-Arab-PK", map: { locale in
            tried.append(locale)
            return locale == "" ? ("Installed", 1.125) : ("Remote", 0.75)
        }, available: { $0 == "Installed" })
        #expect(tried == ["pa-Arab-PK", "ar", ""])
        #expect(selected?.family == "Installed" && selected?.scale == 1.125)
    }

    @Test func scriptDefaultsApplyAfterMissingMappingsAndPreserveOpticalScale() {
        let bengali = WindowsScriptFallback.localFace(for: "ক", locale: "bn-BD",
            map: { _ in nil }, available: { $0 == "Nirmala Text" })
        #expect(bengali?.family == "Nirmala Text" && bengali?.scale == 1)
        let tibetan = WindowsScriptFallback.localFace(for: "བ", locale: "dz",
            map: { _ in ("Microsoft Himalaya", 1.35) }, available: { $0 == "Microsoft Himalaya" })
        #expect(tibetan?.family == "Microsoft Himalaya" && tibetan?.scale == 1.35)
        var state = WindowsFontLoadState()
        state.enqueue(.regular, symbols: true)
        state.cancel(.regular, symbols: true)
        #expect(state.request(.regular, symbols: true) == .load(.regular, symbols: true))
    }
}
