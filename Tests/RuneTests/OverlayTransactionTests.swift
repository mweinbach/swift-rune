import Testing
@testable import Rune

@Suite("Overlay host transactions")
struct OverlayTransactionTests {
    private func base() -> ConfiguredOverlay<Int> {
        ConfiguredOverlay(spec: OverlaySpec(name: "panel", size: Vec2(90, 40), makeState: { 0 }) { _, _ in
            el().sizeFull().bg(.white)
        })
    }

    @Test func aCanvasWithoutAClipboardKeepsOnePendingWriteForItsOwner() {
        let panel = OverlayHandle(configured: base(), inCanvas: true)
        defer { panel.close() }
        panel.update { _, tx in tx.copyText("for owner") }
        #expect(panel.runtime.takeCopyRequest() == "for owner")
        #expect(panel.runtime.takeCopyRequest() == nil)
    }

    @Test func handlerRequestsReachRuntimeBeforeClose() {
        let panel = base()
            .onFocus { state, focused, tx in
                state += focused ? 1 : -1
                tx.copyText(focused ? "focused" : "blurred")
            }
            .onAvailability { state, _, tx in
                state += 2
                tx.copyText("availability")
            }
            .outside("menu") { state, button, tx in
                state += button == .primary ? 4 : 8
                tx.copyText("outside")
                tx.closeWindow()
            }.makeHandle()
        defer { panel.close() }
        let clipboard = Clipboard.memory()
        panel.runtime.useClipboard(clipboard)
        panel.show()
        _ = panel.setAvailability(.unavailable)
        #expect(clipboard.readRich().content.text == "availability")
        #expect(panel.runtime.takeCopyRequest() == nil)
        panel.deliverFocus(true)
        #expect(clipboard.readRich().content.text == "focused")
        #expect(panel.runtime.takeCopyRequest() == nil)
        let snapshot = panel.readState { $0 }
        #expect(panel.deliverOutsidePress(.secondary))
        #expect(clipboard.readRich().content.text == "outside")
        #expect(panel.runtime.takeCopyRequest() == nil)
        #expect(panel.readState { $0 } == snapshot + 8)
        #expect(!panel.isVisible && !panel.isClosed)
        #expect(!panel.runtime.closeWindowRequested)
        panel.show()
        #expect(panel.isVisible)
    }

    @Test func unchangedPollAndUpdateDeliverSideEffects() {
        let panel = base().poll { _, _, tx in
            tx.copyText("poll")
            tx.wakeAfter(0.25)
            return false
        }.makeHandle()
        defer { panel.close() }
        let clipboard = Clipboard.memory()
        panel.runtime.useClipboard(clipboard)
        panel.show()
        _ = panel.present(at: 1)
        #expect(clipboard.readRich().content.text == "poll")
        #expect(panel.runtime.takeCopyRequest() == nil)
        #expect(panel.wakeDeadline == 1.25)
        let count = panel.runtime.viewCommitCount
        let changed = panel.updateIf { _, tx in
            tx.copyText("unchanged")
            return false
        }
        #expect(!changed)
        #expect(clipboard.readRich().content.text == "unchanged")
        #expect(panel.runtime.takeCopyRequest() == nil)
        #expect(panel.runtime.viewCommitCount == count)
        panel.updateUrgent { state, _ in state += 1 }
        #expect(panel.runtime.takeUrgentFrame())
        #expect(!panel.runtime.takeUrgentFrame())
        #expect(panel.readState { $0 } == 1)
        #expect(!panel.updateIf { _, tx in tx.setShell(.close); return false })
        #expect(!panel.isVisible && !panel.isClosed)
    }
}
