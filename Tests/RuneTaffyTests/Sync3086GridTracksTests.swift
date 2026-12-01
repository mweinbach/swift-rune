import Testing
@testable import RuneTaffy

@Suite("Sync 3086 Grid Columns and Placement (f5a7459ec)")
struct Sync3086GridTracksTests {
    // MARK: - Style setter invariants

    @Test("setGridColumns builds minmax/length tracks and clamps invalid inputs")
    func setGridColumnsBuildsTracks() {
        var style = CompactStyle.runeBase(.column)
        style.setGridColumns([
            (80.0, 1.0),
            (50.0, 0.0),
            (0.0, 2.0),
            (-10.0, -3.0),
            (.nan, .infinity),
            (.infinity, 1.5),
        ])
        #expect(style.display == .grid)
        #expect(style.gridTemplateColumns == [
            .minmax(.length(80.0), .fr(1.0)),
            .length(50.0),
            .minmax(.length(0.0), .fr(2.0)),
            .length(0.0),
            .length(0.0),
            .minmax(.length(0.0), .fr(1.5)),
        ])
    }

    @Test("setGridPlace converts 0-based coordinates and clamps bounds safely")
    func setGridPlaceConvertsAndClamps() {
        var style = CompactStyle.runeBase(.column)
        style.setGridPlace(0, 2, 1, 3)
        #expect(style.gridColumn == Line(start: .line(1), end: .span(2)))
        #expect(style.gridRow == Line(start: .line(2), end: .span(3)))

        // Spans under 1 clamp to 1; negative indices clamp to 0 (-> line 1).
        style.setGridPlace(-5, 0, -1, -3)
        #expect(style.gridColumn == Line(start: .line(1), end: .span(1)))
        #expect(style.gridRow == Line(start: .line(1), end: .span(1)))

        // Huge indices and spans clamp to Int16.max / UInt16.max without overflow.
        style.setGridPlace(Int(Int16.max) + 100, Int(UInt16.max) + 100, 1_000_000, 1_000_000)
        #expect(style.gridColumn == Line(start: .line(Int16.max), end: .span(UInt16.max)))
        #expect(style.gridRow == Line(start: .line(Int16.max), end: .span(UInt16.max)))
    }

    // MARK: - Layout behavior (ported from upstream grid_tracks_tests.rs)

    private static func layoutGrid(
        gridWidth: Float,
        columns: [(Float, Float)],
        children: [(height: Float, place: (Int, Int, Int, Int)?)]
    ) -> (grid: Layout, children: [Layout]) {
        var store = LayoutStore()
        store.beginCommit()
        let rootMark = store.beginChildren()
        var slots: [SlotId] = []
        slots.reserveCapacity(children.count)
        for (i, child) in children.enumerated() {
            let cm = store.beginChildren()
            var cs = CompactStyle.runeBase(.column)
            cs.setHeight(.length(child.height))
            if let p = child.place {
                cs.setGridPlace(p.0, p.1, p.2, p.3)
            }
            let (slot, _) = store.syncNode(
                key: 100 + UInt64(i),
                nodeIndex: UInt32(i + 1),
                style: cs,
                measure: nil,
                forceMeasureDirty: false,
                childMark: cm,
                childrenDirty: false
            )
            slots.append(slot)
        }
        for s in slots {
            store.pushChild(s)
        }
        var gridStyle = CompactStyle.runeBase(.column)
        gridStyle.setWidth(.length(gridWidth))
        gridStyle.setGridColumns(columns)
        let (root, _) = store.syncNode(
            key: 1,
            nodeIndex: 0,
            style: gridStyle,
            measure: nil,
            forceMeasureDirty: false,
            childMark: rootMark,
            childrenDirty: false
        )
        store.finishFlatten()
        store.computeLayout(
            root: root,
            availableSpace: Size(width: .definite(500.0), height: .definite(400.0))
        ) { _, _, _ in
            LayoutOutput.fromOuterSize(.zero)
        }
        return (store.layout(root), slots.map { store.layout($0) })
    }

    @Test("columns_take_their_share_above_their_minimum")
    func columnsTakeTheirShareAboveTheirMinimum() {
        let (_, kids) = Self.layoutGrid(
            gridWidth: 400.0,
            columns: [(200.0, 1.0), (0.0, 1.0), (40.0, 0.0)],
            children: [(10.0, nil), (10.0, nil), (10.0, nil)]
        )
        // 360 to share: 180 each, but the first's minimum is 200, so the second has the rest.
        #expect([kids[0].size.width, kids[1].size.width, kids[2].size.width] == [200.0, 160.0, 40.0])
        #expect([kids[0].location.x, kids[1].location.x, kids[2].location.x] == [0.0, 200.0, 360.0])
    }

    @Test("a_cell_over_two_rows_shares_its_height_among_them")
    func cellOverTwoRowsSharesItsHeightAmongThem() {
        let (grid, kids) = Self.layoutGrid(
            gridWidth: 200.0,
            columns: [(100.0, 0.0), (100.0, 0.0)],
            children: [
                (100.0, (0, 1, 0, 2)), // tall
                (20.0, (1, 1, 0, 1)),  // first
                (20.0, (1, 1, 1, 1)),  // second
            ]
        )
        #expect(kids[0].location.y == 0.0)
        #expect(kids[1].location.y == 0.0)
        #expect(kids[2].location.y == 50.0, "rows of 50 and 50, not 100 and 20")
        #expect(grid.size.height == 100.0)
    }

    @Test("a_cell_over_two_columns_is_as_wide_as_both")
    func cellOverTwoColumnsIsAsWideAsBoth() {
        let (_, kids) = Self.layoutGrid(
            gridWidth: 300.0,
            columns: [(0.0, 1.0), (0.0, 2.0)],
            children: [
                (10.0, (0, 2, 0, 1)), // head
                (10.0, (0, 1, 1, 1)), // left
                (10.0, (1, 1, 1, 1)), // right
                (10.0, (1, 0, 4, 0)), // later (0 spans clamp to 1)
            ]
        )
        #expect(kids[0].size.width == 300.0)
        #expect([kids[1].size.width, kids[2].size.width] == [100.0, 200.0])
        let later = kids[3]
        #expect(later.location.x == 100.0 && later.size.width == 200.0, "a span under 1 is 1")
        #expect(later.location.y >= 20.0, "below the rows before it: \(later)")
    }
}
