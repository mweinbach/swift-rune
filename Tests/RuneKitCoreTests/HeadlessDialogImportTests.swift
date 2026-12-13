import RuneHeadless
import Testing

@Suite struct HeadlessDialogImportTests {
    @Test func dismissalFunctionsAvailableWithJustTheHeadlessImport() {
        var layer = [
            outsideDismiss("one") { (state: inout Int) in state += 1 },
            outsideDismissTx("two") { (state: inout Int, _) in state += 2 }
        ]
        layer.append(outsideDismissHandler("three", .init { (state: inout Int, _) in state += 3 }))
        let body = Dialog<Int>.focusShield()
        let listeners = [
            escapeDismiss(body) { $0 += 4 },
            escapeDismissTx(body) { state, _ in state += 5 },
            escapeDismissHandler(body, .init { (state: inout Int, _) in state += 6 })
        ]
        for surface in listeners {
            #expect(surface.handlers.onEscape != nil)
            #expect(!surface.isModal)
        }
        let modals: [Dismiss<Int>] = [
            modalDismiss("four") { $0 += 7 },
            modalDismissTx("five") { state, _ in state += 8 },
            modalDismissHandler("six", .init { (state: inout Int, _) in state += 9 })
        ]
        for modal in modals {
            let surface = modal.mount(body, layer: &layer)
            #expect(surface.isModal && surface.modalClickOutside)
            #expect(surface.handlers.modalDismiss != nil)
        }
        #expect(layer.compactMap(\.keyId) == ["one", "two", "three", "four", "five", "six"])
    }

    @Test func unstyledModalAndAlertBuildersAreAvailable() {
        var layer = [Dialog<Int>.focusShield()]
        layer.removeAll()
        Dialog<Int>("one").open().content(Dialog<Int>.focusShield()).onClose { $0 += 1 }.build(&layer)
        #expect(layer.compactMap(\.keyId) == ["one-scrim", "one-layer"])
        AlertDialog<Int>("two").open().label("Confirm").contentWith { Dialog<Int>.focusShield() }.intoDialog().build(layer: &layer)
        #expect(layer.compactMap(\.keyId) == ["one-scrim", "one-layer", "two-scrim", "two-layer"])
        #expect(dialogKey("x") == "x-dialog" && dialogLayerKey("x") == "x-layer")
        #expect(scrimKey("x") == "x-scrim" && triggerKey("x") == "x-trigger" && contentKey("x") == "x-content")
        let trigger = anchorTrigger(triggerKey("x"), Dialog<Int>.focusShield())
        #expect(trigger.keyId == "x-trigger" && trigger.children.count == 1)
        let (background, wrap) = dismissal("back") { (value: inout Int) in value += 1 }
        #expect(background.keyId == "back")
        #expect(wrap(Dialog<Int>.focusShield()).isModal)
        #expect(Placement.bottomStart.oppositeSide() == .topStart)
    }
}
