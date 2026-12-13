@testable import Rune
@testable import RuneKit
import Testing

@Suite("Diff appearance and contrast")
struct DiffLookTests {
    @Test(arguments: [true, false])
    func frozenKitAndNeutralCoverEverySlot(dark: Bool) {
        let kit = Kit.neutral(dark: dark)
        let base = DiffLook.fromKit(kit)
        #expect(base == DiffLook.neutral(dark: dark))
        #expect(Set(base.swatches.keys) == Set(DiffSlot.allCases))
        #expect(base.swatches == DiffPaints(kit).colors)
        #expect(base.swatches[.addBar] == kit.c.success.icon)
        #expect(base.swatches[.removeBar] == kit.c.danger.icon)
        #expect(base.swatches[.addCount] == kit.c.success.fg)
        #expect(base.swatches[.removeCount] == kit.c.danger.fg)
        let marker = Color.rgba8(123, 221, 99, 71)
        let overridden = base.bg(marker).text(marker).muted(marker).faint(marker).border(marker)
            .header(marker).hover(marker).added(marker, marker, marker)
            .addedBar(marker).addedNumber(marker).addedCount(marker)
            .removed(marker, marker, marker).removedBar(marker).removedNumber(marker).removedCount(marker)
            .gap(marker).separator(marker).empty(marker)
            .selected(marker, marker).selection(marker).accent(marker, marker)
        for slot in DiffSlot.allCases { #expect(overridden.swatches[slot] == marker) }
        #expect(Set([base, overridden]).count == 2)
    }

    @Test(arguments: [true, false])
    func increasedContrastStrengthensWashAndKeepsSevenToOne(dark: Bool) throws {
        let kit = Kit.neutral(dark: dark)
        let base = DiffPaints(kit)
        let stronger = DiffPaints(kit.increasedContrast())
        let pole = dark ? Color.white : .black
        for slot in [DiffSlot.addLine, .addGutter, .addWord, .removeLine, .removeGutter, .removeWord, .selected, .selectedGutter] {
            #expect(stronger[slot] != base[slot])
            #expect(stronger[slot].a == 1)
            #expect(stronger[slot].contrastRatio(with: pole) >= 7)
        }
        #expect(stronger[.addNumber].contrastRatio(with: stronger[.addGutter]) >= 7)
        #expect(stronger[.removeNumber].contrastRatio(with: stronger[.removeGutter]) >= 7)
        let theme = SyntaxTheme.fromKit(kit)
        let spans = DiffViewHelpers.mergeCodeSpans(code: "abc", offsetMap: nil,
            highlights: [SyntaxHighlight(range: 0..<3, paint: .kind(.keyword))], changedRanges: [1..<2],
            defaultColor: stronger[.text], syntaxTheme: theme, wordBg: stronger[.removeWord],
            lineBg: stronger[.removeLine], contrastFloor: 7)
        #expect(spans.map(\.text).joined() == "abc")
        for span in spans {
            let fg = try #require(span.color)
            #expect(fg.contrastRatio(with: span.background ?? stronger[.removeLine]) >= 7)
        }
    }

    private struct State {
        var kit = Kit.neutral(dark: false)
        var diff = DiffState(diff: FileDiff.fromTexts(path: "a.rs", old: "context\nlet old = 1;\n", new: "context\nlet new = 2;\n"))
        var look = DiffLook()
    }

    @Test @MainActor
    func customRolesAndPaletteChangesInvalidateMountedRows() throws {
        let rt = Runtime(state: State(), viewport: Vec2(680, 320)) { s, cx in
            DiffView<State>(key: "review", kit: s.kit, state: \.diff).look(s.look).build(state: s, cx: cx)
        }
        func frame(_ at: Double) {
            for n in 0...20 { rt.frame(at: at + Double(n) / 30) }
        }
        frame(0)
        let add = Color.rgba8(0x3e, 0x51, 0x39, 255)
        let remove = Color.rgba8(0xca, 0x39, 0x83, 255)
        rt.update(at: 1) { s, _ in s.kit.roles.added = add; s.kit.roles.removed = remove }
        frame(1)
        #expect(rt.element(byKey: "review-adds")?.textColor == add)
        #expect(rt.element(byKey: "review-dels")?.textColor == remove)
        func bar(_ row: Int) throws -> Color? {
            let strip = try #require(rt.element(byKey: "review-gutter-\(row)"))
            return rt.elements().first { $0.path.hasPrefix(strip.path + "/") && $0.rect[2] == 3 }?.fill
        }
        #expect(try bar(2) == add)
        #expect(try bar(1) == remove)
        rt.update(at: 2) { s, _ in
            s.look = s.look.header(add).added(remove, add, .white).addedBar(remove)
                .addedCount(remove).addedNumber(.black).removedCount(add).selected(.black, .white)
        }
        frame(2)
        #expect(rt.element(byKey: "review-header")?.fill == add)
        #expect(rt.element(byKey: "review-row-2")?.fill == remove)
        #expect(rt.element(byKey: "review-gutter-2")?.fill == add)
        #expect(rt.element(byKey: "review-adds")?.textColor == remove)
        #expect(rt.element(byKey: "review-dels")?.textColor == add)
        #expect(rt.element(byKey: "review-n-2")?.textColor == .black)
        #expect(try bar(2) == remove)
        rt.update(at: 3) { s, _ in s.diff.select(.line(DiffLineRef(side: .new, line: 2))) }
        frame(3)
        #expect(rt.element(byKey: "review-row-2")?.fill == .black)
        #expect(rt.element(byKey: "review-gutter-2")?.fill == .white)
    }
}
