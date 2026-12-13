import RuneHeadless
import Testing

@Suite struct HeadlessSheetImportTests {
    @Test func sheetTypesAreAvailableStandalone() {
        let cfg = SheetConfig().desktopPresentation(.popover)
        var state = SheetState.withConfig(cfg)
        let event: SheetEvent = .open(detent: .large)
        let effects: [SheetEffect] = Array(state.step(event))
        #expect(effects == [.opened(.large)])
        #expect(state.phase == SheetPhase.open)
        let metrics = SheetMetrics(viewport: .init(320, 640))
        let layout: SheetLayout = metrics.layout(.medium, config: cfg)
        #expect(layout.height == 320)
        #expect(cfg.resolvePresentation(900) == SheetPresentation.popover)
        #expect(sheetKey("x") == "x-sheet")
        #expect(sheetLayerKey("x") == "x-layer")
        #expect(sheetGrabberKey("x") == "x-grabber")
    }
}
