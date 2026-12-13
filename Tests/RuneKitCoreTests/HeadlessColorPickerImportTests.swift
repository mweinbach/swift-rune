import RuneHeadless
import Testing

@MainActor
struct HeadlessColorPickerImportTests {
    @Test func colorMathAndPickerAreAvailableWithoutStyledKit() throws {
        let color = try #require(Hsva.fromHex("#3366ff80"))
        let picker = ColorPicker<Int>.withAlpha(color)
            .labels { $0 == .blue ? "Bleu" : nil }
            .onCommit { count, _, _ in count += 1 }
        #expect(picker.labelText(.blue) == "Bleu")
        #expect(picker.labelText(.format(.hex)) == "Hex")
        #expect(picker.liveHsv.get().hex() == "#3366ff")
        #expect(percentU8(picker.liveAlpha.get()) == 50)
        #expect(unpackSV(packSV(1, 0)).s == 1)
        #expect(ColorFormat.rgb.toggle() == .hex)
        #expect(stepAlpha(0.5, 1) == 0.51)
        var draft = HexDraft()
        stepHex(&draft, .edited)
        #expect(Array(stepHex(&draft, .commitAsked(force: false))) == [.commit])
    }
}
