import Foundation
import Testing
@testable import Rune
#if os(macOS)
import AppKit
#endif

@Suite struct WindowMinimizedTests {
    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var result: Bool?
        var reads: Int { lock.withLock { count } }
        func set(_ value: Bool?) { lock.withLock { result = value } }
        func get() -> Bool? { lock.withLock { count += 1; return result } }
    }

    @Test func uncreatedAndUnsupportedWindowsAreUnknown() {
        let window = WindowHandle()
        let app = AppHandle<Int>()
        #expect(window.isVisible)
        #expect(window.isMinimized == nil)
        #expect(app.isMinimized == nil)
        app.shared.bindMinimizedWindow(window)
        app.shared.setVisible(true)
        window.setReady(true)
        #expect(window.isMinimized == nil)
        #expect(app.isMinimized == nil)
    }

    @Test func liveQueriesDoNotRecycleTheLastAnswer() {
        let probe = Probe()
        let window = WindowHandle()
        let app = AppHandle<Int>()
        app.shared.bindMinimizedWindow(window)
        app.shared.setVisible(true)
        window.minimizedState.install(shown: true) { probe.get() }
        probe.set(false)
        #expect(window.isMinimized == false)
        probe.set(true)
        window.updateVisibility(false, minimized: true)
        app.shared.setVisible(false)
        #expect(window.isMinimized == true)
        #expect(app.isMinimized == true)
        probe.set(nil)
        #expect(window.isMinimized == nil)
        probe.set(true)
        let reads = probe.reads
        window.hideNow()
        #expect(app.isMinimized == nil)
        #expect(window.isMinimized == nil)
        #expect(probe.reads == reads)
        window.show()
        #expect(window.isMinimized == true)
        window.unbind()
        #expect(app.isMinimized == nil)
        window.minimizedState.install(shown: true) { false }
        #expect(app.isMinimized == false)
        window.markClosed()
        #expect(app.isMinimized == nil)
        window.show()
        #expect(window.isMinimized == nil)
        let replacement = WindowHandle()
        replacement.minimizedState.install(shown: true) { true }
        app.shared.bindMinimizedWindow(replacement)
        #expect(app.isMinimized == true)
        app.shared.closeHost()
        #expect(app.isMinimized == nil)
    }

    @Test func panelsSkipLiveQueriesAndOffMainUsesOnlyTheCache() {
        let state = WindowMinimizedState()
        let probe = Probe()
        state.install(shown: true, panel: true) { probe.get() }
        #expect(state.query(onMain: true) == false)
        #expect(state.query(onMain: false) == false)
        #expect(probe.reads == 0)
        state.install(shown: true, cacheOnlyOffMain: true, initial: false) { probe.get() }
        probe.set(true)
        #expect(state.query(onMain: false) == false)
        #expect(probe.reads == 0)
        #expect(state.query(onMain: true) == true)
        #expect(state.query(onMain: false) == true)
        probe.set(nil)
        #expect(state.query(onMain: true) == nil)
        #expect(state.query(onMain: false) == true)
        #expect(probe.reads == 2)
        state.setShown(false)
        #expect(state.query(onMain: false) == nil)
        #expect(state.query(onMain: true) == nil)
    }

    @Test func changesDuringALiveQueryInvalidateItsAnswer() {
        let state = WindowMinimizedState()
        state.install(shown: true) { [weak state] in
            state?.clear()
            return true
        }
        #expect(state.query() == nil)
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test func miniaturizationNotificationsAreScopedToTheBoundWindowAndObserverLifetime() {
        let window = NSObject()
        let other = NSObject()
        let center = NotificationCenter()
        let mini = Notification.Name("NSWindowDidMiniaturizeNotification")
        let restore = Notification.Name("NSWindowDidDeminiaturizeNotification")
        let state = WindowMinimizedState()
        var observations: MiniaturizationObservers? = MiniaturizationObservers(window, state: state,
            miniaturize: mini, deminiaturize: restore, center: center)
        weak let lifetime = observations
        state.install(shown: true, cacheOnlyOffMain: true, observer: observations) { nil }
        center.post(name: mini, object: other)
        #expect(state.query(onMain: false) == nil)
        center.post(name: mini, object: window)
        #expect(state.query(onMain: false) == true)
        center.post(name: restore, object: window)
        #expect(state.query(onMain: false) == false)
        state.install(shown: true, cacheOnlyOffMain: true, initial: false) { nil }
        center.post(name: mini, object: window)
        #expect(state.query(onMain: false) == false)
        observations = nil
        #expect(lifetime == nil)
        center.post(name: mini, object: window)
        #expect(state.query(onMain: false) == false)
    }
    #endif

    #if !os(WASI)
    @Test func workerReturnsCachedStateWhileAMainReadIsInFlight() {
        let state = WindowMinimizedState()
        let started = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        let probe = Probe()
        state.install(shown: true, cacheOnlyOffMain: true, initial: false) {
            started.signal()
            _ = finish.wait(timeout: .now() + 5)
            return true
        }
        DispatchQueue.global().async {
            probe.set(state.query(onMain: true))
            completed.signal()
        }
        defer { finish.signal() }
        #expect(started.wait(timeout: .now() + 2) == .success)
        #expect(state.query(onMain: false) == false)
        // A replacement window must never adopt a late result from the old one.
        state.install(shown: true, cacheOnlyOffMain: true, initial: false) { false }
        finish.signal()
        #expect(completed.wait(timeout: .now() + 2) == .success)
        #expect(probe.get() == nil)
        #expect(state.query(onMain: false) == false)
    }

    @Test func workerCanReadAppAndWindowHandles() async {
        let app = AppHandle<Int>()
        let window = WindowHandle()
        app.shared.bindMinimizedWindow(window)
        window.minimizedState.install(shown: true) { true }
        let result = await Task.detached { (window.isMinimized, app.isMinimized) }.value
        #expect(result.0 == true)
        #expect(result.1 == true)
    }
    #endif
}
