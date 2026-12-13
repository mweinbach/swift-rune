import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Touch hold policy and browser confirmation")
struct TouchHoldTimerTests {
    @Test func timeoutAndCompensation() {
        let direct = TouchHoldPolicy.directTimer
        let confirm = TouchHoldPolicy.confirmingTimer
        let host = TouchHoldPolicy.hostContextMenu
        for bad in [Double.nan, .infinity, -.infinity, -1, 0] {
            #expect(direct.timeout(bad) == 0.5)
            #expect(host.timeout(bad) == 1.7)
        }
        #expect(host.timeout(2) == 2)
        #expect(direct.deadline(now: 10, eventTime: 9.8, delay: 0.5) == 10.5)
        #expect(confirm.deadline(now: 10, eventTime: 9.8, delay: 0.5) == 10.3)
        #expect(confirm.deadline(now: 10, eventTime: 9.5, delay: 0.5) == 10.5)
        #expect(confirm.deadline(now: 10, eventTime: .nan, delay: 0.5) == 10.5)
        #expect(confirm.deadline(now: 10, eventTime: 12, delay: 0.5) == 10.5)
    }

    @Test func staleConfirmationCannotFireAReplacementOrAlreadyCancelledPress() {
        var timer = TouchHoldTimer()
        timer.policy = .hostContextMenu
        let firstDeadline = timer.start(now: 1, eventTime: 1, delay: 0.25, explicit: true)
        #expect(firstDeadline == 1.25)
        let fired = timer.tick(at: 1.25)
        #expect(!fired)
        #expect(timer.takeCommand() == .confirm(AttemptToken(1)))
        let fallback = timer.start(now: 2, eventTime: 2, delay: 0.25, explicit: false)
        #expect(fallback == 3.7)
        #expect(timer.takeCommand() == .cancel)
        let stale = timer.confirm(AttemptToken(1))
        #expect(!stale)
        let timedOut = timer.tick(at: 3.71)
        #expect(!timedOut)
        #expect(timer.takeCommand() == .confirm(AttemptToken(2)))
        let old = timer.confirm(AttemptToken(1))
        #expect(!old)
        let held = timer.hostHold()
        #expect(held)
        #expect(timer.takeCommand() == .cancel)
        let late = timer.confirm(AttemptToken(2))
        #expect(!late)
        let duplicate = timer.hostHold()
        #expect(!duplicate)
        #expect(timer.deadline == nil)
        timer.cancel()
        let ignored = timer.hostHold()
        #expect(!ignored)
    }

    @Test func completedTapClearsOnlyItsOwnWake() {
        let rt = Runtime(state: 0, viewport: Vec2(100, 80), pixelScale: 1) { _, _ in
            el().size(100, 80).onClick { $0 += 1 }
        }
        let p = Vec2(10, 20)
        _ = rt.frame(at: 0)
        rt.touch(phase: .started, at: p, time: 0.1)
        #expect(rt.wakeDeadlines == [0.5])
        rt.touch(phase: .ended, at: p, time: 0.12)
        #expect(rt.wakeDeadlines.isEmpty)
        rt.wakeAt(0.5)
        rt.touch(phase: .started, at: p, time: 0.18)
        #expect(rt.wakeDeadlines == [0.5])
        rt.touch(phase: .ended, at: p, time: 0.2)
        #expect(rt.wakeDeadlines == [0.5])
    }

    @MainActor @Test func webExplicitHoldNeedsConfirmationAndMenuUsesBrowserSignal() throws {
        let app = App(title: "Hold", size: Vec2(220, 120), state: [String]()) { _, _ in
            let a: El<[String]> = el().size(100, 100).longPressDelay(0.25)
                .onLongPress { s, _, _ in s.append("hold") }
                .onSecondaryClick { s, _, _ in s.append("wrong menu") }
            let b: El<[String]> = el().size(100, 100).onSecondaryClick { s, _, _ in s.append("menu") }
            return row().wFull().hFull().child(a).child(b)
        }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        let runtime = host.runtime
        func send(_ string: String, _ time: Double) -> Bool { session.send(Data(string.utf8), at: time) }
        _ = runtime.frame(at: 0)
        #expect(send(#"{"kind":"preferences","dark":false,"reducedMotion":false,"contrast":false,"hover":false,"coarse":true,"liveTouchContextMenu":true}"#, 0))
        #expect(send(#"{"kind":"pointerdown","pointerType":"touch","pointerId":8,"x":25,"y":20}"#, 1))
        #expect(runtime.holdDeadline == 1.25)
        #expect(!send(#"{"kind":"touchHold","pointerId":8}"#, 1.12))
        _ = runtime.frame(at: 1.25)
        #expect(runtime.state.isEmpty)
        let attempt = session.takeTouchHoldConfirmation()
        #expect(attempt == 1)
        #expect(!send(#"{"kind":"touchHoldConfirm","attempt":2}"#, 1.26))
        #expect(send(#"{"kind":"touchHoldConfirm","attempt":1}"#, 1.27))
        #expect(!send(#"{"kind":"touchHoldConfirm","attempt":1}"#, 1.28))
        #expect(send(#"{"kind":"pointerup","pointerType":"touch","pointerId":8,"x":25,"y":20}"#, 1.3))
        #expect(runtime.state == ["hold"])
        #expect(send(#"{"kind":"pointerdown","pointerType":"touch","pointerId":9,"x":135,"y":20}"#, 2))
        #expect(runtime.holdDeadline == 3.7)
        #expect(!send(#"{"kind":"touchHold","pointerId":8}"#, 2.4))
        #expect(send(#"{"kind":"touchHold","pointerId":9}"#, 2.5))
        #expect(!send(#"{"kind":"touchHold","pointerId":9}"#, 2.6))
        #expect(runtime.state == ["hold", "menu"])
    }
}
