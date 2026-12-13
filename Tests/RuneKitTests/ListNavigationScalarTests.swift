import Rune
import RuneKit
import Testing

@Suite("List type selection")
struct ListNavigationScalarTests {
    @Test func unicodeScalarsAndContextualSigmaUseTheSameFoldingForTreeAndRoving() {
        let values = ["Alpha", "Éclair", "ñandú", "ΟΣ", "İzmir", "e\u{301}cole", "Zulu"]
        for (needle, expected): (String, Int?) in [
            ("alp", 0), ("écl", 1), ("ñan", 2), ("ος", 3), ("οσ", nil),
            ("i", 4), ("i\u{307}z", 4), ("e", 5), ("zulu", 6), ("alphabet", nil)
        ] {
            let index = KitListNav.typeSelect(prefix: needle, at: nil, len: values.count) { values[$0] }
            #expect(index == expected)
            var focus = RovingFocus()
            let roving = focus.typeAhead(needle, now: 1, len: values.count,
                                         labelAt: { values[$0] }, isDisabled: { _ in false })
            #expect(roving == expected)
        }
    }

    @Test func typeAheadRetainsReturnedPrefixesAcrossAppendPauseAndReset() {
        var type = TypeAhead()
        let original = type.step("LONG-ASCII-PREFIX", now: 0)
        let extended = type.step("ΟΣ", now: KitListNav.typePause)
        let fresh = type.step("Next", now: KitListNav.typePause * 2 + 0.01)
        type.reset()
        #expect(original == "long-ascii-prefix")
        #expect(extended == "long-ascii-prefixος")
        #expect(fresh == "next")
        #expect(type == .idle)
        let pasted = type.step("abc123", now: 3)
        #expect(pasted == "abc123")
    }

    @Test func cycleSearchWrapsPastDisabledAndHandlesAnOversizedPreviousIndex() {
        let values = ["Água", "Lime", "Árbol", "Ámbar"]
        var focus = RovingFocus().active(0)
        let index = focus.typeAhead("áá", now: 1, len: values.count,
                                    labelAt: { values[$0] }, isDisabled: { $0 == 2 })
        #expect(index == 3)
        #expect(KitListNav.typeSelect(prefix: "áá", at: .max, len: values.count) { values[$0] } == 0)
        #expect(NavStep.pageDown(.max).target(at: 2, len: 12, wrap: false) == 11)
        #expect(NavStep.pageUp(.max).target(at: 2, len: 12, wrap: false) == 0)
        #expect(KitListNav.pageSize(viewport: .infinity, rowHeight: 20) == Int.max - 1)
    }
}
