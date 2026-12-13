import Foundation
import Testing
@testable import Rune

@Suite("On-demand font families, subsets and range fallback")
struct OnDemandFontsTests {
    private final class Fetches: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [String] = []
        var urls: [String] { lock.withLock { requests } }
        func fetch(_ url: String) { lock.withLock { requests.append(url) } }
    }

    @Test func predicatesAndRuleNormalization() {
        let font = LazyFont.forFamily("Brand Display", url: "display.woff2")
            .withWeightRange(600...800).withItalic(true).withUnicodeRanges([32...126])
        #expect(font.family == "Brand Display")
        #expect(font.matchesWeight(700) && !font.matchesWeight(400))
        #expect(!font.matchesWeight(.nan))
        #expect(font.matchesItalic(true) && !font.matchesItalic(false))
        #expect(font.matchesChar("A") && !font.matchesChar("世"))

        var state = OnDemandFontState()
        #expect(state.register(.forFamily("Brand", url: "  ")) == false)
        #expect(state.register(.forRanges("empty.woff2", ranges: [])) == false)
        #expect(state.register(.forFamily("\n ", url: "empty.woff2")) == false)
        #expect(state.register(.forFamily("Bad", url: "invalid").withWeight(.nan)) == false)
        #expect(state.register(.forRanges("invalid", ranges: [0x110000...UInt32.max])) == false)
        #expect(!state.hasIdle)
        #expect(state.register(.forFamily(" Brand Display ", url: " brand ").withWeightRange(800, 600)) == true)
        #expect(state.register(.forFamily("brand display", url: "brand").withWeightRange(600...800)) == false)
        #expect(state.status(of: "brand") == .idle)
        #expect(state.register(.forRanges("subset", ranges: [0x10fffe...UInt32.max])) == true)
        #expect(state.rules.last?.font.unicodeRanges == [0x10fffe...0x10ffff])
        #expect(state.register(.forFamily("A", url: "e\u{301}")) == true)
        #expect(state.register(.forFamily("a", url: "\u{e9}")) == true)
        #expect(state.slots.count == 4)
        #expect(state.isAdditive("subset") && !state.isAdditive("brand"))
    }

    @Test func fallbackRuleAddedAfterDownloadUsesTheLoadedFamily() {
        var state = OnDemandFontState()
        #expect(state.register(.forFamily("Test", url: "face")) == true)
        #expect(state.markLoading(0) == "face")
        #expect(state.markLoading(0) == nil)
        #expect(state.markLoaded("face", families: ["Real Name", "real name"]) == false)
        #expect(state.fallbackFamilies.isEmpty)
        #expect(state.register(.forRanges("face", ranges: [1...4])) == true)
        #expect(state.fallbackFamilies == ["Real Name"])
        #expect(state.status(of: "face") == .loaded && !state.hasIdle)
        #expect(state.markLoading(0) == nil)
    }

    @Test func preinstallationQueueIsDrainedOutsideTheRegistryLock() {
        let registry = OnDemandFontRegistry()
        let fetched = Fetches()
        registry.register(.forFamily("One", url: "1"))
        registry.register(.forFamily("Two", url: "2"))
        registry.request { _ in [1, 0, 1] }
        registry.setFetcher { url in
            fetched.fetch(url)
            registry.failLoad(url)
        }
        registry.setFetcher { _ in Issue.record("Repeated queued request") }
        #expect(fetched.urls == ["2", "1"])
        #expect(registry.status(of: "1") == .failed && !registry.hasIdle)
    }

    @Test func emojiCutsKeepTextSelectorsAndWholeClusters() {
        #expect(emojiRanges("Hello ☺︎ © — ⌘").isEmpty)
        let family = "👩‍👧‍👦"
        #expect(emojiRanges("x" + family + "y") == [1..<(1 + family.utf8.count)])
        #expect(isEmojiCluster("☺️"))
        #expect(isEmojiCluster("2️⃣"))
        #expect(isEmojiCluster("🏾"))
        #expect(!isEmojiCluster("☀︎"))
        #expect(isPictographic("☀") && !isPictographic("1"))
        let pieces = ShapeStyles.segments(text: "A🚀B", spanStyles: [], scriptRuns: [], emojiRanges: [1..<5])
        #expect(pieces.count == 1 && pieces.first?.emoji == true)
    }

    #if !os(WASI)
    @Test func simultaneousClaimantsStartOneFetchAndNeverRetryFailures() {
        let registry = OnDemandFontRegistry(), fetched = Fetches()
        registry.register(.forFamily("Test", url: "font"))
        registry.setFetcher { fetched.fetch($0) }
        DispatchQueue.concurrentPerform(iterations: 20) { _ in registry.request { _ in [0] } }
        #expect(fetched.urls == ["font"])
        #expect(registry.status(of: "font") == .loading)
        #expect(!registry.completeLoad("font", data: Data("invalid font".utf8)))
        #expect(registry.status(of: "font") == .failed)
        registry.request { _ in [0] }
        #expect(fetched.urls.count == 1)
    }

    private static func isolated(_ config: FontConfig = FontConfig()) throws -> TextSystem {
        let inter = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        return TextSystem(config: config.bundledFonts(false).systemFonts(false)
            .withFont(inter).families("Inter", "Inter"))
    }

    @Test func newRuleRevisitsExistingMeasurementsAndSelectors() throws {
        let engine = try Self.isolated(), fetched = Fetches()
        let fonts = engine.onDemandFonts
        let base = TextStyle(size: 14, family: .custom("Brand"))
        let text = "Hello world"
        let before = engine.measure(text, style: base, maxWidth: nil, pixelScale: 1)
        fonts.register(.forFamily("Brand", url: "regular"))
        fonts.register(.forFamily("Brand", url: "bold").withWeight(700))
        fonts.register(.forFamily("Brand", url: "italic").withItalic(true))
        fonts.register(.forFamily("Span Display", url: "span"))
        fonts.setFetcher { fetched.fetch($0) }
        #expect(engine.onDemandBehind)
        #expect(fetched.urls.isEmpty)
        #expect(engine.measure(text, style: base, maxWidth: nil, pixelScale: 1) == before)
        #expect(fetched.urls == ["regular"])
        #expect(!engine.onDemandBehind)
        _ = engine.shape(text: text, spans: [.init("Hello "), .init("world", weight: 700)],
                         style: base, maxWidth: nil, pixelScale: 1)
        _ = engine.shape(text: text, spans: [.init("Hello", italic: true), .init(" world")],
                         style: base, maxWidth: nil, pixelScale: 1)
        _ = engine.layoutRichStyled(text, spanStyles: [SpanStyle(6, 11).fontFamily("Span Display")], style: .body)
        #expect(fetched.urls == ["regular", "bold", "italic", "span"])
        let epoch = engine.textEpoch
        fonts.failLoad("regular")
        for _ in 0..<3 { _ = engine.layoutRich(text, style: base) }
        #expect(fetched.urls.count == 4 && engine.textEpoch == epoch)
    }

    @Test func requestedFamilySubsetChecksItsOwnCoverage() throws {
        let engine = try Self.isolated(), fetched = Fetches()
        let fonts = engine.onDemandFonts
        let regular = try FullFontFaceTests.subset(0x41, 689)
        #expect(engine.addFontBytes(regular) == ["Puaux"])
        fonts.register(.forFamily("Puaux", url: "latin").withUnicodeRanges([0x41...0x41]))
        fonts.register(.forFamily("Puaux", url: "greek").withUnicodeRanges([0x370...0x3ff]))
        fonts.setFetcher { fetched.fetch($0) }
        let style = TextStyle(size: 24, family: .custom("Puaux"))
        _ = engine.layoutRich("A", style: style)
        _ = engine.layoutRich("Ω", style: .body)
        #expect(fetched.urls.isEmpty)
        _ = engine.layoutRich("AΩ", style: style)
        #expect(fetched.urls == ["greek"])
        let second = try FullFontFaceTests.subset(0x3a9, 292)
        #expect(engine.addFontBytes(second) == ["Puaux"])
        #expect(!fonts.markLoaded("greek", families: ["Puaux"]))
        let local = try #require(engine.localFontSelection)
        let subset = local.coverage(in: "Puaux", weight: 400, italic: false)
        #expect(subset.covers("A") && subset.covers("Ω"))
        #expect(local.pua.isEmpty)
        _ = engine.layoutRich("AΩ", style: style)
        #expect(fetched.urls == ["greek"])
    }

    @Test func uncoveredFallbackWaitsForMissingGlyphsAndEntersTheCascade() throws {
        let engine = try Self.isolated(), fetched = Fetches()
        let fonts = engine.onDemandFonts
        fonts.register(.forRanges("first", ranges: [65...90, 0x4e00...0x9fff]))
        fonts.register(.forRanges("again", ranges: [0x4e16...0x4e16]).withWeight(700))
        fonts.setFetcher { fetched.fetch($0) }
        _ = engine.layoutRich("A", style: .body)
        #expect(fetched.urls.isEmpty)
        _ = engine.layoutRich("世界", style: .body)
        _ = engine.layoutRich("漢字", style: .body)
        #expect(fetched.urls == ["first"])
        let epoch = engine.textEpoch
        let bytes = try FullFontFaceTests.subset(0x4e16, 292)
        #expect(engine.addFontBytes(bytes) == ["Puaux"])
        #expect(fonts.markLoaded("first", families: ["Puaux"]))
        let bold = TextStyle(size: 18, weight: 700)
        _ = engine.layoutRich("世", style: bold)
        #expect(engine.textEpoch != epoch)
        #expect(fetched.urls == ["first"])
        let local = try #require(engine.localFontSelection)
        #expect(local.onDemand == ["Puaux"])
        #expect(local.nativeCandidates("Inter", weight: 400, italic: false).count == 2)
    }

    @Test func quotedEmojiNamesAndScriptsWaitForMatchingText() throws {
        let config = FontConfig().emojiFamily(#""Color, Emoji", "Backup Emoji""#).scriptFallback("Grek", "Greek")
        let engine = try Self.isolated(config), fetched = Fetches()
        let fonts = engine.onDemandFonts
        fonts.register(.forFamily("Color, Emoji", url: "primary"))
        fonts.register(.forFamily("Backup Emoji", url: "backup"))
        fonts.register(.forFamily("Greek", url: "greek"))
        fonts.setFetcher { fetched.fetch($0) }
        _ = engine.layoutRich("Hello Café — ☺︎", style: .body)
        #expect(fetched.urls.isEmpty)
        _ = engine.layoutRich("Hello", style: .init(family: .custom("Backup Emoji")))
        #expect(fetched.urls == ["backup"])
        _ = engine.layoutRich("Ω", style: .body)
        _ = engine.layoutRich("Launch 🚀", style: .body)
        #expect(fetched.urls == ["backup", "greek", "primary"])
        _ = engine.layoutRich("🚀", style: .body)
        #expect(fetched.urls.count == 3)
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test func publicLazyFontsUseTheRuntimeRegistryAndRespectIsolation() async {
        await #expect(processExitsWith: .success) { try Self.globalRegistration() }
    }

    private static func globalRegistration() throws {
        setSystemFonts(false)
        let inter = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        let plex = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "IBMPlexMono-Regular")))
        let engine = TextSystem(fonts: [inter], families: ("Inter", "Inter"))
        let isolated = try Self.isolated()
        let fetched = Fetches()
        try #require(registerLazyFont("IBM Plex Mono", url: "mono.ttf"))
        try #require(registerLazyFontFor("cjk.ttf", ranges: [0x4e00...0x9fff]))
        try #require(registerLazyFontWith(.forFamily("Broken", url: "404.ttf")))
        OnDemandFonts.setFetcher { fetched.fetch($0) }
        let style = TextStyle(size: 22, family: .custom("IBM Plex Mono"))
        let sample = "iiiiiiiiii"
        _ = isolated.layoutRich(sample, style: style)
        _ = engine.layoutRich(sample, style: .body)
        try #require(fetched.urls.isEmpty)
        let width = engine.layoutRich(sample, style: style).shaped.size.x
        _ = engine.layoutRich("mmmmmmmm", style: style)
        try #require(fetched.urls == ["mono.ttf"])
        try #require(OnDemandFonts.completeLoad("mono.ttf", bytes: Array(plex)))
        try #require(engine.windowFontFamiliesBehind)
        try #require(engine.followFullFaces())
        let upgraded = engine.layoutRich(sample, style: style).shaped.size.x
        try #require(abs(upgraded - width) > 1)
        try #require(engine.resolvedFamily(for: style.family) == "IBM Plex Mono")
        _ = engine.layoutRich("世", style: .body)
        try #require(fetched.urls == ["mono.ttf", "cjk.ttf"])
        let subset = try FullFontFaceTests.subset(0x4e16, 292)
        try #require(OnDemandFonts.completeLoad("cjk.ttf", data: subset))
        _ = engine.layoutRich("世", style: .body)
        try #require(engine.localFontSelection?.onDemand == ["Puaux"])
        try #require(engine.localFontSelection?.pua.isEmpty == true)
        let broken = TextStyle(family: .custom("Broken"))
        _ = engine.layoutRich("Missing", style: broken)
        let epoch = engine.textEpoch
        OnDemandFonts.failLoad("404.ttf")
        _ = engine.layoutRich("Still missing", style: broken)
        try #require(fetched.urls == ["mono.ttf", "cjk.ttf", "404.ttf"])
        try #require(engine.textEpoch == epoch)
    }
    #endif
    #endif
}
