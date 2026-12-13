import Testing
import RuneHeadless

@Suite("Standalone RuneHeadless sortable API")
struct HeadlessSortableImportTests {
    @Test func moveWithoutAStyledList() {
        let row = SortableItemBounds("file", index: 0, rect: SIMD4(0, 0, 100, 20))
        let folder = SortableItemBounds("folder", index: 1, rect: SIMD4(0, 20, 100, 20)).acceptsDropOnto()
        var state = SortableState().axis(.vertical).dropOntoFraction(0.5)
        state.step(.pointerDown(itemIds: ["file"], index: 0, pointer: .init(50, 10)))
        state.step(.pointerMove(pointer: .init(50, 30), items: [row, folder]))
        #expect(state.target == SortableTarget(index: 0, dropOnto: "folder"))
        let effects: [SortableEffect] = Array(state.step(.pointerUp()))
        #expect(effects == [.commitDropOnto(SortableDropOnto(itemIds: ["file"], targetId: "folder"))])
        var files = ["file", "folder"]
        let changed = applySingleMove(&files, from: 0, to: 1)
        #expect(changed && files == ["folder", "file"])
        #expect(sortableDragSlop == 4)
    }
}
