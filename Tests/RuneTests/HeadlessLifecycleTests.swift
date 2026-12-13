// crates/rune/src/runtime/shared_state/headless_{on_ready,quit_cleanup,handle}_tests.rs
import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
import Testing
@testable import Rune

@Suite("Windowless app lifecycle")
struct HeadlessLifecycleTests {
    private struct State {
        var events: [String] = []
        var token: QuitCleanup?
        var deferExit = false
        var value = 0
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = [String]()
        var events: [String] { lock.withLock { storage } }
        func record(_ value: String) { lock.withLock { storage.append(value) } }
    }

    private func app(_ log: Log = Log()) -> App<State> {
        App(title: "Primary", size: Vec2(120, 80), state: State()) { state, cx in
            log.record("view \(cx.windowKey ?? "?") \(state.value)")
            return text("\(state.value)").key("value-\(state.value)")
        }
    }

    @Test func readyAfterFirstFrameAndQueuedBatchOrder() {
        let log = Log()
        let base = app(log)
        let handle = base.handle()
        let runtime = base.onReady { window in
            log.record("ready \(window.key)")
            handle.update { s, tx in
                s.events.append(tx.windowKey ?? "missing")
                s.value += 2
                handle.update { state, _ in state.value += 4 }
            }
        }.headlessRuntimeWithOnReady()
        runtime.setWindowKey("custom")
        handle.update { s, tx in
            s.events.append(tx.windowKey ?? "missing")
            s.value += 1
        }
        #expect(runtime.state.value == 0)
        _ = runtime.contentHeight()
        #expect(!log.events.contains("ready custom"))
        _ = runtime.frame(at: 0)
        #expect(runtime.state.value == 1)
        #expect(runtime.find("value-1") != nil)
        #expect(log.events.suffix(2) == ["view custom 1", "ready custom"])
        _ = runtime.frame(at: 0.01)
        #expect(runtime.state.value == 3)
        #expect(runtime.state.events == ["custom", "custom"])
        _ = runtime.frame(at: 0.02)
        #expect(runtime.state.value == 7)
        #expect(log.events.filter { $0 == "ready custom" }.count == 1)
    }

    @Test func ordinaryHeadlessAndEarlyExitSkipReady() {
        let log = Log()
        let base = app().onReady { _ in log.record("ready") }
        _ = base.headlessRuntime().frame(at: 0)
        let closed = base.headlessRuntimeWithOnReady()
        #expect(closed.requestClose() == .close)
        #expect(closed.windowClosed)
        _ = closed.frame(at: 0)
        let quitting = base.headlessRuntimeWithOnReady()
        #expect(quitting.requestQuit(.user) == .quit)
        _ = quitting.frame(at: 0)
        #expect(quitting.windowClosed && quitting.quitted)
        #expect(log.events.isEmpty)
    }

    @Test func readyMaterializesPeerWithoutRunningItsHook() throws {
        let log = Log()
        let base = app()
        let handle = base.handle()
        let rt = base.onReady { _ in
            log.record("primary")
            handle.openSharedWindow(SharedWindowSpec<State>("peer", title: "Peer", size: Vec2(100, 80)) { _, _ in
                el()
            }.onReady { _ in log.record("secondary") })
            handle.update { state, _ in state.value += 1 }
        }.headlessRuntimeWithOnReady()
        _ = rt.frame(at: 0)
        #expect(rt.sharedWindowKeys() == ["peer"])
        let value = try #require(rt.withWindow("peer") { peer in
            _ = peer.frame(at: 0)
            return peer.state.value
        })
        #expect(value == 0)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.value == 1)
        #expect(log.events == ["primary"])
    }

    @Test func closeAndQuitDeferralsAndScopedReason() {
        let rt = app().onCloseRequest { state, tx in
            if state.deferExit { return .defer }
            tx.closeWindow()
            return .defer
        }.onQuitRequestWithReason { state, reason, tx in
            #expect(!quitting() && quitReason() == reason)
            state.events.append("request")
            if state.deferExit { return .defer }
            tx.relaunch()
            return .defer
        }.onQuit { state, _ in
            #expect(quitting() && quitReason() == .user)
            state.events.append("quit")
        }.onClose { state, _ in state.events.append("close"); return true }
            .onQuitCleanup(.seconds(2)) { state, token, _ in
                #expect(quitting() && !sessionEnding())
                state.events.append("cleanup")
                token.finish()
            }.headlessRuntime()
        rt.state.deferExit = true
        #expect(rt.requestClose() == .defer)
        #expect(rt.requestQuit(.user) == .defer)
        #expect(rt.quitCleanupStatus == .idle)
        rt.state.deferExit = false
        #expect(rt.requestClose() == .close)
        #expect(rt.requestQuit(.user) == .quit)
        #expect(rt.requestQuit(.user) == .quit)
        #expect(rt.quitCleanupStatus == .completed)
        #expect(rt.state.events == ["request", "close", "request", "quit", "cleanup"])
    }

    @Test func explicitAndImplicitCompletionRunOnce() {
        for explicit in [true, false] {
            let rt = app().onQuit { s, _ in s.events.append("quit") }
                .onQuitCleanup(.seconds(1)) { state, token, _ in
                    state.events.append("cleanup")
                    if explicit { token.finish(); token.finish() }
                }
                .onClose { s, _ in s.events.append("close"); return true }.headlessRuntime()
            #expect(rt.requestQuit() == .quit)
            #expect(rt.quitCleanupStatus == .completed)
            #expect(rt.windowClosed && !rt.liveVisible)
            #expect(rt.requestQuit() == .quit)
            #expect(rt.state.events == ["quit", "cleanup", "close"])
        }
    }

    @Test func asyncCompletionAppliesQueuedUpdateBeforeClose() {
        let base = app()
        let handle = base.handle()
        let rt = base.onQuitCleanup(.seconds(2)) { s, token, _ in s.token = token }
            .onClose { state, _ in
                state.events.append("closed \(state.value)")
                return true
            }.headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.requestQuit() == .quit)
        #expect(rt.quitCleanupStatus == .waiting)
        #expect(!rt.windowClosed && !rt.liveVisible)
        #expect(rt.requestClose() == .close && !rt.windowClosed)
        let token = rt.state.token
        handle.update { state, _ in state.value = 17 }
        token?.finish()
        #expect(rt.headlessHandleWoken)
        _ = rt.frame(at: 2)
        #expect(rt.windowClosed && rt.quitCleanupStatus == .completed)
        #expect(rt.state.events == ["closed 17"])
    }

    @Test func virtualDeadlineAndSessionEnd() {
        let base = app().onQuitCleanup(.seconds(2)) { s, token, _ in s.token = token }
            .keepVisibleDuringQuitCleanup()
            .onClose { s, _ in s.events.append(sessionEnding() ? "end" : "closed"); return true }
        let rt = base.headlessRuntime()
        _ = rt.frame(at: 5)
        #expect(rt.requestQuit() == .quit)
        #expect(rt.liveVisible && rt.quitCleanupStatus == .waiting)
        _ = rt.frame(at: 6.99)
        #expect(rt.quitCleanupStatus == .waiting)
        _ = rt.frame(at: 7)
        #expect(rt.quitCleanupStatus == .timedOut)
        rt.state.token?.finish()
        #expect(rt.quitCleanupStatus == .timedOut)
        let ended = base.headlessRuntime()
        _ = ended.requestQuit()
        _ = ended.requestQuit(.sessionEnd)
        #expect(ended.quitCleanupStatus == .sessionEnd && ended.windowClosed)
        #expect(ended.quitReason == .sessionEnd && ended.state.events == ["end"])
        let early = base.headlessRuntime()
        _ = early.requestQuit(.sessionEnd)
        #expect(early.state.token == nil && early.quitCleanupStatus == .idle)
        #expect(early.windowClosed)
    }

    @Test func zeroTimeoutAndDropDoNotReactivateHost() {
        let zero = app().onQuitCleanup(.zero) { s, token, _ in s.token = token }.headlessRuntime()
        _ = zero.requestQuit()
        #expect(zero.quitCleanupStatus == .timedOut)
        var rt: Runtime<State>? = app().onQuitCleanup(.seconds(10)) { s, token, _ in
            s.token = token
        }.headlessRuntime()
        _ = rt?.requestQuit()
        let token = rt?.state.token
        let barrier = rt?.headlessLifecycle?.barrier
        #expect(barrier?.isClosed == false)
        rt = nil
        #expect(barrier?.isClosed == true)
        token?.finish()
        #expect(barrier?.remaining == 0)
    }

    @Test func cleanupBarrierConcurrentFinishAndClose() {
        let log = Log()
        let barrier = CleanupBarrier(count: 8) { log.record("done") }
        let tokens = barrier.tokens(8)
        #if canImport(Dispatch) && !os(WASI)
        DispatchQueue.concurrentPerform(iterations: 128) { i in tokens[i % 8].finish() }
        #else
        for token in tokens { token.finish() }
        #endif
        #expect(barrier.isClosed && barrier.remaining == 0)
        #expect(log.events == ["done"])
        let aborted = CleanupBarrier(count: 1) { log.record("unexpected wake") }
        let token = aborted.tokens(1)[0]
        aborted.close()
        token.finish()
        #expect(aborted.remaining == 0 && log.events == ["done"])
        #expect(CleanupBarrier(count: 0).isClosed)
    }

    @Test func recoverableReadyRunsOnlyOnce() {
        let log = Log()
        let rt = app().recoverPanics(true).onReady { _ in
            log.record("ready")
            runePanic("startup failure")
        }.headlessRuntimeWithOnReady()
        _ = rt.frame(at: 0)
        #expect(rt.panicReport?.phase == .update)
        rt.recoverPanic()
        _ = rt.frame(at: 0.02)
        #expect(log.events == ["ready"])
    }

    @Test func synchronousSetupWakeAndUrgentUpdates() {
        let base = app().setup { $0.wake() }
        let handle = base.handle()
        let rt = base.headlessRuntime()
        #expect(rt.headlessHandleWoken)
        _ = rt.frame(at: 0)
        #expect(!rt.headlessHandleWoken)
        handle.update { state, _ in state.events.append("one") }
        handle.updateIf { state, _ in state.events.append("two"); return false }
        handle.updateUrgent { state, _ in state.events.append("three") }
        _ = rt.frame(at: 0.001)
        #expect(rt.state.events == ["one", "two", "three"])
        #expect(!rt.headlessHandleWoken)
    }

    @Test func cleanupWaitsWithoutNestingTurnScopes() {
        let log = Log()
        let rt = app().turnScope { state, body in
            log.record("enter")
            body(&state)
            log.record("exit")
        }.onQuit { _, _ in log.record("quit") }
            .onQuitCleanup(.seconds(2)) { _, token, _ in log.record("cleanup"); token.finish() }
            .onClose { _, _ in log.record("close"); return true }.headlessRuntime()
        _ = rt.requestQuit()
        #expect(log.events == ["enter", "quit", "exit", "enter", "cleanup", "exit", "enter", "close", "exit"])
    }
}
