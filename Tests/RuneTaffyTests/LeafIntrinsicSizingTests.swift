import Testing
@testable import RuneTaffy

@Test func intrinsicContentContributesBeforeFlexRowHeightIsClamped() throws {
    var tree = TaffyTree()
    let leaf = tree.newLeafWithSimpleMeasure(TaffyStyle(
        maxSize: Size(width: .auto, height: .length(9.5)), flexShrink: 0
    )) { _ in Size(width: 6, height: 15.75) }
    var column = TaffyStyle(size: Size(width: .length(100.5), height: .auto), flexDirection: .column)
    let root = try tree.newWithChildren(column, children: [leaf])
    for enabled in [false, true, false] {
        column.wholeRows = enabled
        try tree.setStyle(root, column)
        try tree.computeLayout(root, availableSpace: .maxContent)
        let containerHeight = try tree.unroundedLayout(root).size.height
        let rowHeight = try tree.unroundedLayout(leaf).size.height
        #expect(containerHeight == (enabled ? 16 : 15.75))
        #expect(rowHeight == (enabled ? 10 : 9.5))
    }
}

@Test func clampedContentWidthControlsWrappedLeafHeight() {
    var input = LayoutInput(
        runMode: .performLayout, sizingMode: .inherentSize, axis: .both,
        knownDimensions: .none, knownDimensionsAreDefinite: .true,
        parentSize: Size(width: 500, height: 600),
        availableSpace: Size(width: .definite(500), height: .definite(600)),
        verticalMarginsAreCollapsible: .false
    )
    var style = TaffyStyle(
        maxSize: Size(width: .length(344), height: .length(200)),
        padding: Rect(all: .length(8))
    )
    let result = computeLeafLayout(input, style: style) { _, available in
        #expect(available.width == .definite(328))
        #expect(available.height == .definite(184))
        return Size(width: 328, height: available.width == .definite(328) ? 140 : 100)
    }
    #expect(result.size == Size(width: 344, height: 156))
    style.boxSizing = .contentBox
    _ = computeLeafLayout(input, style: style) { _, available in
        #expect(available.width == .definite(344))
        #expect(available.height == .definite(200))
        return .zero
    }
    input.availableSpace = Size(width: .minContent, height: .maxContent)
    _ = computeLeafLayout(input, style: style) { _, available in
        #expect(available.width == .minContent)
        #expect(available.height == .maxContent)
        return .zero
    }
    input.sizingMode = .contentSize
    input.availableSpace = Size(width: .definite(500), height: .definite(600))
    _ = computeLeafLayout(input, style: style) { _, available in
        #expect(available.width == .definite(484))
        #expect(available.height == .definite(584))
        return .zero
    }
}

@Test func flexBasisAndMinimumUseTheConstrainedCrossAxis() {
    for align in [AlignItems.stretch, .start] {
        var store = LayoutEngine()
        store.beginCommit()
        var label = TaffyStyle.runeBase()
        label.setMaxWidth(.length(344))
        label.setPaddingAll(8)
        let child = store.syncNode(key: 2, nodeIndex: 1, style: label, measure: 1, forceMeasureDirty: false,
                                   childMark: store.beginChildren(), childrenDirty: false).0
        var parent = TaffyStyle.runeBase(.column)
        parent.setWidth(.length(500))
        parent.setAlignItems(align)
        let mark = store.beginChildren()
        store.pushChild(child)
        var root = store.syncNode(key: 1, nodeIndex: 0, style: parent, measure: nil, forceMeasureDirty: false,
                                  childMark: mark, childrenDirty: true).0
        store.endCommit(root: &root) { _, _ in }
        store.computeLayout(root: root, availableSpace: .maxContent) { input, _, _ in
            let w = input.knownDimensions.width ?? input.availableSpace.width.intoOption() ?? 1_000
            let height: Float = w <= 328 ? 140 : 100
            return .fromOuterSize(Size(width: w, height: input.knownDimensions.height ?? height))
        }
        let box = store.boxLayout(child)
        #expect(box.w == 344)
        #expect(box.h == 156)
        #expect(store.boxLayout(root).h == 156)
    }
}
