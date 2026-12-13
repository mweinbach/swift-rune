import Testing
@testable import RuneTaffy

@Suite("Three tiers of retained layout styles")
struct BoxModelStyleTests {
    @Test func boxValuesKeepExactUnitsAndCollapseBackToInline() {
        #expect(MemoryLayout<CompactStyle>.stride <= 48)
        #expect(CompactStyle.boxModelBytes <= 128)
        let base = CompactStyle.runeBase()
        var model = base
        let precise = Float(bitPattern: 0x3eab_cdef)
        let margin = Rect<LengthPercentageAuto>(left: .percent(precise), right: .length(-2), top: .auto, bottom: .percent(0.8))
        let inset = Rect<LengthPercentageAuto>(left: .auto, right: .percent(0.4), top: .length(-2), bottom: .auto)
        let border = Rect<LengthPercentage>(left: .percent(0.2), right: .length(8), top: .percent(precise), bottom: .percent(1))
        model.margin = margin
        model.inset = inset
        model.border = border
        model.position = .fixed
        model.aspectRatio = precise
        model.contain = .paint
        model.flexGrow = precise
        model.flexShrink = 1 + precise
        model.flexBasis = .percent(precise)
        model.gap = Size(width: .length(precise), height: .percent(precise))
        model.justifySelf = .center
        model.gridAutoFlow = .columnDense
        model.setGridPlace(2, 3, 1, 2)
        #expect(model.storageTier == .boxModel)
        #expect(model.heapBytes() == CompactStyle.boxModelBytes)
        #expect(model.margin == margin && model.inset == inset && model.border == border)
        #expect(model.position == .fixed)
        #expect(model.aspectRatio?.bitPattern == precise.bitPattern)
        #expect(model.flexGrow == precise && model.flexShrink == 1 + precise)
        #expect(model.gap == Size(width: .length(precise), height: .percent(precise)))
        #expect(model.gridColumn == Line(start: .line(3), end: .span(3)))
        #expect(model.gridRow == Line(start: .line(2), end: .span(2)))
        let saved = model
        model.margin = base.margin
        model.inset = base.inset
        model.border = base.border
        model.position = .relative
        model.aspectRatio = nil
        model.contain = .none
        model.flexGrow = base.flexGrow
        model.flexShrink = base.flexShrink
        model.flexBasis = base.flexBasis
        model.gap = base.gap
        model.justifySelf = nil
        model.gridAutoFlow = .row
        model.gridColumn = base.gridColumn
        model.gridRow = base.gridRow
        #expect(model.storageTier == .inline)
        #expect(model.heapBytes() == 0)
        #expect(model == base)
        #expect(saved.margin == margin)
        #expect(saved.storageTier == .boxModel)
    }

    @Test func templatesAndNamedOrIntrinsicValuesUseFullStorageOnlyWhileNeeded() {
        var model = CompactStyle.runeBase()
        model.setGridCell(2)
        #expect(model.storageTier == .boxModel)
        let retained = model
        model.setEqualColumns(4)
        #expect(model.storageTier == .full)
        #expect(model.heapBytes() > retained.heapBytes())
        model.gridTemplateColumns = []
        model.display = retained.display
        #expect(model.storageTier == .boxModel)
        #expect(model == retained)
        model.gridColumn = Line(start: .namedLine("start", 2), end: .namedSpan("hero", 1))
        #expect(model.storageTier == .full)
        #expect(model.gridColumn.end == .namedSpan("hero", 1))
        model.gridColumn = retained.gridColumn
        #expect(model.storageTier == .boxModel)
        model.minSize.width = .minContent
        #expect(model.storageTier == .full)
        model.minSize = retained.minSize
        #expect(model.storageTier == .boxModel)
        model.boxSizing = .contentBox
        #expect(model.storageTier == .full)
        model.boxSizing = .borderBox
        #expect(model == retained)
        #expect(Set([model, retained]).count == 1)
    }

    @Test func copiesShareUntilMutationAndCountSharedStorageOnce() {
        var model = CompactStyle.runeBase()
        model.setMarginX(5)
        var hot = model
        hot.alignItems = .center
        var seen = Set<UnsafeRawPointer>()
        #expect(model.heapBytes(seen: &seen) == model.heapBytes())
        #expect(hot.heapBytes(seen: &seen) == 0)
        hot.setMarginLeft(8)
        #expect(hot.heapBytes(seen: &seen) == hot.heapBytes())
        #expect(hot.margin.left == .length(8))
        #expect(model.margin.left == .length(5))
        var grid = model
        grid.setEqualRows(3)
        let gridCopy = grid
        #expect(grid.heapBytes(seen: &seen) == grid.heapBytes())
        #expect(gridCopy.heapBytes(seen: &seen) == 0)
        grid.setMarginLeft(12)
        #expect(grid.heapBytes(seen: &seen) == CompactStyle.boxModelBytes)
        #expect(gridCopy.margin.left == .length(5))
        #expect(grid.gridTemplateRows == gridCopy.gridTemplateRows)
    }

    @Test func takePlacementPreservesInnerTrackStorageAndSeparatesOuterProperties() {
        var grid = CompactStyle.runeBase()
        grid.setEqualRows(4)
        grid.setMarginY(11)
        grid.setGridPlace(2, 3, 4, 1)
        grid.setHidden(true)
        let original = grid
        let outer = grid.takeBoxPlacement()
        #expect(outer.storageTier == .boxModel)
        #expect(outer.margin == original.margin)
        #expect(outer.display == .none)
        #expect(outer.gridRow == original.gridRow && outer.gridColumn == original.gridColumn)
        #expect(grid.storageTier == .full)
        #expect(grid.gridTemplateRows == original.gridTemplateRows)
        #expect(grid.display == .grid)
        #expect(grid.margin == Rect(all: .zero))
        #expect(grid.gridColumn == Line(start: .auto, end: .auto))
    }
}
