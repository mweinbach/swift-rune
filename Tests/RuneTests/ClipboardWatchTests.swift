import Foundation
import RuneMotion
import Testing
@testable import Rune
#if os(Linux)
import CRuneDesktopServices
#endif

private final class ClipboardSeries<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var history: [Value] = []
    func append(_ value: Value) { lock.withLock { history.append(value) } }
    var values: [Value] { lock.withLock { history } }
}

private final class ClipboardCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: ClipboardSubscription?
    func install(_ subscription: ClipboardSubscription) { lock.withLock { token = subscription } }
    func cancel() {
        let old = lock.withLock { () -> ClipboardSubscription? in
            defer { token = nil }
            return token
        }
        old?.cancel()
    }
}

@Suite("Clipboard change subscriptions", .serialized)
struct ClipboardWatchTests {
    @Test func deduplicationHandlesMissingSamplesAndSequenceWrap() {
        var tracker = ClipboardRevisionTracker()
        #expect(tracker.observePoll(nil) == false)
        #expect(tracker.observePoll(41) == false)
        #expect(tracker.observePoll(nil) == false)
        #expect(tracker.observePoll(41) == false)
        #expect(tracker.observePoll(42) == true)
        #expect(tracker.observePush(42) == false)
        #expect(tracker.observePush(nil) == true)
        #expect(tracker.observePush(nil) == true)
        #expect(tracker.observePush(42) == true)
        tracker.seed(UInt64(UInt32.max))
        #expect(tracker.observePush(0) == true)
        #expect(tracker.observePush(0) == false)
    }

    @Test func memorySubscribersReadFromCallbacksAndDropIndependently() {
        let board = Clipboard.memory()
        let first = ClipboardSeries<String>()
        let second = ClipboardSeries<UInt64>()
        let one = board.onChanged { first.append(board.readRich().content.text) }
        var two: ClipboardSubscription? = board.onChanged { second.append(board.revision()) }
        #expect(first.values.isEmpty)
        #expect(board.changes.count == 2)
        board.setText("first")
        board.setText("first")
        board.setOffer(ClipboardOffer().text("second"))
        board.setPrimaryText("independent")
        board.setPrimaryOffer(ClipboardOffer().text("also independent"))
        #expect(first.values == ["first", "first", "second"])
        #expect(second.values == [1, 2, 3])
        #expect(two?.isActive == true)
        two = nil
        #expect(board.changes.count == 1)
        board.clear()
        #expect(first.values.last == "")
        #expect(second.values == [1, 2, 3])
        one.cancel()
        one.cancel()
        #expect(!one.isActive)
        #expect(board.changes.count == 0)
        board.setContent(ClipboardContent("later"))
        #expect(first.values.count == 4)
    }

    @Test func failedAndSupersededWritesNeverNotify() {
        let board = Clipboard.memory()
        let updates = ClipboardSeries<UInt64>()
        let token = board.onChanged { updates.append(board.revision()) }
        defer { token.cancel() }
        board.setFailWrites("denied")
        board.writeText("first")
        let secret = board.writeSecret("denied")
        #expect(!secret.clearNow())
        _ = board.writeFormats(ClipboardOffer().text("denied"))
        #expect(updates.values.isEmpty)
        board.setFailWrites(nil)
        let stamp = board.beginAsyncWrite()
        board.writeText("newer")
        let image = ClipboardImage(width: 1, height: 1, pngData: Data([1]))
        _ = board.commitImageWrite(image, stamp: stamp)
        #expect(updates.values == [1])
        let second = board.writeSecret("short-lived")
        #expect(second.clearNow())
        #expect(!second.clearNow())
        #expect(updates.values == [1, 2, 3])
    }

    @Test func reentrantWritesAreQueuedAndCallbacksCanUnsubscribeThemselves() {
        let board = Clipboard.memory()
        let order = ClipboardSeries<String>()
        let box = ClipboardCancelBox()
        box.install(board.onChanged {
            order.append("start")
            board.writeText("from callback")
            board.writeText("coalesced")
            box.cancel()
            order.append("end")
        })
        let other = board.onChanged { order.append(board.readRich().content.text) }
        defer { other.cancel() }
        board.writeText("outer")
        #expect(order.values == ["start", "end", "coalesced", "coalesced"])
        #expect(board.revision() == 3)
        #expect(board.changes.count == 1)
    }

    @Test func nestedWritesStayBoundedAcrossManyPasses() {
        let board = Clipboard.memory()
        let token = board.onChanged {
            if board.revision() < 2_000 { board.writeText("next") }
        }
        defer { token.cancel() }
        board.writeText("first")
        #expect(board.revision() == 2_000)
    }

    @Test @MainActor func liveHostsQueueUpdatesAndShutdownEvenWithoutAQuitHook() {
        let board = Clipboard.memory()
        let app = App(state: 0) { _, _ in el() }.onClipboardChange { state, _ in state += 1 }
        let runtime = app.makeRuntime()
        let queue = app.sharedHandle.shared
        let spec = AppWindowSpec.fromApp("clipboard", app)
        #expect(spec.onClipboardChange != nil)
        #expect(spec.clearOnClipboardChange().onClipboardChange == nil)
        #expect(app.clearOnClipboardChange().makeRuntime().onClipboardChange == nil)
        #expect(runtime.clipboardSubscription == nil)
        #expect(runtime.dispatchClipboardChange(at: 0))
        #expect(runtime.state == 1)
        let other = App(state: 0) { _, _ in el() }.onClipboardChange { state, _ in state += 10 }
        let second = other.makeRuntime()
        runtime.watchClipboardChanges(shared: queue, board: board)
        second.watchClipboardChanges(shared: other.sharedHandle.shared, board: board)
        #expect(board.changes.count == 2)
        board.setText("from the OS")
        #expect(runtime.state == 1 && second.state == 0)
        _ = queue.applyStateUpdates(to: runtime, at: 1)
        _ = other.sharedHandle.shared.applyStateUpdates(to: second, at: 1)
        #expect(runtime.state == 2 && second.state == 10)
        board.clear()
        runtime.dispatchQuit()
        #expect(board.changes.count == 1)
        _ = queue.applyStateUpdates(to: runtime, at: 2)
        _ = other.sharedHandle.shared.applyStateUpdates(to: second, at: 2)
        #expect(runtime.state == 2 && second.state == 20)
        second.dispatchQuit()
        #expect(board.changes.count == 0)
    }

    #if os(Linux)
    /// Run only on an isolated Weston compositor without data-control, e.g.
    /// the headless kiosk shell used by the native platform tests.
    @Test func focusedWaylandTracksEachSeatAndReseedsOnRestart() throws {
        guard ProcessInfo.processInfo.environment["RUNE_TEST_FOCUSED_WAYLAND"] == "1" else { return }
        #expect(Clipboard.revision() == nil)
        let seen = ClipboardSeries<UInt64?>()
        let observer = Clipboard.onChanged { seen.append(Clipboard.revision()) }
        let first = try #require(Clipboard.revision())
        let sibling = clipboardOnChanged {}
        rune_clipboard_watch_focused_selection(1, 0)
        rune_clipboard_watch_focused_selection(1, 1)
        rune_clipboard_watch_focused_selection(1, 1)
        rune_clipboard_watch_focused_selection(2, 1)
        rune_clipboard_watch_focused_selection(1, 0)
        rune_clipboard_watch_focused_selection(1, 0)
        rune_clipboard_watch_focused_selection(2, 0)
        #expect(seen.values == (1...5).map { first + UInt64($0) })
        observer.cancel()
        #expect(Clipboard.revision() == first + 5)
        sibling.cancel()
        #expect(Clipboard.revision() == nil)
        let fresh = Clipboard.onChanged {}
        defer { fresh.cancel() }
        #expect(try #require(Clipboard.revision()) > first + 5)
    }
    #endif
}
