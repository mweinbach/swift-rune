import Foundation
import XCTest
@testable import Rune

// Port of upstream `crates/rune/src/runtime/panic_recovery_tests.rs` (ad82aeff9).
//
// Swift cannot unwind, so where upstream `panic!`s inside a view / poll / handler / update, these
// tests raise recoverable panics through the Swift paths documented in `PanicRecovery.swift`:
// `runePanic(_:)` inside recovery scopes (view, memo, virtual rows, poll, update),
// `tx.reportPanic(_:)` inside handlers, and Swift `throw` through `tryUpdate`.

private let vp = Vec2(640, 400)

private func makeRuntime<S>(_ state: S, _ view: @escaping (S, inout Cx<S>) -> El<S>,
                            onKey: Runtime<S>.KeyHandlerFn? = nil) -> Runtime<S> {
    Runtime<S>(state: state, viewport: vp, pixelScale: 1.0, systemDark: true, onKey: onKey, view: view)
}

private func hasKey<S>(_ rt: Runtime<S>, _ key: String) -> Bool {
    rt.elements().contains { $0.key == key && !$0.exiting }
}

private func textOf<S>(_ rt: Runtime<S>, _ key: String) -> String? {
    rt.elements().first { $0.key == key && !$0.exiting }?.text
}

private func clickKey<S>(_ rt: Runtime<S>, _ key: String, at t: Double, file: StaticString = #filePath, line: UInt = #line) {
    guard let p = rt.find(key) else {
        XCTFail("expected element \(key) in tree", file: file, line: line)
        return
    }
    rt.pointerMove(to: p, at: t)
    rt.pointerDown(at: p, at: t)
    rt.pointerUp(at: p, at: t)
    _ = rt.frame(at: t + 0.016)
}

private struct Boom: Error, CustomStringConvertible {
    var description: String { "thrown boom" }
}

final class Sync3355RuntimeToolingPanicTests: XCTestCase {

    func testStateMachineTransitionsHealthyPanickedRecoveringAndRepeatWindow() {
        var state = PanicRecovery.State.healthy

        // First panic transitions Healthy -> Panicked(count=1, repeat=false).
        var eff = PanicRecovery.step(&state, .panicked(phase: .view, message: "boom", now: 1.0))
        XCTAssertEqual(eff, [.notifyApp, .rebuild])
        guard case let .panicked(report) = state else { return XCTFail("expected Panicked") }
        XCTAssertEqual(report.phase, .view)
        XCTAssertEqual(report.message, "boom")
        XCTAssertEqual(report.count, 1)
        XCTAssertFalse(report.isRepeat)
        XCTAssertEqual(report.details, "[view] boom")

        // Recover transitions Panicked -> Recovering.
        eff = PanicRecovery.step(&state, .recover(now: 2.0))
        XCTAssertEqual(eff, [.rebuild])
        XCTAssertEqual(state, .recovering(recoveredAt: 2.0, priorCount: 1))

        // Second panic within the repeat window flags isRepeat and increments count.
        eff = PanicRecovery.step(&state, .panicked(phase: .view, message: "boom again", now: 2.5))
        XCTAssertEqual(eff, [.notifyApp, .rebuild])
        guard case let .panicked(again) = state else { return XCTFail("expected Panicked") }
        XCTAssertEqual(again.count, 2)
        XCTAssertTrue(again.isRepeat)
        XCTAssertEqual(again.details, "[view] boom again (repeated 2x)")

        // Recover again, survive past the window -> HealthyBuild clears back to Healthy.
        _ = PanicRecovery.step(&state, .recover(now: 3.0))
        _ = PanicRecovery.step(&state, .healthyBuild(now: 3.0 + PanicRecovery.repeatWindowSecs - 0.1))
        guard case .recovering = state else { return XCTFail("expected Recovering") }
        _ = PanicRecovery.step(&state, .healthyBuild(now: 3.0 + PanicRecovery.repeatWindowSecs))
        XCTAssertEqual(state, .healthy)

        // A fresh panic after returning to Healthy starts again at count 1, repeat false.
        _ = PanicRecovery.step(&state, .panicked(phase: .handler, message: "later", now: 20.0))
        guard case let .panicked(later) = state else { return XCTFail("expected Panicked") }
        XCTAssertEqual(later.count, 1)
        XCTAssertFalse(later.isRepeat)

        // Unhandled pairs are no-ops (Healthy + Recover, Panicked + HealthyBuild).
        var healthy = PanicRecovery.State.healthy
        XCTAssertEqual(PanicRecovery.step(&healthy, .recover(now: 1)), [])
        XCTAssertEqual(healthy, .healthy)
        XCTAssertEqual(PanicRecovery.step(&state, .healthyBuild(now: 99)), [])
        XCTAssertEqual(state, .panicked(report: later))
        // Panicked + Panicked keeps counting as a repeat.
        _ = PanicRecovery.step(&state, .panicked(phase: .poll, message: "again", now: 21))
        XCTAssertEqual(state, .panicked(report: PanicReport(phase: .poll, message: "again", count: 2, isRepeat: true, clock: 21)))
    }

    func testDefaultOptOutLeavesPanicsUncaught() throws {
        // Swift cannot catch a trap, so the opt-out contract is checked structurally: with
        // recovery off no recovery scope is bound (`runePanic` would `fatalError`), explicit
        // reports are refused, and throwing updates rethrow with their transaction dropped.
        struct S { var viewScoped: Bool? = nil; var pollScoped: Bool? = nil; var updateScoped: Bool? = nil; var n = 0 }
        let rt = makeRuntime(S()) { s, _ in text("n=\(s.n)").key("n") }
        rt.view = { s, _ in
            let scoped = runePanicIsRecoverable
            return text("n=\(s.n) \(scoped)").key("n")
        }
        rt.poll = { s, _, _ in s.pollScoped = runePanicIsRecoverable; return false }
        _ = rt.frame(at: 0)
        XCTAssertFalse(rt.recoversPanics)
        XCTAssertEqual(textOf(rt, "n"), "n=0 false", "view runs without a recovery scope by default")
        XCTAssertEqual(rt.state.pollScoped, false)
        rt.update { s, _ in s.updateScoped = runePanicIsRecoverable }
        XCTAssertEqual(rt.state.updateScoped, false)

        XCTAssertFalse(rt.reportPanic(.update, message: "nope"))
        XCTAssertNil(rt.panicReport)

        XCTAssertThrowsError(try rt.tryUpdate { s, tx in
            s.n = 7
            tx.copyText("dropped")
            throw Boom()
        })
        XCTAssertNil(rt.copyRequest, "a thrown update's Tx is dropped when recovery is off")
        XCTAssertNil(rt.panicReport)
        XCTAssertThrowsError(try rt.tryUpdateIf { _, _ in throw Boom() })
    }

    func testViewPanicShowsDefaultFallbackCopyAndReloadRecovers() {
        struct S { var broken = true }
        let rt = makeRuntime(S()) { s, _ in
            if s.broken {
                runePanic("view exploded")
                return el()
            }
            return col().key("healthy-root").child(text("All good").key("healthy-text"))
        }
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)

        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"), "default fallback UI must mount")
        XCTAssertFalse(hasKey(rt, "healthy-root"))
        let report = try! XCTUnwrap(rt.panicReport)
        XCTAssertEqual(report.phase, .view)
        XCTAssertEqual(report.message, "view exploded")
        XCTAssertEqual(report.count, 1)
        XCTAssertFalse(report.isRepeat)
        XCTAssertEqual(textOf(rt, "rune-panic-heading"), "Something went wrong in this window")
        XCTAssertEqual(textOf(rt, "rune-panic-details"), "[view] view exploded")

        // Copy details puts the formatted details on the clipboard request.
        clickKey(rt, "rune-panic-copy", at: 0.1)
        XCTAssertEqual(rt.copyRequest, "[view] view exploded")

        // Fix state and click Reload -> recovers back to the healthy view.
        rt.state.broken = false
        clickKey(rt, "rune-panic-reload", at: 0.2)
        XCTAssertNil(rt.panicReport, "panic state must clear on reload")
        XCTAssertTrue(hasKey(rt, "healthy-root"), "healthy view must render after reload")
        XCTAssertFalse(hasKey(rt, "rune-panic-fallback"))
    }

    func testViewPanicCustomFallbackAndStateResetRecovery() {
        struct S { var broken = true; var resets = 0 }
        let rt = makeRuntime(S()) { s, cx in
            if s.broken {
                cx.reportPanic("bad state")
                return el()
            }
            return text("ok \(s.resets)").key("ok-label")
        }
        rt.recoverPanicsWith { _, report, _ in
            col().key("custom-root")
                .child(text(report.message).key("custom-msg"))
                .child(
                    el().key("reset-btn").size(120, 40)
                        .onClick { (s: inout S, tx: inout Tx) in
                            s.broken = false
                            s.resets += 1
                            tx.recoverPanic()
                        }
                        .child(text("Reset"))
                )
        }
        XCTAssertTrue(rt.recoversPanics)
        _ = rt.frame(at: 0)
        XCTAssertTrue(hasKey(rt, "custom-root"))
        XCTAssertFalse(hasKey(rt, "rune-panic-fallback"))
        XCTAssertEqual(textOf(rt, "custom-msg"), "bad state")

        clickKey(rt, "reset-btn", at: 0.1)
        XCTAssertNil(rt.panicReport)
        XCTAssertEqual(textOf(rt, "ok-label"), "ok 1")
    }

    func testPanickingCustomFallbackFallsBackToBuiltinUI() {
        let rt = makeRuntime(0) { _, _ in
            runePanic("primary boom")
            return el()
        }
        rt.recoverPanicsWith { _, _, _ in
            runePanic("fallback boom too")
            return el().key("never")
        }
        _ = rt.frame(at: 0)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"), "must fall back to built-in UI if custom fallback panics")
        XCTAssertFalse(hasKey(rt, "never"))
        XCTAssertEqual(rt.panicReport?.message, "primary boom")
    }

    func testRapidRepeatViewPanicKeepsFallbackWithoutLooping() {
        final class Calls { var n = 0 }
        struct S { var calls: Calls; var broken = true }
        let calls = Calls()
        let rt = makeRuntime(S(calls: calls)) { s, _ in
            s.calls.n += 1
            if s.broken {
                runePanic("still broken")
                return el()
            }
            return el().key("ok")
        }
        rt.recoverPanics(true)

        _ = rt.frame(at: 0)
        XCTAssertEqual(calls.n, 1)
        XCTAssertEqual(rt.panicReport?.count, 1)
        XCTAssertEqual(rt.panicReport?.isRepeat, false)

        // Additional frames while panicked must NOT call view again.
        rt.invalidate()
        _ = rt.frame(at: 0.5)
        rt.invalidate()
        _ = rt.frame(at: 0.6)
        XCTAssertEqual(calls.n, 1, "panicked window must not loop calling broken view")

        // Reload soon after while still broken -> tries once, catches repeat panic, stays latched.
        clickKey(rt, "rune-panic-reload", at: 0.7)
        XCTAssertEqual(calls.n, 2)
        let report = try! XCTUnwrap(rt.panicReport, "still panicked")
        XCTAssertEqual(report.count, 2)
        XCTAssertTrue(report.isRepeat)
        XCTAssertEqual(textOf(rt, "rune-panic-heading"), "Something keeps going wrong in this window")
        XCTAssertEqual(textOf(rt, "rune-panic-details"), "[view] still broken (repeated 2x)")

        rt.invalidate()
        _ = rt.frame(at: 1.0)
        XCTAssertEqual(calls.n, 2, "repeat panic must keep fallback latched without looping")
    }

    func testViewPanicInsideMemoAndVirtualRowsCleansUpScopes() {
        struct S { var panicMemo = true; var panicRow = false }
        let rt = makeRuntime(S()) { s, _ in
            let top: El<S> = memo("hdr", deps: s.panicMemo) {
                if s.panicMemo {
                    runePanic("memo exploded")
                    return el()
                }
                return text("header").key("hdr-text")
            }
            let panicRow = s.panicRow
            let list: El<S> = col().key("list").virtualRows(count: 10, estimatedRowHeight: 24, key: { _, i in "r\(i)" }) { _, i in
                if panicRow && i == 0 {
                    runePanic("row exploded")
                    return el()
                }
                return text("row \(i)").key("row-\(i)").h(24)
            }
            let scroller: El<S> = col().key("scroller").h(200).scrollY().child(list)
            return col().key("ok-wrap").wFull().hFull().child(top).child(scroller)
        }
        rt.recoverPanics(true)

        // Panic inside memo.
        _ = rt.frame(at: 0)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertEqual(rt.panicReport?.message, "memo exploded")

        // Recover into a panic inside virtual rows.
        rt.state.panicMemo = false
        rt.state.panicRow = true
        rt.recoverPanic(at: 0.1)
        _ = rt.frame(at: 0.1)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertEqual(rt.panicReport?.message, "row exploded")
        XCTAssertEqual(rt.panicReport?.isRepeat, true)

        // Recover cleanly: memo scope and virtual rows work normally (the memo's failed
        // placeholder was dropped with the memo cache).
        rt.state.panicRow = false
        rt.recoverPanic(at: 0.2)
        _ = rt.frame(at: 0.2)
        _ = rt.frame(at: 0.3)
        XCTAssertNil(rt.panicReport)
        let live = rt.elements().filter { !$0.exiting }
        let dump = live.map { "\($0.key ?? "-"):\($0.text ?? "")" }.joined(separator: ", ")
        XCTAssertTrue(live.contains { $0.text == "header" }, "memo rebuilt after recovery: \(dump)")
        XCTAssertTrue(live.contains { $0.text == "row 0" }, "virtual rows rebuilt after recovery: \(dump)")
        XCTAssertFalse(hasKey(rt, "rune-panic-fallback"))
    }

    func testHandlerPanicDropsTxShowsFallbackAndRecovers() {
        struct S { var panicPress = true; var panicKey = false; var clicks = 0 }
        let rt = makeRuntime(S(), { _, _ in
            col().key("app-root").wFull().hFull()
                .child(
                    el().key("btn").size(100, 40).onClick { (s: inout S, tx: inout Tx) in
                        tx.copyText("should be dropped")
                        tx.quit()
                        if s.panicPress {
                            tx.reportPanic("press exploded")
                            return
                        }
                        s.clicks += 1
                    }
                )
        }, onKey: { s, _, tx in
            tx.copyText("key dropped")
            if s.panicKey { tx.reportPanic("key exploded") }
            return true
        })
        rt.onFocus = { _, focused, tx in
            tx.copyText("focus dropped")
            if !focused { tx.reportPanic("focus exploded") }
        }
        rt.onVisibility = { _, visible, tx in
            tx.copyText("vis dropped")
            if !visible { tx.catchingPanic { throw Boom() } }
        }
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)

        // 1. on_press panic drops its Tx (copy + quit) and mounts fallback.
        clickKey(rt, "btn", at: 0.1)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertNil(rt.copyRequest, "panicking handler Tx copy must be dropped")
        XCTAssertFalse(rt.quitRequested, "panicking handler Tx quit must be dropped")
        XCTAssertEqual(rt.panicReport?.phase, .handler)
        XCTAssertEqual(rt.panicReport?.message, "press exploded")

        // Recover and verify normal press works.
        rt.state.panicPress = false
        rt.recoverPanic(at: 0.2)
        _ = rt.frame(at: 0.2)
        XCTAssertTrue(hasKey(rt, "app-root"))
        clickKey(rt, "btn", at: 0.3)
        XCTAssertEqual(rt.state.clicks, 1)
        XCTAssertNil(rt.panicReport)
        rt.copyRequest = nil

        // 2. on_key panic drops Tx and shows fallback.
        rt.state.panicKey = true
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0.4)
        _ = rt.frame(at: 0.42)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertNil(rt.copyRequest)
        XCTAssertEqual(rt.panicReport?.message, "key exploded")

        rt.state.panicKey = false
        rt.recoverPanic(at: 0.5)
        _ = rt.frame(at: 0.5)
        XCTAssertTrue(hasKey(rt, "app-root"))

        // 3. on_focus panic drops Tx and shows fallback.
        rt.windowFocus(false, at: 0.6)
        _ = rt.frame(at: 0.62)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertNil(rt.copyRequest)
        XCTAssertEqual(rt.panicReport?.message, "focus exploded")

        rt.recoverPanic(at: 0.7)
        _ = rt.frame(at: 0.7)
        XCTAssertTrue(hasKey(rt, "app-root"))

        // 4. on_visibility panic (a Swift throw bridged by `tx.catchingPanic`) drops Tx.
        rt.setLiveVisible(false, at: 0.8)
        _ = rt.frame(at: 0.82)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertNil(rt.copyRequest)
        XCTAssertEqual(rt.panicReport?.message, "thrown boom")
    }

    func testPollPanicDropsTxSkipsPollWhilePanickedAndRecovers() {
        struct S { var panicPoll = true; var polls = 0 }
        let rt = makeRuntime(S()) { s, _ in text("polls=\(s.polls)").key("polls") }
        rt.poll = { s, _, tx in
            s.polls += 1
            tx.copyText("poll dropped")
            if s.panicPoll {
                runePanic("poll exploded")
                return true
            }
            return true
        }
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertNil(rt.copyRequest)
        XCTAssertEqual(rt.panicReport?.phase, .poll)
        XCTAssertEqual(rt.panicReport?.message, "poll exploded")
        XCTAssertEqual(rt.state.polls, 1)

        // Subsequent frames while panicked must skip poll (no panic spam).
        _ = rt.frame(at: 0.016)
        _ = rt.frame(at: 0.032)
        XCTAssertEqual(rt.state.polls, 1, "poll must pause while window is in fallback")

        // Recovering resumes polling.
        rt.state.panicPoll = false
        rt.recoverPanic(at: 0.05)
        _ = rt.frame(at: 0.05)
        XCTAssertNil(rt.panicReport)
        XCTAssertEqual(rt.state.polls, 2)
        XCTAssertEqual(textOf(rt, "polls"), "polls=2")

        // Hidden poll panic is caught too (here through `tx.reportPanic`).
        rt.poll = { s, _, tx in
            s.polls += 1
            tx.copyText("poll dropped")
            tx.reportPanic("hidden poll exploded")
            return true
        }
        rt.copyRequest = nil
        XCTAssertTrue(rt.pollHidden(at: 0.1))
        XCTAssertNil(rt.copyRequest)
        XCTAssertEqual(rt.panicReport?.phase, .poll)
        XCTAssertEqual(rt.panicReport?.message, "hidden poll exploded")
    }

    func testUpdateAndUpdateIfPanicDropsTxAndRecovers() throws {
        let rt = makeRuntime(UInt32(0)) { n, _ in text("n=\(n)").key("n") }
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)

        rt.update(at: 0.01) { _, tx in
            tx.copyText("update dropped")
            runePanic("update exploded")
        }
        _ = rt.frame(at: 0.016)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertNil(rt.copyRequest)
        XCTAssertEqual(rt.panicReport?.phase, .update)
        XCTAssertEqual(rt.panicReport?.message, "update exploded")

        rt.recoverPanic(at: 0.02)
        _ = rt.frame(at: 0.03)
        XCTAssertTrue(hasKey(rt, "n"))

        let stale = rt.updateIf(at: 0.04) { _, tx in
            tx.copyText("update_if dropped")
            tx.reportPanic("update_if exploded")
            return false
        }
        XCTAssertTrue(stale)
        _ = rt.frame(at: 0.05)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertNil(rt.copyRequest)
        XCTAssertEqual(rt.panicReport?.message, "update_if exploded")

        // A Swift `throw` through `tryUpdate` is caught as an update panic when recovering.
        rt.recoverPanic(at: 10)
        _ = rt.frame(at: 10)
        try rt.tryUpdate(at: 10.1) { n, tx in
            n = 5
            tx.copyText("try dropped")
            throw Boom()
        }
        _ = rt.frame(at: 10.2)
        XCTAssertEqual(rt.panicReport?.phase, .update)
        XCTAssertEqual(rt.panicReport?.message, "thrown boom")
        XCTAssertNil(rt.copyRequest)
        // Within the repeat window of the recovery at 10: counts on from the episode's 2 panics.
        XCTAssertEqual(rt.panicReport?.count, 3)
        XCTAssertEqual(rt.panicReport?.isRepeat, true)
        XCTAssertTrue(try rt.tryUpdateIf(at: 10.3) { _, _ in throw Boom() })
        XCTAssertEqual(rt.panicReport?.count, 4)
    }

    func testOnPanicHookRunsSurvivesHookPanicAndPreventsRepeatLoop() {
        struct Seen: Equatable { var phase: PanicPhase; var message: String; var isRepeat: Bool }
        struct S { var broken = true; var seen: [Seen] = []; var panicInHook = false; var autoRecover = true }
        let rt = makeRuntime(S()) { s, _ in
            if s.broken {
                runePanic("view broken")
                return el()
            }
            return el().key("healthy")
        }
        rt.onPanic { s, report, tx in
            s.seen.append(Seen(phase: report.phase, message: report.message, isRepeat: report.isRepeat))
            if s.panicInHook {
                runePanic("hook itself panicked")
                return
            }
            if s.autoRecover {
                // Even if an app unconditionally tries to recover in onPanic, repeat protection
                // must stop it on the second panic.
                tx.recoverPanic()
            }
        }
        XCTAssertTrue(rt.recoversPanics)

        // First view panic -> onPanic runs with repeat=false and asks to recover.
        _ = rt.frame(at: 0)
        XCTAssertGreaterThanOrEqual(rt.state.seen.count, 1)
        XCTAssertEqual(rt.state.seen[0], Seen(phase: .view, message: "view broken", isRepeat: false))

        // The retry panics again within the repeat window -> onPanic sees repeat=true and its
        // recoverPanic() is ignored so the fallback stays latched. (Swift re-commits a commit's
        // follow-up dirt in the same frame, so the retry may already have happened above.)
        _ = rt.frame(at: 0.1)
        XCTAssertEqual(rt.state.seen.count, 2)
        XCTAssertEqual(rt.state.seen[1], Seen(phase: .view, message: "view broken", isRepeat: true))
        XCTAssertNotNil(rt.panicReport, "fallback must stay latched on repeat panic")
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))

        // Stays latched; onPanic does not fire again.
        rt.invalidate()
        _ = rt.frame(at: 0.2)
        XCTAssertEqual(rt.state.seen.count, 2)

        // If onPanic itself panics, the window still stays alive in fallback.
        rt.state.panicInHook = true
        rt.recoverPanic(at: 0.3)
        _ = rt.frame(at: 0.3)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertEqual(rt.state.seen.count, 3, "the hook's own state changes before its panic persist")
    }

    func testMultiWindowIsolationAndConfigBuilders() {
        struct S { var broken: Bool }
        func make(_ broken: Bool) -> Runtime<S> {
            Runtime<S>(state: S(broken: broken), viewport: Vec2(400, 300), pixelScale: 1.0, systemDark: false) { s, _ in
                if s.broken {
                    runePanic("window A failed")
                    return el()
                }
                return text("window healthy").key("healthy-window")
            }
        }
        let config = PanicRecoveryConfig<S>().recoverPanics(true)
        XCTAssertTrue(config.recoverPanics)
        XCTAssertNil(config.panicFallback)
        XCTAssertNil(config.onPanic)
        XCTAssertFalse(PanicRecoveryConfig<S>().recoverPanics)
        XCTAssertTrue(PanicRecoveryConfig<S>().onPanic { _, _, _ in }.recoverPanics)
        XCTAssertTrue(PanicRecoveryConfig<S>().recoverPanicsWith { _, _, _ in el() }.recoverPanics)

        let a = make(true)
        let b = make(false)
        a.configurePanicRecovery(config)
        b.configurePanicRecovery(config)
        _ = a.frame(at: 0)
        _ = b.frame(at: 0)

        XCTAssertTrue(hasKey(a, "rune-panic-fallback"), "window A shows fallback")
        XCTAssertNotNil(a.panicReport)
        XCTAssertTrue(hasKey(b, "healthy-window"), "window B stays healthy")
        XCTAssertNil(b.panicReport)
        XCTAssertFalse(b.isPanicked)
        XCTAssertTrue(a.isPanicked)
    }

    func testNonStringPanicPayloadFormatsCleanly() {
        let rt = makeRuntime(0) { _, _ in
            runePanicAny(42)
            return el()
        }
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)
        XCTAssertEqual(rt.panicReport?.message, "<non-string panic>")
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))

        XCTAssertEqual(panicMessage("str"), "str")
        XCTAssertEqual(panicMessage(Boom()), "thrown boom")
        XCTAssertEqual(panicMessage(3.5), "<non-string panic>")
        XCTAssertEqual(PanicPhase.view.asStr, "view")
        XCTAssertEqual(PanicPhase.allCases.map(\.description), ["view", "poll", "handler", "update"])
    }

    func testAppAndWindowSpecBuildersConfigureRuntime() {
        struct S { var broken = true; var seen = 0 }
        let view: (S, inout Cx<S>) -> El<S> = { s, _ in
            if s.broken {
                runePanic("app view failed")
                return el()
            }
            return text("fine").key("fine")
        }
        let base = App(title: "panic-app", state: S(), view: view)
        XCTAssertFalse(base.panicRecoveryConfig.recoverPanics)
        XCTAssertFalse(base.headlessRuntime(size: Vec2(400, 300)).recoversPanics)

        let rt = base.recoverPanics(true).onPanic { s, _, _ in s.seen += 1 }.headlessRuntime(size: Vec2(400, 300))
        XCTAssertTrue(rt.recoversPanics)
        _ = rt.frame(at: 0)
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))
        XCTAssertEqual(rt.panicReport?.message, "app view failed")
        XCTAssertEqual(rt.state.seen, 1)

        let custom = base.recoverPanicsWith { _, r, _ in text(r.details).key("custom") }.headlessRuntime(size: Vec2(400, 300))
        _ = custom.frame(at: 0)
        XCTAssertEqual(textOf(custom, "custom"), "[view] app view failed")

        // WindowSpec forwarders carry the option into the window's runtime configuration.
        let spec = AppWindowSpec(app: base, key: "w").recoverPanics(true).onPanic { s, _, _ in s.seen += 10 }
        #if os(Windows) || os(Linux) || os(macOS)
        XCTAssertEqual(spec.desktopBuilder?.panicRecoveryConfig.recoverPanics, true)
        #endif
        let windowRt = Runtime<S>(state: S(), viewport: Vec2(400, 300), pixelScale: 1, view: view)
        spec.configureRuntime?(windowRt)
        XCTAssertTrue(windowRt.recoversPanics)
        _ = windowRt.frame(at: 0)
        XCTAssertTrue(hasKey(windowRt, "rune-panic-fallback"))
        XCTAssertEqual(windowRt.state.seen, 10)
    }

    func testExplicitReportPanicEntryPointAndRuntimeRecover() {
        struct S { var notes: [String] = [] }
        let rt = makeRuntime(S()) { _, _ in el().key("root").size(50, 50) }
        rt.onPanic { s, report, _ in s.notes.append(report.details) }
        _ = rt.frame(at: 0)
        XCTAssertNil(rt.panicReport)

        XCTAssertTrue(rt.reportPanic(.handler, message: "host caught", at: 1))
        _ = rt.frame(at: 1.01)
        XCTAssertEqual(rt.panicReport, PanicReport(phase: .handler, message: "host caught", count: 1, isRepeat: false, clock: 1))
        XCTAssertEqual(rt.state.notes, ["[handler] host caught"])
        XCTAssertTrue(hasKey(rt, "rune-panic-fallback"))

        // Recovering outside the repeat window and staying healthy returns to Healthy.
        rt.recoverPanic(at: 2)
        _ = rt.frame(at: 2)
        XCTAssertTrue(hasKey(rt, "root"))
        rt.invalidate()
        _ = rt.frame(at: 2 + PanicRecovery.repeatWindowSecs)
        XCTAssertEqual(rt.panicRecovery.state, .healthy)

        // `Tx.recoverPanic` outside recovery is a no-op.
        rt.update(at: 8) { _, tx in tx.recoverPanic() }
        XCTAssertEqual(rt.panicRecovery.state, .healthy)
        XCTAssertNil(rt.panicReport)
    }
}
