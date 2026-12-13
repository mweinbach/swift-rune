import Foundation
import Testing
@testable import Rune

@Suite("Keyboard symbols and inline code")
struct KeyboardSymbolTests {
    @Test func keycapsStayWholeAndPlainArrowsStayWithTheRun() {
        let keyboard = "⌘⇧⌥⌃⏎↩↵⌫⌦⎋⇥⇤⇪⇞⇟⌤⌧⏏"
        #expect(keyboard.unicodeScalars.allSatisfy(isKeyboardSymbol))
        #expect(!"↔↑←→↓↖↘↗↙↕↪".unicodeScalars.contains(where: isKeyboardSymbol))
        let text = "Press ⌘⇧K, ↩\u{fe0e}, ⏏\u{fe0e}, not ↩\u{fe0f} or ⏏\u{fe0f}, then ⎋ ⇥ A → B ←↑↓↖↘"
        let ranges = KeyboardSymbols.ranges(text, family: .systemUI)
        let bytes = Array(text.utf8)
        #expect(ranges.map { String(decoding: bytes[$0], as: UTF8.self) }
                == ["⌘⇧", "↩\u{fe0e}", "⏏\u{fe0e}", "⎋", "⇥"])
        for family in [FontFamily.monospace, .systemMono, .custom("Inter")] {
            #expect(KeyboardSymbols.ranges(text, family: family).isEmpty)
        }
        #expect(KeyboardSymbols.prefersAppleUI("⌘"))
        #expect(!KeyboardSymbols.prefersAppleUI("↩"))
    }

    @Test func aNamedOverrideSplitsTheRunButMonoDoesNot() {
        let text = "⌘⇧K"
        let ranges = KeyboardSymbols.ranges(text, family: .systemUI)
        let segments = ShapeStyles.segments(text: text, spanStyles: [
            SpanStyle(0, 3).family(.named("NarrowMono")), SpanStyle(3, 6).family(.mono)
        ], scriptRuns: [], keyboardRanges: ranges)
        #expect(segments.map(\.range) == [0..<3, 3..<6])
        #expect(segments.map(\.keyboard) == [false, true])
        #expect(!KeyboardSymbols.route("⌘", override: .named("NarrowMono")))
        #expect(KeyboardSymbols.route("⇧", override: .mono))
        #expect(KeyboardSymbols.route("⌥", override: nil))
    }

    #if !os(WASI)
    @Test func privateMonoSansUsesBundledProportionalFaceForKeys() throws {
        let inter = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        let plex = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "IBMPlexMono-Regular")))
        let system = TextSystem(config: FontConfig().fonts([inter, plex])
            .families("IBM Plex Mono", "IBM Plex Mono").systemFonts(false))
        let selection = try #require(system.localFontSelection)
        #expect(selection.faces["ibm plex mono"]?.first?.fixedPitch == true)
        #expect(selection.faces["inter"]?.first?.fixedPitch == false)
        let candidates = KeyboardSymbols.candidates(sans: "IBM Plex Mono", selection: selection,
            symbols: ["Noto Color Emoji", "IBM Plex Mono", "Inter"])
        #expect(candidates == ["Inter"])
        #if os(Linux) || canImport(CoreText)
        func shape(_ text: String, _ family: FontFamily, inline: Bool = false, named: Bool = false) -> ShapedText {
            var style = TextStyle(size: 24, family: family)
            if named { style.spanStyles = [SpanStyle(0, text.utf8.count).family(.named("IBM Plex Mono"))] }
            let spans = inline ? [TextSpan(text, monospace: true)] : nil
            return system.shape(text: text, spans: spans, style: style, maxWidth: nil, pixelScale: 1)
        }
        // Both fonts map ↩ with distinct advances, unlike symbols missing
        // from Plex which would exercise the provider's missing-glyph path.
        let mono = shape("↩", .monospace)
        let ui = shape("↩", .custom("Inter"))
        let inline = shape("↩", .systemUI, inline: true)
        let named = shape("↩", .systemUI, inline: true, named: true)
        #expect(abs(mono.size.x - ui.size.x) > 0.5)
        #expect(abs(shape("↩", .systemUI).size.x - ui.size.x) < 0.25)
        // layout/mono_cells.rs centers the proportional key glyph in a
        // single mono cell. Check the ink and the advance independently.
        #expect(abs(inline.size.x - mono.size.x) < 0.25)
        #expect(abs(named.size.x - mono.size.x) < 0.25)
        let inlineInk = try #require(inline.glyphs.first).rect.z
        let namedInk = try #require(named.glyphs.first).rect.z
        let uiInk = try #require(ui.glyphs.first).rect.z
        let monoInk = try #require(mono.glyphs.first).rect.z
        #expect(abs(inlineInk - uiInk) <= 1)
        #expect(abs(namedInk - monoInk) <= 1)
        #expect(abs(inlineInk - namedInk) > 1)
        #expect(abs(shape("↩", .custom("IBM Plex Mono")).size.x - mono.size.x) < 0.25)
        #expect(abs(shape("A→B", .systemUI, inline: true).size.x - shape("A→B", .monospace).size.x) < 0.25)
        #endif
    }

    @Test func mappedSymbolsDoNotScheduleFallback() {
        let system = TextSystem()
        system.setAsyncFallbackWaker { Issue.record("Covered keyboard symbols should not queue work") }
        let text = "⌘⇧⌥⌃⏎↩↵⌫⌦⎋⇥⇤⇪⇞⇟⌧⏏←→↑↓↖↘↗↙↔↕↪"
        system.prepareSystemFonts(text, style: .init(size: 14), spans: [TextSpan(text, monospace: true)])
        #expect(!system.asyncFallbacksReady)
        #expect(!system.followAsyncFallbacks())
    }
    #endif
}
