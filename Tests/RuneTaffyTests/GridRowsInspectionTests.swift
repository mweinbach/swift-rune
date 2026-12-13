import Testing
@testable import RuneTaffy

private protocol GridStore {
    mutating func beginCommit()
    func beginChildren() -> Int
    mutating func pushChild(_ child: SlotId)
    mutating func syncNode(
        key: UInt64, nodeIndex: UInt32, style: TaffyStyle, measure: UInt64?,
        forceMeasureDirty: Bool, childMark: Int, childrenDirty: Bool
    ) -> (SlotId, Bool)
    mutating func finishFlatten()
    mutating func computeLayout(
        root: SlotId, availableSpace: Size<AvailableSpace>, rounding: Bool,
        measureLeaf: @escaping @Sendable (LayoutInput, Int?, TaffyStyle) -> LayoutOutput
    )
    mutating func setStyleAndMarkAncestors(_ slot: SlotId, style: TaffyStyle, ancestors: [SlotId])
    func detailedGridInfo(_ slot: SlotId) -> DetailedGridInfo?
    func firstBaseline(_ slot: SlotId) -> Float?
    func layout(_ slot: SlotId) -> Layout
}

extension LayoutStore: GridStore {}
extension BaselineLayoutStore: GridStore {}

@Suite("Responsive grid tracks and layout inspection")
struct GridRowsInspectionTests {
    private func mount<S: GridStore>(
        _ store: inout S, style: TaffyStyle, children: [TaffyStyle]
    ) -> (SlotId, [SlotId]) {
        store.beginCommit()
        let rootMark = store.beginChildren()
        var kids: [SlotId] = []
        for (index, item) in children.enumerated() {
            let mark = store.beginChildren()
            let (slot, _) = store.syncNode(
                key: UInt64(100 + index), nodeIndex: UInt32(index + 1), style: item,
                measure: 1, forceMeasureDirty: false, childMark: mark, childrenDirty: false)
            kids.append(slot)
        }
        for slot in kids { store.pushChild(slot) }
        let (root, _) = store.syncNode(key: 1, nodeIndex: 0, style: style, measure: nil,
                                       forceMeasureDirty: false, childMark: rootMark, childrenDirty: false)
        store.finishFlatten()
        return (root, kids)
    }

    private func layout<S: GridStore>(_ store: inout S, root: SlotId) {
        store.computeLayout(root: root, availableSpace: Size(width: .maxContent, height: .maxContent), rounding: false) {
            _, _, _ in
            var out = LayoutOutput.fromOuterSize(Size(width: 40, height: 20))
            out.firstBaselines = Point(x: nil, y: 14.5)
            return out
        }
    }

    @Test("Fit collapses trailing empty rows while fill keeps them")
    func rows() throws {
        func check<S: GridStore>(_ store: inout S, fit: Bool) throws -> DetailedGridInfo {
            var style = TaffyStyle.runeBase(.row)
            style.setWidth(length(80))
            style.setHeight(length(300))
            if fit { style.setAutoFitRows(100) } else { style.setAutoFillRows(100) }
            let (root, kids) = mount(&store, style: style, children: [.runeBase(.row), .runeBase(.row)])
            layout(&store, root: root)
            let heights = kids.map { store.layout($0).size.height }
            #expect(heights == (fit ? [150, 150] : [100, 100]))
            let info = try #require(store.detailedGridInfo(root))
            #expect(info.rows.explicitTracks == 3)
            #expect(info.rows.collapsedTracks == (fit ? [2..<3] : []))
            return info
        }
        var compact = LayoutStore()
        var baseline = BaselineLayoutStore()
        for fit in [true, false] {
            let a = try check(&compact, fit: fit)
            let b = try check(&baseline, fit: fit)
            #expect(a == b)
        }
    }

    @Test("Grid inspection records tracks and item spans, clears when stale and survives cache hits")
    func inspector() throws {
        func check<S: GridStore>(_ store: inout S) throws -> DetailedGridInfo {
            var grid = TaffyStyle.runeBase(.row)
            grid.setWidth(length(310))
            grid.setHeight(length(150))
            grid.setGap(10, 10)
            grid.setGridColumns([(100, 0), (0, 1)])
            grid.setGridRows([(40, 0), (0, 1)])
            let kids: [TaffyStyle] = [(0, 1, 0, 2), (1, 1, 0, 1), (1, 1, 1, 1)].map { col, cols, row, rows in
                var style = TaffyStyle.runeBase(.column)
                style.setGridPlace(col, cols, row, rows)
                return style
            }
            let (root, _) = mount(&store, style: grid, children: kids)
            #expect(store.detailedGridInfo(root) == nil)
            layout(&store, root: root)
            let info = try #require(store.detailedGridInfo(root))
            #expect(info.columns.positions == [Line(start: 0, end: 100), Line(start: 110, end: 310)])
            #expect(info.rows.positions == [Line(start: 0, end: 40), Line(start: 50, end: 150)])
            #expect(info.items == [
                DetailedGridItemsInfo(rowStart: 1, rowEnd: 3, columnStart: 1, columnEnd: 2),
                DetailedGridItemsInfo(rowStart: 1, rowEnd: 2, columnStart: 2, columnEnd: 3),
                DetailedGridItemsInfo(rowStart: 2, rowEnd: 3, columnStart: 2, columnEnd: 3)
            ])
            layout(&store, root: root)
            #expect(store.detailedGridInfo(root) == info)
            store.setStyleAndMarkAncestors(root, style: .runeBase(.column), ancestors: [])
            #expect(store.detailedGridInfo(root) == nil)
            let (again, _) = mount(&store, style: grid, children: kids)
            layout(&store, root: again)
            #expect(store.detailedGridInfo(again) == info)
            let (empty, _) = mount(&store, style: grid, children: [])
            #expect(store.detailedGridInfo(empty) == nil)
            return info
        }
        var compact = LayoutStore()
        var baseline = BaselineLayoutStore()
        let a = try check(&compact)
        let b = try check(&baseline)
        #expect(a == b)
    }

    @Test("Container and item setters remain independent while hidden")
    func hidden() {
        var style = TaffyStyle.runeBase(.row)
        style.setHidden(true)
        style.setEqualRows(0)
        style.setGridColumns([(40, 0), (0, 1)])
        #expect(style.display == .none)
        #expect(style.gridTemplateRows == [.fr(1)])
        let before = style.gridTemplateColumns
        style.setGridRows([(-10, 1), (40, -.infinity), (.nan, .nan)])
        #expect(style.gridTemplateColumns == before)
        #expect(style.gridTemplateRows == [.minmax(.length(0), .fr(1)), .length(40), .length(0)])
        style.setHidden(false)
        #expect(style.display == .grid)
        for bad: Float in [0, -1, .infinity, -.infinity, .nan] {
            style.setAutoFillRows(bad)
            #expect(style.gridTemplateRows == [.fr(1)])
            style.setAutoFitRows(bad)
            #expect(style.gridTemplateRows == [.fr(1)])
        }
        style.setGridRowTracks([.auto, .minContent, .maxContent])
        style.setGridAutoFlow(.columnDense)
        style.setHidden(true)
        let wrapper = style.takeBoxPlacement()
        #expect(wrapper.display == .none)
        #expect(style.display == .grid)
        #expect(style.gridTemplateRows == [.single(.auto), .single(.minContent), .single(.maxContent)])
        #expect(style.gridAutoFlow == .columnDense)
        #expect(style.gridTemplateColumns == before)
    }

    @Test("Layout containment suppresses the first baseline while paint containment preserves it")
    func contain() {
        var grid = TaffyStyle.runeBase(.row)
        let bytes = grid.heapBytes()
        var store = LayoutStore()
        for flags: Contain in [.none, .paint, .layout, .content, .strict, .none] {
            grid.setContain(flags)
            var wrapped = grid
            let outer = wrapped.takeBoxPlacement()
            #expect(outer.contain == .none)
            #expect(wrapped.contain == flags)
            let (root, _) = mount(&store, style: grid, children: [.runeBase(.row)])
            layout(&store, root: root)
            #expect(store.hasCachedLayout(root))
            #expect(store.firstBaseline(root) == (flags.contains(.layout) ? nil : 14.5))
            store.markAllDirty()
            #expect(store.firstBaseline(root) == nil)
            #expect(!store.hasCachedLayout(root))
        }
        #expect(grid.heapBytes() == bytes)
    }
}
