import Testing
@testable import RuneTaffy

@Suite("Grid auto-fit and auto-fill columns")
struct GridAutoColumnsTests {
    private static func layoutCompact(
        store: inout LayoutStore,
        gridStyle: CompactStyle,
        count: Int,
        width: Float
    ) -> (SlotId, [SlotId]) {
        store.beginCommit()
        let mark = store.beginChildren()
        var kids: [SlotId] = []
        kids.reserveCapacity(count)
        for i in 0..<count {
            let cm = store.beginChildren()
            var cs = CompactStyle.runeBase(.column)
            cs.setHeight(length(60))
            let (slot, _) = store.syncNode(
                key: 10 + UInt64(i),
                nodeIndex: UInt32(i + 1),
                style: cs,
                measure: nil,
                forceMeasureDirty: false,
                childMark: cm,
                childrenDirty: false
            )
            kids.append(slot)
        }
        for k in kids {
            store.pushChild(k)
        }
        let (root, _) = store.syncNode(
            key: 1,
            nodeIndex: 0,
            style: gridStyle,
            measure: nil,
            forceMeasureDirty: false,
            childMark: mark,
            childrenDirty: false
        )
        store.finishFlatten()
        store.computeLayout(
            root: root,
            availableSpace: Size(width: .definite(width), height: .definite(400))
        ) { _, _, _ in
            LayoutOutput.fromOuterSize(.zero)
        }
        return (root, kids)
    }

    private static func layoutBaseline(
        store: inout BaselineLayoutStore,
        gridStyle: CompactStyle,
        count: Int,
        width: Float
    ) -> (SlotId, [SlotId]) {
        store.beginCommit()
        let mark = store.beginChildren()
        var kids: [SlotId] = []
        kids.reserveCapacity(count)
        for i in 0..<count {
            let cm = store.beginChildren()
            var cs = CompactStyle.runeBase(.column)
            cs.setHeight(length(60))
            let (slot, _) = store.syncNode(
                key: 10 + UInt64(i),
                nodeIndex: UInt32(i + 1),
                style: cs,
                measure: nil,
                forceMeasureDirty: false,
                childMark: cm,
                childrenDirty: false
            )
            kids.append(slot)
        }
        for k in kids {
            store.pushChild(k)
        }
        let (root, _) = store.syncNode(
            key: 1,
            nodeIndex: 0,
            style: gridStyle,
            measure: nil,
            forceMeasureDirty: false,
            childMark: mark,
            childrenDirty: false
        )
        store.finishFlatten()
        store.computeLayout(
            root: root,
            availableSpace: Size(width: .definite(width), height: .definite(400))
        ) { _, _, _ in
            LayoutOutput.fromOuterSize(.zero)
        }
        return (root, kids)
    }

    @Test func autoFitAndAutoFillColumnsRoundTripAndMatchBaseline() {
        let modes: [(RepetitionCount, (inout CompactStyle, Float) -> Void)] = [
            (.autoFit, { $0.setAutoFitColumns($1) }),
            (.autoFill, { $0.setAutoFillColumns($1) }),
        ]
        for (count, apply) in modes {
            var cs = CompactStyle.runeBase(.row)
            apply(&cs, 240)
            var expected = CompactStyle.runeBase(.row)
            expected.display = .grid
            expected.gridTemplateColumns = [repeatTracks(count, [minmax(.length(240), .fr(1))])]
            #expect(cs.display == .grid)
            #expect(cs == expected)
            #expect(cs.gridTemplateColumns == expected.gridTemplateColumns)

            for bad: Float in [0, -24, .nan, .infinity, -.infinity] {
                var fb = CompactStyle.runeBase(.row)
                apply(&fb, bad)
                #expect(fb.display == .grid)
                #expect(fb.gridTemplateColumns == [.fr(1)])
            }

            // Scroll wrapper extraction keeps grid display and auto-repeat tracks on the inner style.
            var wrapped = cs
            wrapped.setWidth(length(980))
            let outer = wrapped.takeBoxPlacement()
            #expect(outer.display == .flex)
            #expect(wrapped.display == .grid)
            #expect(wrapped.gridTemplateColumns == expected.gridTemplateColumns)
        }

        var comp = LayoutStore()
        var base = BaselineLayoutStore()
        for (modeFit, items) in [(true, 5), (true, 2), (false, 2)] {
            for width: Float in [980, 500, 1200, 180] {
                var style = CompactStyle.runeBase(.row)
                style.setWidth(length(width))
                style.setGap(12, 12)
                if modeFit {
                    style.setAutoFitColumns(240)
                } else {
                    style.setAutoFillColumns(240)
                }
                let (cr, ck) = Self.layoutCompact(store: &comp, gridStyle: style, count: items, width: width)
                let (br, bk) = Self.layoutBaseline(store: &base, gridStyle: style, count: items, width: width)
                #expect(comp.boxLayout(cr) == base.boxLayout(br), "root mismatch at w=\(width)")
                for i in 0..<items {
                    #expect(comp.boxLayout(ck[i]) == base.boxLayout(bk[i]), "child \(i) mismatch at w=\(width)")
                }

                // Verify CSS Grid auto-fit vs auto-fill track sizing math directly:
                // At w=980, gap=12, min=240 -> 3 tracks.
                // - auto-fit with 2 items collapses the 3rd track + its gutter -> 2 tracks of (980 - 12)/2 = 484.
                // - auto-fill with 2 items keeps the 3rd empty track -> 3 tracks of (980 - 24)/3 = 318.6667.
                if width == 980 && items == 2 {
                    let expectedColW: Float = modeFit ? (980 - 12) / 2 : (980 - 24) / 3
                    #expect(abs(comp.boxLayout(ck[0]).w - expectedColW) < 0.01)
                    #expect(abs(comp.boxLayout(ck[1]).w - expectedColW) < 0.01)
                    #expect(abs(comp.boxLayout(ck[1]).x - (expectedColW + 12)) < 0.01)
                }
                // At w=1200, gap=12, min=240 -> 4 tracks.
                // - auto-fit with 2 items collapses 2 empty tracks -> 2 tracks of (1200 - 12)/2 = 594.
                // - auto-fill with 2 items keeps all 4 tracks -> 4 tracks of (1200 - 36)/4 = 291.
                if width == 1200 && items == 2 {
                    let expectedColW: Float = modeFit ? (1200 - 12) / 2 : (1200 - 36) / 4
                    #expect(abs(comp.boxLayout(ck[0]).w - expectedColW) < 0.01)
                    #expect(abs(comp.boxLayout(ck[1]).w - expectedColW) < 0.01)
                }
            }
        }
    }
}
