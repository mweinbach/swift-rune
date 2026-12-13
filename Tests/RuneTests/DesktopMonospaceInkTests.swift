#if os(Linux)
import Testing
@testable import Rune

@Suite("Pango fixed-pitch syntax ink")
struct DesktopMonospaceInkTests {
    @Test func coloringKeepsNeutralGeometryAndClusterOwners() {
        let system = TextSystem()
        let source = "fn fi(café) { مرحبا }\n// Ω"
        let spans = [TextSpan("fn", color: .white), TextSpan(" fi(café) { "),
                     TextSpan("مرحبا", color: .black), TextSpan(" }\n// Ω")]
        for family in [FontFamily.monospace, .custom(DefaultFonts.monoFamily)] {
            let style = TextStyle(size: 16, family: family)
            let neutral = system.shape(text: source, style: style, maxWidth: 128, pixelScale: 1.5)
            let syntax = system.shape(text: source, spans: spans, style: style, maxWidth: 128, pixelScale: 1.5)
            #expect(!neutral.glyphs.isEmpty)
            #expect(neutral.glyphs.map(\.rect) == syntax.glyphs.map(\.rect))
            #expect(neutral.glyphs.map(\.uv) == syntax.glyphs.map(\.uv))
            #expect(neutral.glyphs.map(\.atlasPage) == syntax.glyphs.map(\.atlasPage))
            #expect(neutral.glyphs.map(\.utf8Offset) == syntax.glyphs.map(\.utf8Offset))
            #expect(syntax.glyphs.contains { $0.color == .white })
            #expect(syntax.glyphs.contains { $0.color == .black })
        }
    }
}
#endif
