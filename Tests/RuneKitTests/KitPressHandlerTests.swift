import Testing
import Rune
@testable import RuneKit

@Suite("Shared action handles")
struct KitPressHandlerTests {
    @Test func controlsKeepTheOriginalIdentityAndDropDisabledHandlers() {
        let kit = Kit.neutral(dark: true)
        let handler = TxHandler { (state: inout Int) in state += 1 }
        let button = Button<Int>("Press").onPress(handler)
        let icon = IconButton<Int>(svg: kit.glyph.caretRight).onPress(handler)
        let row = ListRow<Int>("Open").onPress(handler)
        let headless = Headless.Button<Int>(el()).onPress(handler)
        let enabled = [button.build(kit), icon.build(kit), row.build(kit), headless.build()]
        var state = 0, tx = Tx()
        for control in enabled {
            #expect(control.handlers.onPress === handler)
            control.handlers.onClick?(&state, &tx)
        }
        #expect(state == enabled.count)
        let disabled = [button.disabled().build(kit), icon.disabled().build(kit),
                        row.disabled().build(kit), headless.disabled(true).build()]
        for control in disabled { #expect(control.handlers.onPress == nil) }
    }

    @Test func queuedActionsReplaceInOrder() {
        let last = TxHandler.any { $0.localOnly() }
        var actions = Acts<Int>()
        actions.press { $0 += 1 }
        actions.pressHandler(last)
        let node = actions.apply(el(), enabled: true)
        #expect(node.handlers.onPress === last)
        #expect(actions.apply(el(), enabled: false).handlers.onPress == nil)
    }
}
