import RuneHeadless
import Testing

@Suite("Standalone row gestures")
struct HeadlessSwipeRowImportTests {
    @Test func stateAndKeys() {
        let config = SwipeConfig.default.trailingFullSwipe(false)
        var row: Headless.SwipeState<String> = SwipeState(config: config)
        let bounds: SwipeRowBounds = .init(rowWidth: 300, leadingCount: 1, trailingCount: 1, config: config)
        row.step(.dragStart(id: "mail", bounds: bounds, now: 0))
        row.step(.dragEnd(id: "mail", logicalDX: -260, bounds: bounds, now: 1))
        #expect(row.offsetFor("mail") == -DEFAULT_ACTION_WIDTH)
        #expect(row.openRow?.side == SwipeSide.trailing)
        #expect(swipeContentKey("mail") == "mail-content")
        #expect(swipeActionKey("mail", "archive") == "mail-action-archive")
        #expect(swipeMenuKey("mail") == "mail-context-menu")
    }
}
