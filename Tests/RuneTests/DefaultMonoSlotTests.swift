@testable import Rune
import Testing

struct DefaultMonoSlotTests {
    #if os(Linux) || os(Windows) || os(macOS)
    @Test("The native mono default resolves like ui-monospace, preserving explicit family overrides")
    func nativeMonoSlot() {
        let font = TextStyle(size: 13).mono()
        func widths(_ family: String) -> [Float] {
            var out: [Float] = []
            withFontFamilies(sans: "Inter", mono: family) {
                let ts = TextSystem()
                out = ["WWWWW", "iiiii", "\t   let padding_prefix_for_side_by_side_scroll = \"OLD_MARK\";",
                       "\t   let padding_prefix_for_side_by_side_scroll = \"NEW_MARK\";"].map {
                    ts.measure($0, style: font, maxWidth: nil, pixelScale: 2).x
                }
            }
            return out
        }
        let implicit = widths("")
        #expect(implicit == widths("ui-monospace"))
        #expect(implicit[0] == implicit[1])
        #expect(implicit[2] == implicit[3])
        let proportional = widths("Inter")
        #expect(proportional[0] > proportional[1])
        #expect(proportional[2] != proportional[3])
        #expect(widths("") == implicit)
    }
    #endif
}
