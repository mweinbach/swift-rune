import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Fullscreen request ordering")
struct HostedFullScreenTests {
    private func runtime() -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(140, 60)) { _, _ in el() }
    }

    @Test func lastCallWinsAcrossMergedTransactionsAndHostTurns() {
        var turn = Tx(), later = Tx()
        turn.toggleFullScreen()
        turn.setFullScreen(false)
        #expect(!turn.toggleFullScreenRequested)
        #expect(turn.setFullScreenRequest == false)
        later.setFullScreen(true)
        later.toggleFullScreen()
        #expect(later.toggleFullScreenRequested)
        #expect(later.setFullScreenRequest == nil)
        turn.merge(later)
        #expect(turn.toggleFullScreenRequested)
        #expect(turn.setFullScreenRequest == nil)
        let rt = runtime()
        rt.update { _, tx in tx.merge(turn) }
        rt.update { _, tx in tx.setFullScreen(true) }
        #expect(rt.takeFullScreenRequest() == .set(true))
        #expect(rt.takeFullScreenRequest() == nil)
        rt.update { _, tx in tx.setFullScreen(false) }
        rt.update { _, tx in tx.toggleFullScreen() }
        #expect(rt.takeFullScreenRequest() == .toggle)
        #expect(rt.takeFullScreenRequest() == nil)
        #expect(!rt.isFullScreen())
    }

    @Test func repeatedTogglesStillDescribeOneInstruction() {
        let rt = runtime()
        rt.update { _, tx in tx.toggleFullScreen(); tx.toggleFullScreen() }
        #expect(rt.takeFullScreenRequest() == .toggle)
        #expect(FullScreenRequest.toggle.target(current: false))
        #expect(!FullScreenRequest.toggle.target(current: true))
        #expect(FullScreenRequest.set(true).target(current: true))
        #expect(!FullScreenRequest.set(false).target(current: false))
    }

    @Test func webConfirmationOnlyArrivesOnFullscreenChange() {
        let host = WebAppHost(app: App<Int>(state: 0) { _, _ in el() })
        let session = WebBrowserSession(host)
        host.runtime.update { _, tx in tx.setFullScreen(true) }
        #expect(session.takeFullScreenCommand() == 2)
        #expect(session.takeFullScreenCommand() == 0)
        #expect(!host.runtime.isFullScreen())
        let enter = Data(#"{"kind":"fullscreen","active":true}"#.utf8)
        #expect(session.send(enter, at: 0))
        #expect(host.runtime.isFullScreen())
        #expect(!session.send(enter, at: 0.01))
        host.runtime.update { _, tx in tx.setFullScreen(false) }
        #expect(session.takeFullScreenCommand() == 3)
        #expect(host.runtime.isFullScreen())
        #expect(session.send(Data(#"{"kind":"fullscreen","active":false}"#.utf8), at: 0.02))
        #expect(!host.runtime.isFullScreen())
        host.runtime.update { _, tx in tx.toggleFullScreen() }
        #expect(session.takeFullScreenCommand() == 1)
    }
}
