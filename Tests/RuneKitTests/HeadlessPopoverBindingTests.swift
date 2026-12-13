@testable import Rune
import RuneKit
import Testing

@Suite struct HeadlessPopoverBindingTests {
    @Test func nonmodalBackdropTracksAnchorAndHandlesWheelBelow() throws {
        let close = TxHandler { (count: inout Int) in count += 1 }
        var layer: [El<Int>] = []
        let trigger = Headless.Popover<Int>("date")
            .onCloseHandler(close).modal(false).modalWheelOutside(true)
            .trigger(text("Open")).controls(false).content(row()).open(true).build(layer: &layer)
        #expect(trigger.keyId == "date-trigger")
        #expect(trigger.children.first?._cold?.a11yControls == nil)
        try #require(layer.count == 2)
        #expect(layer[0].anchor?.key == "date-trigger")
        #expect(layer[0].anchor?.backdrop == true)
        #expect(layer[0]._cold?.wheelDismissBelow == true)
        #expect(!layer[1].isModal)
        #expect(layer[1].handlers.onEscape != nil)
        #expect(layer[1]._cold?.modalWheelOutside != true)
    }

    @Test func customDismissalKeepsEscapeAndWheelPolicy() throws {
        var layer: [El<Bool>] = []
        let close = TxHandler { (flag: inout Bool) in flag = true }
        let policy = Dismiss<Bool>.outsideOnlyHandler("outside", close).modalWheelOutside(true)
        _ = Headless.Popover<Bool>("split").dismiss(policy).open(true).build(layer: &layer)
        try #require(layer.count == 2)
        #expect(layer[0].keyId == "outside" && layer[0]._cold?.wheelDismissBelow == true)
        #expect(layer[1].handlers.onEscape == nil)
        layer.removeAll()
        let modal = Dismiss<Bool>.modalHandler("modal", close).modalWheelOutside(true)
            .mountAnchored(row(), anchorKey: "split-trigger", layer: &layer)
        #expect(layer.count == 1)
        #expect(layer.first?.anchor == nil)
        #expect(layer.first?._cold?.wheelDismissBelow != true)
        #expect(modal.isModal && modal._cold?.modalWheelOutside == true)
    }

    @Test func scaledCalendarAndFieldSlotsTrackKitTextScale() throws {
        struct State { var date = DateFieldState(DateValue(2026, 4, 15)) }
        let kit = Kit.neutral(dark: true).withTextScale(1.5)
        let rt = Runtime(state: State(), viewport: Vec2(460, 580), pixelScale: 1) { state, _ in
            var layer: [El<State>] = []
            let field = DateField(state.date, \State.date).key("date").width(nil).build(kit, layer: &layer)
            let calendar = DatePicker<State>(DatePickerState(state.date.value)).key("calendar").build(kit)
            return RuneKit.root(col().gap(8).child(field).child(calendar), layer)
        }
        _ = rt.frame(at: 0)
        let nodes = rt.elements()
        let calendar = try #require(nodes.first { $0.key == "calendar" })
        let cell = try #require(nodes.first { $0.key == "calendar-day-2026-04-15" })
        let year = try #require(nodes.first { $0.key == "date-year" })
        #expect(abs(calendar.rect[2] - (kit.textSize(32) * 7 + 12)) < 0.1)
        #expect(abs(cell.rect[2] - kit.textSize(32)) < 0.1)
        #expect(abs(cell.rect[3] - kit.textSize(28)) < 0.1)
        #expect(year.rect[2] >= kit.textSize(36))
    }
}
