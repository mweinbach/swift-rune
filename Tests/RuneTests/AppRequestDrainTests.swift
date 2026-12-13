import Foundation
import Testing
@testable import Rune

@Suite struct AppRequestDrainTests {
    private func makeApp() -> App<Int> {
        App(title: "Inbox", state: 0) { _, _ in El() }
    }

    @Test func ordinaryWakeUrgentWakeAndTransactionUrgencyAreDistinct() {
        let app = makeApp()
        let rt = app.makeRuntime()
        let handle = app.handle()
        let queue = handle.shared
        handle.wake()
        let ordinary = queue.applyStateUpdates(to: rt, at: 0)
        #expect(ordinary.woken && !ordinary.urgent)
        #expect(!rt.takeUrgentFrame())

        handle.wakeUrgent()
        handle.wakeUrgent()
        let wake = queue.applyStateUpdates(to: rt, at: 0.1)
        #expect(wake.woken && wake.urgent && !wake.onlyUpdates)
        #expect(!rt.takeUrgentFrame())
        #expect(queue.applyStateUpdates(to: rt, at: 0.2).isEmpty)

        handle.updateUrgent { state, _ in state += 1 }
        handle.updateUrgent { state, _ in state += 1 }
        let updates = queue.applyStateUpdates(to: rt, at: 0.3)
        #expect(rt.state == 2 && updates.changedByUpdates)
        #expect(!updates.urgent && !updates.woken)
        #expect(rt.takeUrgentFrame())
        #expect(!rt.takeUrgentFrame())
        handle.updateIf { state, tx in
            state += 10
            tx.requestUrgentFrame()
            return true
        }
        queue.applyStateUpdates(to: rt, at: 0.4)
        #expect(rt.state == 12)
        #expect(rt.takeUrgentFrame())
    }

    @Test func urgentUpdatePublishedByAnotherUpdateArmsOnlyItsOwnFrame() {
        let app = makeApp()
        let rt = app.makeRuntime()
        let handle = app.handle()
        handle.update { _, _ in
            handle.updateUrgent { state, _ in state = 42 }
        }
        let first = handle.shared.applyStateUpdates(to: rt, at: 0)
        #expect(!first.urgent && rt.state == 0)
        #expect(!rt.takeUrgentFrame())
        let second = handle.shared.applyStateUpdates(to: rt, at: 1)
        #expect(!second.urgent && rt.state == 42)
        #expect(rt.takeUrgentFrame())
        #expect(!rt.takeUrgentFrame())
    }

    @Test(arguments: [false, true])
    func pickRollbackCancelsMinimizeOnlyOnSuccess(_ panic: Bool) {
        let app = makeApp()
        let rt = app.makeRuntime()
        rt.recoverPanics(true)
        let handle = app.handle()
        handle.updateIf { _, tx in
            let before = tx
            tx.minimize()
            tx.elementAt(-50, -50) { (_: inout Int, hit, result) in
                #expect(hit == nil)
                result = before
                if panic { result.reportPanic("after restoring the transaction") }
            }
            return false
        }
        handle.shared.applyStateUpdates(to: rt, at: 0)
        #expect(rt.isPanicked == panic)
        #expect(rt.minimizeRequested == panic)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func signal() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    @Test func startupAppearanceIsIndependentOfActivationFocusGeometryAndUpdates() {
        let handle = makeApp().handle()
        let shared = handle.shared
        let counter = Counter()
        shared.setWaker(Waker { counter.signal() })
        handle.setColorScheme(.light)
        handle.setColorScheme(.dark)
        #expect(counter.value == 2)
        #expect(shared.takeColorScheme() == .dark)
        #expect(shared.takeColorScheme() == nil)

        handle.activate("stale-token")
        handle.activate("forwarded-token")
        handle.setPosition(Vec2(12, 34))
        handle.setColorScheme(.system)
        handle.focus()
        handle.update { state, _ in state += 1 }
        #expect(shared.takeActivationToken() == "forwarded-token")
        #expect(shared.takeActivationToken() == nil)
        #expect(shared.takeColorScheme() == .system)
        let rest = shared.take()
        #expect(rest.window == .none && rest.openToken == nil && rest.colorScheme == nil)
        #expect(rest.position == Vec2(12, 34))
        #expect(rest.activation == .focus)
        #expect(rest.updates.count == 1)
    }

    @Test func emptyOrOverriddenTokensLeaveTheRequestedWindowActionIntact() {
        let handle = makeApp().handle()
        let shared = handle.shared
        for request in [AppWindowRequest.open, .show, .hide, .close] {
            switch request {
            case .none: break
            case .open: handle.activate("")
            case .show: handle.show()
            case .hide: handle.activate("old"); handle.hide()
            case .close: handle.activate("old"); handle.close()
            }
            #expect(shared.takeActivationToken() == nil)
            let remaining = shared.take()
            #expect(remaining.window == request)
            #expect(remaining.activation == .none && remaining.openToken == nil)
        }
        handle.activate()
        #expect(shared.take().activation == .activate)
    }

    @Test @MainActor func webStartupTakesTheApplicationSchemeBeforeTheFirstFrame() {
        let app = makeApp().colorScheme(.light)
        let handle = app.handle()
        // Keep the process-wide value unchanged when tests run concurrently.
        handle.setColorScheme(appColorScheme())
        handle.setPosition(Vec2(18, 26))
        let host = WebAppHost(app: app)
        #expect(handle.shared.takeColorScheme() == nil)
        #expect(handle.shared.take().position == Vec2(18, 26))
        #expect(host.runtime.effectiveColorSchemeWithApp(.dark) == .light)
    }
}
