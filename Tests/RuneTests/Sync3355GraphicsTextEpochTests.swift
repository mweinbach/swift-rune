import Foundation
import Testing
@testable import Rune

/// Upstream 36b387414 (rune-text `fonts/families.rs`): `TextSystem::text_epoch` changes whenever
/// shaped caches are dropped, so retained layouts and painted quads re-shape.
@Suite("Sync3355GraphicsText: text epoch")
struct Sync3355GraphicsTextEpochTests {

    @Test("textEpoch changes on language and family changes, and stays put otherwise")
    func textEpochTracksDropShaped() {
        let text = TextSystem()
        let start = text.textEpoch
        #expect(text.textEpoch == start, "reading the epoch never advances it")
        _ = text.shape(text: "steady", style: TextStyle(size: 12), maxWidth: nil, pixelScale: 1, emitGlyphs: false)
        #expect(text.textEpoch == start, "shaping does not drop shaped caches")

        let target = text.language == "ja" ? "zh-Hans" : "ja"
        #expect(text.setLanguage(target))
        let afterLanguage = text.textEpoch
        #expect(afterLanguage != start, "a language change drops shaped text")
        #expect(!text.setLanguage(target))
        #expect(text.textEpoch == afterLanguage, "re-selecting the same language keeps the epoch")

        let fontBefore = text.currentFontEpoch
        if text.setFamilies(sans: "Helvetica", mono: "Menlo") {
            #expect(text.currentFontEpoch != fontBefore)
            #expect(text.textEpoch != afterLanguage, "a family switch drops shaped text")
        }
    }
}
