// crates/rune/src/window/host/lifecycle/close_tests.rs and window/handle_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Window creation and permanent teardown")
struct WindowOpeningTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func record(_ line: String) { lock.withLock { lines.append(line) } }
        var values: [String] { lock.withLock { lines } }
    }

    private struct Model {
        var tag = "initial"
    }

    private func app(_ log: Log) -> App<Model> {
        App("Probe", size: Vec2(120, 80), init: { log.record("init"); return Model() }) { _, _ in
            log.record("view")
            return el()
        }
    }

    @Test func dynamicFailureClosesBothQueuesBeforeOrderedHooks() {
        let log = Log()
        let handle = WindowHandle(key: "tool")
        let base = app(log)
        let appHandle = base.handle()
        let spec = AppWindowSpec(app: base.keepRunning()
            .onOpenFailed { state, reason, tx in
                log.record("failed \(tx.windowKey ?? "?") \(reason)")
                #expect(handle.isClosed && !handle.isReady)
                #expect(handle.failure() == reason)
                #expect(appHandle.windowError == reason)
                #expect(appHandle.shared.isClosed)
                state.tag = "after failure"
                handle.focus()
                appHandle.open()
            }
            .onClose { state, tx in
                log.record("closed \(state.tag)")
                #expect(handle.isClosed && handle.failure() == "no surface")
                tx.quit()
                return false
            }
            .onReady { _ in log.record("ready") }, key: handle.key)
        let entry = TypedHostedWindowEntry(spec: spec, handle: handle, secondary: false)
        handle.show()
        handle.activate()
        appHandle.update { _, _ in log.record("stale update") }
        #expect(entry.finishCreation(error: "no surface", dynamic: true))
        #expect(entry.finishCreation(error: "second failure", dynamic: true))
        entry.fireOnReady()
        #expect(log.values == ["init", "failed tool no surface", "closed after failure"])
        #expect(!handle.isVisible && !handle.headlessPending)
        #expect(handle.takeExtendedHeadless().isEmpty)
        #expect(handle.failure() == "no surface")
        #expect(appHandle.shared.take().isEmpty)
        appHandle.update { _, _ in log.record("late update") }
        appHandle.show()
        #expect(appHandle.shared.take().isEmpty)
    }

    @Test func startupRetryClearsBothErrorsAndDoesNotFinish() {
        let log = Log()
        let handle = WindowHandle(key: "main")
        let base = app(log).keepRunning()
            .onOpenFailed { _, _, _ in log.record("failed") }
            .onClose { _, _ in log.record("closed"); return true }
            .onReady { _ in log.record("ready") }
        let spec = AppWindowSpec(app: base, key: handle.key)
        let entry = TypedHostedWindowEntry(spec: spec, handle: handle, secondary: false)
        #expect(!entry.finishCreation(error: "retry", dynamic: false))
        #expect(handle.failure() == "retry")
        #expect(base.handle().windowError == "retry")
        #expect(!handle.isClosed && !base.handle().shared.isClosed)
        #expect(log.values.isEmpty)
        base.handle().update { _, _ in log.record("update") }
        #expect(base.handle().shared.takeCreationRetry() == .wait)
        base.handle().open()
        #expect(base.handle().shared.takeCreationRetry() == .retry)
        #expect(base.handle().shared.takeCreationRetry() == .wait)
        #expect(base.handle().shared.take().updates.count == 1)
        handle.open()
        #expect(handle.takeCreationRetry())
        #expect(!handle.takeCreationRetry())
        #expect(!entry.finishCreation(error: nil, dynamic: false))
        #expect(handle.failure() == nil && base.handle().windowError == nil)
        entry.fireOnReady()
        #expect(log.values == ["ready"])
    }

    @Test func closeWithoutFailureHookUsesExistingRuntimeAndFailureCanBeRetriedUnderNewKeyOwner() {
        let log = Log()
        let spec = AppWindowSpec(app: app(log), key: "tool").onClose { s, _ in log.record(s.tag) }
        let handle = WindowHandle(key: spec.key)
        let entry = TypedHostedWindowEntry(spec: spec, handle: handle, secondary: false)
        let rt = Runtime(state: Model(tag: "configured"), viewport: Vec2(200, 100)) { _, _ in el() }
        #expect(entry.finishCreation(error: "setup", dynamic: false, runtimeObj: rt))
        #expect(log.values == ["configured"])
        #expect(handle.isClosed && handle.failure() == "setup")
        let fresh = AppWindowSpec(app: app(log), key: spec.key).boxed()
        #expect(fresh.admitOpen(keyTaken: false))
        #expect(!fresh.handle.isClosed && fresh.handle.failure() == nil)
    }

    @Test func rejectionNeverConstructsAHost() {
        for key in ["", "tool"] {
            let log = Log()
            let base = app(log).onOpenFailed { _, _, _ in log.record("failed") }
                .onClose { _, _ in log.record("closed"); return true }
            let spec = AppWindowSpec(app: base, key: key).boxed()
            spec.handle.show()
            #expect(!spec.admitOpen(keyTaken: true))
            #expect(spec.handle.isClosed)
            #expect(spec.handle.failure() == (key.isEmpty ? "empty window key" : #"a window keyed "tool" is already open"#))
            #expect(base.handle().windowError == spec.handle.failure())
            #expect(base.handle().shared.isClosed && !spec.handle.headlessPending)
            #expect(log.values.isEmpty)
        }
    }

    @Test func rejectedSharedSpecDoesNotCloseTheModelAndFailureUpdatesIt() throws {
        let log = Log()
        let primary = Runtime(state: Model(), viewport: Vec2(100, 80)) { _, _ in el() }
        let shared = SharedState<Model>()
        primary.linkSharedState(shared, waker: Waker())
        defer { primary.unlinkSharedState() }
        let spec = SharedWindowSpec<Model>("tool", title: "Tool", size: Vec2(100, 80)) { _, _ in el() }
            .onOpenFailed { s, reason, _ in s.tag = reason; log.record("failed") }
            .onClose { s, _ in log.record("close \(s.tag)") }
        let duplicate = AnyWindowSpec.sharedSecondary(spec, shared: shared, handle: WindowHandle(key: spec.key))
        #expect(!duplicate.admitOpen(keyTaken: true))
        #expect(duplicate.handle.isClosed)
        #expect(log.values.isEmpty && shared.state?.tag == "initial")
        let failed = AnyWindowSpec.sharedSecondary(spec, shared: shared, handle: WindowHandle(key: spec.key))
        let entry = try #require(failed.nativeHostEntry as? TypedHostedWindowEntry<Model>)
        #expect(entry.finishCreation(error: "swapchain", dynamic: true))
        #expect(log.values == ["failed", "close swapchain"])
        #expect(primary.state.tag == "swapchain")
        #expect(shared.state?.tag == primary.state.tag)
        #expect(shared.peerCount == 1)
    }

    @Test func permanentCloseDropsRequestsAndCannotBeUndoneByUnbinding() throws {
        let log = Log()
        let window = WindowHandle(key: "tool")
        window.bind(slot: 1, dispatch: { _, _ in log.record("direct") })
        window.bindExtended { _ in log.record("extended") }
        window.setReady(true)
        window.show()
        window.setLogicalPosition((1, 2))
        #expect(window.markClosed("failed"))
        #expect(!window.markClosed("second"))
        window.unbind()
        window.show()
        window.focus()
        window.activate()
        window.setTitle("late")
        window.setReady(true)
        window.bind(slot: 2, dispatch: { _, _ in log.record("rebound") })
        window.bindExtended { _ in log.record("late") }
        window.open()
        window.activate()
        #expect(log.values == ["direct", "extended"])
        #expect(window.isClosed && !window.isReady && !window.isVisible)
        #expect(window.failure() == "failed" && window.title == "tool")
        #expect(!window.headlessPending && window.takeExtendedHeadless().isEmpty)
        #expect(throws: WindowHandleError.closed) { try window.setClickThrough(true) }
    }

    @Test func parentClosureRejectsPendingAndFutureSharedWindowsWithoutCreatingTheirState() {
        let app = AppHandle<Model>()
        let spec = SharedWindowSpec<Model>("pending", title: "Tool", size: Vec2(50, 50)) { _, _ in el() }
        let first = app.openSharedWindow(spec)
        #expect(!first.isClosed)
        app.shared.closeHost()
        for handle in [first, app.openSharedWindow(spec)] {
            #expect(handle.isClosed)
            #expect(handle.failure() == "parent window is closed")
        }
    }

    @Test func headlessSharedDuplicatesCloseOnlyTheirOwnHandleAndReleaseTheKey() {
        let base = app(Log())
        let rt = base.headlessRuntime()
        let child = SharedWindowSpec<Model>("tool", title: "Tool", size: Vec2(100, 80)) { _, _ in el() }
        let first = base.handle().openSharedWindow(child)
        let duplicate = base.handle().openSharedWindow(child)
        _ = rt.frame(at: 0)
        #expect(duplicate.isClosed && duplicate.failure()?.contains("tool") == true)
        #expect(!first.isClosed && !base.handle().shared.isClosed)
        first.close()
        _ = rt.frame(at: 0.1)
        #expect(first.isClosed && first.failure() == nil)
        let replacement = base.handle().openSharedWindow(child)
        _ = rt.frame(at: 0.2)
        #expect(!replacement.isClosed && rt.withWindow("tool") { _ in true } == true)
    }
}
