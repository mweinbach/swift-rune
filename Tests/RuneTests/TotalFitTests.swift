import Testing
@testable import Rune

@Suite struct TotalFitTests {
    @Test func optsInWithoutAffectingOrdinaryJustification() {
        let normal = TextStyle().wrapped().justify()
        let style = normal.justifyTotalFit()
        #expect(!normal.isTotalFit)
        #expect(normal != style)
        #expect(style.justify() == normal)
        #expect(El<Int>().justifyTotalFit().textStyle.isTotalFit)
        let lines = TotalFit.lines("aaa bbb", width: 51, style: style, rtl: false,
                                   base: 0, utf16: false, protected: []) { ch, _, _ in ch == " " ? 4 : 8 }
        #expect(lines?.count == 1)
        #expect(lines?.first?.spacing == -1)
        #expect(lines?.first?.setWidth == 51)
    }

    @Test func preservesOffsetsAndProtectedGaps() throws {
        let text = "éé aa bb cc"
        let style = TextStyle().wrapped().justifyTotalFit()
        let lines = try #require(TotalFit.lines(text, width: 20, style: style, rtl: false,
            base: 20, utf16: false, protected: [25..<30]) { ch, _, _ in ch == " " ? 4 : 8 })
        #expect(lines.map(\.text).joined() == text)
        #expect(lines.contains { $0.text.contains("aa bb") })
        #expect(lines.last?.end == 20 + text.utf8.count)
        let rtl = TotalFit.lines(text, width: 30, style: style, rtl: true,
                                 base: 0, utf16: false, protected: []) { _, _, _ in 1 }
        #expect(rtl == nil)
    }

    @Test func shapingUsesChosenBreaksAndKeepsParagraphOffsets() {
        let ts = TextSystem()
        let style = TextStyle(size: 20).wrapped()
        let pair = "east west"
        func layout(_ value: String, _ font: TextStyle, _ width: Float?) -> ShapedText {
            ts.shape(text: value, style: font, maxWidth: width, pixelScale: 1, emitGlyphs: true, pretty: false)
        }
        let width = layout(pair, style, nil).size.x - 1
        let totalFit = style.justifyTotalFit()
        let fitted = layout(pair, totalFit, width)
        #expect(fitted.lineCount == 1)
        #expect(layout(pair, style.justify(), width).lineCount == 2)
        let two = layout(pair + "\n" + pair, totalFit, width)
        #expect(two.textTestLines.map(\.utf8Start) == [0, pair.utf8.count + 1])
        #expect(two.textTestLines.map(\.text) == [pair, pair])
    }
}
