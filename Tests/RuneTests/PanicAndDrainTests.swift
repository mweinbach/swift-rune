// crates/rune/src/runtime/{panic_recovery,frame/drain}.rs
import Testing
@testable import Rune

@Suite("Window failure isolation during bounded input drains")
struct PanicAndDrainTests {
    private struct Model {
        var log: [String] = []
        var count = 0
    }

    private enum RepeatAction: Action { static let id = "again" }

    @Test func failureStorageIsCompactWithoutAnActiveReport() {
        #if arch(x86_64) || arch(arm64)
        #expect(MemoryLayout<PanicReport>.stride <= 32)
        #expect(MemoryLayout<PanicRecovery.State>.stride <= 24)
        #expect(MemoryLayout<PanicRecoveryStore<Model>>.stride <= 40)
        #endif
        var store = PanicRecoveryStore<Model>()
        #expect(store.scopeSink == nil)
        store.enabled = true
        store.inHook = true
        store.caughtInFrame = true
        store.inHook = false
        #expect(store.enabled && store.caughtInFrame)
        store.enabled = false
        #expect(store.scopeSink == nil && !store.inHook && store.caughtInFrame)
    }

    @Test func drainCapsOnlyWhenTheLastRoundLeavesWork() {
        for tasks in 0...(requestedPollMaxRounds + 1) {
            var calls: [Int] = []
            let result = TurnDrain.run { calls.count < tasks } followUp: { calls.append($0) }
            let expected = min(requestedPollMaxRounds, tasks)
            #expect(result.rounds == expected)
            #expect(result.capped == (tasks > requestedPollMaxRounds))
            #expect(calls == (0..<expected).map { $0 + 1 })
        }
        var state = TurnDrain.State.active
        #expect(state.step(more: false) == nil)
        #expect(state.step(more: true) == nil)
        #expect(state == .done(capped: false))
    }

    @Test func transactionKeysPrecedeTheirCommandsAndNestedKeysWaitForTheNextRound() {
        let rt = Runtime(state: Model(), viewport: Vec2(120, 50), pixelScale: 1) { _, _ in
            el().key("target").size(120, 50).onAction(RepeatAction.self) { state, tx in
                state.log.append("action")
                if state.count == 0 { tx.sendKey(KeyEvent(key: .text("nested"))) }
                state.count += 1
                return true
            }
        }
        rt.globalOnKey = { state, event, _ in
            guard case .text(let key) = event.key else { return false }
            state.log.append(key)
            return true
        }
        _ = rt.frame(at: 0)
        rt.poll = { state, _, _ in state.log.append("poll"); return false }
        rt.update { _, tx in
            tx.dispatchAction(RepeatAction.self)
            tx.sendKey(KeyEvent(key: .text("first")))
        }
        rt.update { _, tx in tx.dispatchAction(RepeatAction.self) }
        rt.update { _, tx in tx.sendKey(KeyEvent(key: .text("last"))) }
        _ = rt.frame(at: 0.01)
        #expect(rt.state.log == ["poll", "first", "action", "action", "last", "poll", "nested", "poll"])
        #expect(!rt.hasPendingInput && !rt.inputPollCapped)
        #expect(rt.queuedInputArrivals.sentKeys.isEmpty)
    }

    @Test func aLayoutPanicDropsTheRestOfTheObserverBatch() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(120, 50), pixelScale: 1) { _, _ in
            col().size(120, 50)
                .child(el().key("one").size(100, 20).onLayoutTx { state, _, tx in
                    state.log.append("first")
                    tx.quit()
                    tx.setTitle("failed")
                    if runePanicIsRecoverable { runePanic("layout") }
                })
                .child(el().key("two").size(100, 20).onLayout { state, _ in
                    state.log.append("second")
                })
        }
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "one")?.path)
        _ = rt.frame(at: 0.01)
        #expect(rt.panicReport?.details == "[handler] layout (element=\(path))")
        #expect(rt.state.log == ["first"])
        #expect(!rt.quitRequested && rt.windowTitle != "failed")
    }

    @Test func aMountPanicDropsTheWriteAndStopsItsSibling() {
        let rt = Runtime(state: Model(), viewport: Vec2(120, 50), pixelScale: 1) { _, _ in
            col().size(120, 50)
                .child(el().key("one").size(100, 20).onMount { state, tx in
                    state.log.append("first")
                    tx.copyText("aborted")
                    tx.reportPanic("mount")
                })
                .child(el().key("two").size(100, 20).onMount { state, _ in
                    state.log.append("second")
                })
        }
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)
        #expect(rt.panicReport?.details == "[handler] mount (element=one)")
        #expect(rt.state.log == ["first"] && rt.copyRequest == nil)
        #expect(rt.lastElements.contains { $0.key == "rune-panic-fallback" })
    }

    @Test(arguments: ["focus", "visibility", "modifiers"])
    func hostCallbacksUseTheHandlerPhase(_ phase: String) {
        let rt = Runtime(state: Model(), viewport: Vec2(120, 50), pixelScale: 1) { _, _ in el() }
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)
        switch phase {
        case "focus":
            rt.onFocus = { _, _, tx in tx.quit(); tx.reportPanic("focus") }
            rt.windowFocus(false, at: 0.01)
        case "visibility":
            rt.onVisibility = { _, _, tx in tx.quit(); tx.reportPanic("visibility") }
            rt.setLiveVisible(false, at: 0.01)
        default:
            rt.onModifiers = { _, _, tx in tx.quit(); tx.reportPanic("modifiers") }
            rt.dispatchModifiers(Mods(alt: true), at: 0.01)
        }
        _ = rt.frame(at: 0.02)
        #expect(rt.panicReport?.phase == .handler)
        #expect(rt.panicReport?.message == phase && !rt.quitRequested)
        #expect(rt.lastElements.contains { $0.key == "rune-panic-fallback" })
    }

    @Test func aSelfDispatchingCommandYieldsThenResumesWithoutLosingAnAction() {
        let limit = requestedPollMaxRounds + 3
        let rt = Runtime(state: Model(), viewport: Vec2(120, 50), pixelScale: 1) { _, _ in
            el().key("target").size(120, 50).onAction(RepeatAction.self) { state, tx in
                state.count += 1
                if state.count < limit { tx.dispatchAction(RepeatAction.self) }
                return true
            }
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.dispatchAction(RepeatAction.self) }
        _ = rt.frame(at: 0.01)
        #expect(rt.state.count == 1 + requestedPollMaxRounds)
        #expect(rt.inputPollCapped && rt.hasPendingInput)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.count == limit)
        #expect(!rt.inputPollCapped && !rt.hasPendingInput)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.count == limit)
    }

    @Test(arguments: [false, true])
    func abortingAKeyStopsThisTurnEvenWhenTheHookRecoversImmediately(_ retry: Bool) {
        let rt = Runtime(state: Model(), viewport: Vec2(220, 120), pixelScale: 1) { _, _ in
            el().key("main").size(220, 120)
        }
        rt.onPanic { state, report, tx in
            state.log.append(report.details)
            if retry { tx.recoverPanic() }
        }
        rt.globalOnKey = { state, event, tx in
            guard case .text(let key) = event.key else { return false }
            state.log.append(key)
            if key == "fail" {
                tx.quit()
                tx.setTitle("failed")
                tx.requestPoll()
                tx.sendKey(KeyEvent(key: .text("requeued")))
                #expect(runePanicIsRecoverable)
                if runePanicIsRecoverable { runePanic("key panic") }
                return false
            }
            tx.setTitle(key)
            return true
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            for key in ["first", "fail", "last"] { tx.sendKey(KeyEvent(key: .text(key))) }
        }
        _ = rt.frame(at: 0.01)
        #expect(rt.state.log == ["first", "fail", "[handler] key panic"])
        #expect(rt.windowTitle == "first")
        #expect(!rt.quitRequested && !rt.hasPendingInput)
        #expect(rt.isPanicked == !retry)
        #expect(rt.panicRecovery.caughtInFrame)
        if !retry { rt.recoverPanic(at: 0.02) }
        _ = rt.frame(at: 0.02)
        #expect(!rt.isPanicked && !rt.panicRecovery.caughtInFrame)
        #expect(rt.state.log == ["first", "fail", "[handler] key panic"])
    }

    @Test func failedLocalPollStillInvalidatesSharedPeers() {
        let shared = SharedState<Model>()
        let runtime = Runtime(state: Model(), viewport: Vec2(160, 80), pixelScale: 1) { _, _ in el() }
        let peer = Runtime(state: Model(), viewport: Vec2(160, 80), pixelScale: 1) { value, _ in
            text(String(value.count)).key("count")
        }
        runtime.linkSharedState(shared, waker: Waker())
        peer.linkSharedState(shared, waker: Waker())
        runtime.recoverPanics(true)
        _ = runtime.frame(at: 0)
        _ = peer.frame(at: 0)
        #expect(!peer.isSharedStale)
        runtime.poll = { state, _, tx in
            state.count += 1
            tx.localOnly()
            tx.setTitle("failed")
            tx.reportPanic("poll panic")
            return false
        }
        _ = runtime.frame(at: 0.1)
        #expect(runtime.panicReport?.phase == .poll)
        #expect(runtime.windowTitle != "failed")
        #expect(peer.isSharedStale)
        _ = peer.frame(at: 0.2)
        #expect(peer.state.count == 1 && !peer.isPanicked)
        _ = runtime.frame(at: 0.3)
        #expect(runtime.state.count == 1)
    }
}
