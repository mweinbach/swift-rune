import Foundation
import Testing
@testable import Rune
#if os(Linux)
import CRuneDesktopServices
#endif

@Suite("Linux outbound transfers")
struct LinuxDragTransferTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private func item(_ counter: Counter) -> DragItem {
        DragItem().data("application/x-rune", Data([1]))
            .promiseBytes("foo.txt") { counter.increment(); return Data([2, 3]) }
    }

    @Test func lazyMimeAndXdsRespectPrecedenceWithoutRunningWriters() {
        let counter = Counter()
        let single = item(counter)
        let offers = X11Xdnd.offers(from: single)
        #expect(offers.map(\.mime) == ["application/x-rune", "XdndDirectSave0", "text/uri-list"])
        #expect(offers.last?.lazyPayload != nil)
        #expect(WaylandDragMime.offers(from: single).map(\.mime) == ["application/x-rune", "text/uri-list"])

        let other = single.promiseBytes("bar.txt") { Data() }
        #expect(!X11Xdnd.offers(from: other).contains(where: { $0.mime == X11Xdnd.targetXDS }))
        let both = single.file(path: "/foo").file(path: "/bar")
        let named = X11Xdnd.offers(from: both)
        #expect(named.map(\.mime) == ["application/x-rune", "text/uri-list", "text/plain;charset=utf-8",
                                    "text/plain", "UTF8_STRING"])
        #expect(named.last?.bytes == Array("/foo\n/bar".utf8))
        let custom = WaylandDragMime.offers(from: both.data("text/uri-list", Data([9])))
        #expect(custom[1].bytes == [9])
        #expect(custom[1].lazyPayload == nil)
        #expect(counter.value == 0)
    }

    @Test func waylandPipeReceivesADeferredProducerAndRejectsAfterDrop() throws {
        typealias M = WaylandDragSourceMachine
        let counter = Counter()
        let offers = WaylandDragMime.offers(from: item(counter).file(path: "/existing"))
        var state = M.State.idle
        _ = M.step(state: &state, event: .start(dragId: 7, seat: 1, originSurface: 3, serial: 6, version: 3,
                                 withinApp: false, offers: offers, actionsMask: 1, withIcon: false))
        let effects = M.step(state: &state, event: .send(dragId: 7, mime: "text/uri-list", fdId: 10))
        guard case .writeLazyPipe(7, 10, let payload) = effects.first else {
            Issue.record("A promised offer must reach the pipe writer lazily")
            return
        }
        #expect(counter.value == 0)
        #if !os(WASI)
        let data = try #require(payload.resolve())
        let urls = ClipboardURIList.parseFileURLs(Data(data))
        try #require(urls.count == 2)
        #expect(urls.first?.path == "/existing")
        let saved = try #require(urls.last)
        #expect(saved.lastPathComponent == "foo.txt")
        try #require(saved.deletingLastPathComponent().lastPathComponent.hasPrefix("swift-rune-"))
        defer { try? FileManager.default.removeItem(at: saved.deletingLastPathComponent()) }
        #expect(try Data(contentsOf: saved) == Data([2, 3]))
        #expect(payload.resolve() == data)
        #expect(offers[1].resolve() == data)
        #expect(counter.value == 1)
        #endif
        _ = M.step(state: &state, event: .dropPerformed(dragId: 7))
        let cancel = M.step(state: &state, event: .cancelled(dragId: 7))
        #expect(cancel.contains(.complete(dragId: 7, outcome: .notAccepted)))
        #expect(M.step(state: &state, event: .cancelled(dragId: 7)).isEmpty)
    }

    @Test func invalidXdsDestinationsFallBackToUris() {
        for raw in ["", "/tmp/leaf", "file://other/home/leaf", "file:///tmp/../foo", "file:///tmp/%2e%2E/foo",
                    "https://host/path", "file:///tmp/", "file:///tmp/%2f", "file:///tmp/a?query",
                    "file:///tmp/a#fragment", "file:///tmp/a%00", "file:///tmp/a\nfile:///tmp/b",
                    "file:///tmp/a\u{0}", "file:///tmp/%XZ", "file:///"] {
            #expect(X11Xdnd.parseXdsDestination(Array(raw.utf8)) == nil, "Rejected \(raw.debugDescription)")
        }
        #expect(X11Xdnd.parseXdsDestination(Array(" file://localhost/tmp/a%20b\r\n".utf8))?.path == "/tmp/a b")
        #expect(X11Xdnd.parseXdsDestination([255]) == nil)
    }

    #if os(Linux)
    @MainActor
    @Test func nativeMimeOnlyResolvesWhenRequestedAndKeepsBytesAlive() throws {
        let counter = Counter()
        let offer = item(counter)
        let unclaimed = try #require(LinuxDragSource.makePayload(offer, x11: true))
        #expect(rune_mime_count(unclaimed) == 3)
        rune_mime_free(unclaimed)
        #expect(counter.value == 0)
        let list = try #require(LinuxDragSource.makePayload(offer, x11: false))
        defer { rune_mime_free(list) }
        #expect(rune_mime_count(list) == 2)
        #expect(String(cString: rune_mime_type(list, 1)) == "text/uri-list")
        var length = 0
        _ = rune_mime_bytes(list, 0, &length)
        #expect(counter.value == 0)
        let bytes = try #require(rune_mime_bytes(list, 1, &length))
        let saved = try #require(ClipboardURIList.parseFileURLs(Data(bytes: bytes, count: length)).first)
        try #require(saved.deletingLastPathComponent().lastPathComponent.hasPrefix("swift-rune-"))
        defer { try? FileManager.default.removeItem(at: saved.deletingLastPathComponent()) }
        #expect(try Data(contentsOf: saved) == Data([2, 3]))
        let next = rune_mime_bytes(list, 1, &length)
        #expect(next == bytes)
        #expect(counter.value == 1)
        #expect(LinuxDragSource.outcome(Int32(RUNE_DRAG_ESCAPED)) == .escaped)
        #expect(LinuxDragSource.outcome(Int32(RUNE_DRAG_NOT_ACCEPTED)) == .notAccepted)
        #expect(LinuxDragSource.outcome(0) == .cancelled)
    }

    @Test func directSaveWritesOnceAndDoesNotReplaceExistingFiles() throws {
        let counter = Counter()
        let promise = try #require(item(counter).promises.first)
        let receiver = LinuxDirectSave(promise)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("saved name.txt")
        let uri = Array(file.absoluteString.utf8)
        #expect(receiver.write(Array("file://other/relative".utf8)) == UInt8(ascii: "F"))
        #expect(counter.value == 0)
        #expect(receiver.write(uri) == UInt8(ascii: "S"))
        #expect(try Data(contentsOf: file) == Data([2, 3]))
        try Data([8]).write(to: file)
        #expect(receiver.write(uri) == UInt8(ascii: "F"))
        #expect(try Data(contentsOf: file) == Data([8]))
        #expect(counter.value == 1)
    }
    #endif
}
