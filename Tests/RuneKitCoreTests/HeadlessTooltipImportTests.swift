import RuneHeadless
import Testing

@Suite struct HeadlessTooltipImportTests {
    @Test func timingDefaultsAndKeys() {
        var state = TooltipState()
        let effects = Array(state.step(.triggerEnter(now: 0)))
        #expect(effects == [.wakeAt(DEFAULT_TOOLTIP_OPEN_DELAY)])
        #expect(state.phase == .opening(due: DEFAULT_TOOLTIP_OPEN_DELAY))
        #expect(tooltipKey("save") == "save-tooltip" && hoverCardKey("user") == "user-card")
        let _ = Tooltip<Int>("save").open().onEscape { $0 += 1; _ = $1 }
        let _ = HoverCard<Int>("preview").role("dialog").description("Details").describedBy()
    }
}
