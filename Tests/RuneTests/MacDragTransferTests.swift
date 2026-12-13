import Foundation
import Testing
@testable import Rune
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

@Suite("AppKit drag transfer, preflight and staging")
struct MacDragTransferTests {
    private typealias Board = MacDragPasteboard

    @Test func convertedHandoffPreservesTheGrabOffsetAndReportsOnlyTheOriginalCapture() throws {
        final class Images: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [DragImage] = []
            func receive(_ image: DragImage) { lock.withLock { storage.append(image) } }
            var seen: [DragImage] { lock.withLock { storage } }
        }
        let images = Images()
        let raw = DragImage(width: 1, height: 1, rgba: Data([40, 70, 20, 80])).size(5, 8).at(Vec2(20, 30))
        let rect = MotionRect.fromXYWH(20, 30, 24, 18)
        let moved = MotionRect.fromXYWH(80, 60, 24, 18)
        var start = DragOutStart(item: DragItem().onImage { images.receive($0) }, rect: rect,
                                 bounds: moved, press: Vec2(83, 65))
        let prepared = try #require(start.preparePicture(raw))
        #expect(prepared.placement == .element)
        #expect(prepared.frame(bounds: moved, press: start.press, natural: Vec2(1, 1)) == .fromXYWH(80, 60, 5, 8))
        #expect(images.seen == [raw])
        #expect(start.preparePicture(nil) == nil)
        #expect(images.seen == [raw])
        start.item = start.item.image(raw)
        #expect(start.preparePicture(nil) == raw)
        #expect(images.seen == [raw, raw])
    }

    @Test func clippingAndSubpixelBoundsKeepTheirCaptureOrigins() {
        let rect = MotionRect.fromXYWH(20, 30, 24, 18)
        let shifted = MotionRect.fromXYWH(13, 4, 31, 44)
        let near = MotionRect.fromXYWH(19.5, 29.5, 24, 18)
        let capture = DragImage(width: 1, height: 1, rgba: Data([1, 2, 3, 4])).at(Vec2(20, 30))
        var aligned = capture
        aligned.alignSnapshotToBounds(rect: rect, bounds: shifted, press: Vec2(44, 48))
        #expect(aligned == capture)
        aligned.alignSnapshotToBounds(rect: rect, bounds: near, press: Vec2(44, 49))
        #expect(aligned == capture)
        aligned.alignSnapshotToBounds(rect: rect, bounds: shifted, press: Vec2(44, 49))
        #expect(aligned.placement == .element)
    }

    @Test func customPNGAndTextOnlyOverrideTheFirstWriter() {
        let first = URL(fileURLWithPath: "/tmp/one file.png")
        let second = URL(fileURLWithPath: "/tmp/two.png")
        let item = DragItem().file(first).file(second).png(Data([1, 2, 3]))
            .data("image/png", Data([5, 6, 7])).data("text/plain", Data([65]))
        let items = Board.items(item) { $0 == "image/png" ? Board.png : Board.string }
        #expect(items.count == 2)
        #expect(items[0].values[Board.png] == .bytes(Data([5, 6, 7])))
        #expect(items[0].values[Board.file] == .text(first.absoluteString))
        #expect(items[0].values[Board.url] == .text(first.absoluteString))
        #expect(items[0].values[Board.string] == .bytes(Data([65])))
        #expect(items[0].order.filter { $0 == Board.png }.count == 1)
        #expect(items[1].values[Board.png] == nil)
        #expect(items[1].values[Board.string] == .text(second.path))
    }

    @Test func fileRepresentationDoesNotSuppressCustomOrExplicitText() {
        let item = DragItem().file(path: "/tmp/file").file(path: "/tmp/next").text("plain")
            .data("application/x-rune", Data([1]))
        let items = Board.items(item) { _ in "dyn.example" }
        #expect(items.count == 2)
        #expect(items.first?.values[Board.string] == .text("plain"))
        #expect(items.first?.values["dyn.example"] == .bytes(Data([1])))
        #expect(items.last?.values[Board.string] == nil)
        #expect(Board.items(DragItem().data("text/html", Data([65])), mapMIME: { _ in nil }).isEmpty)
        #expect(Board.joinedText(["first", nil, "", "second"]) == "first\nsecond")
        #expect(Board.joinedText([nil, "", nil]) == nil)
    }

    @Test func staleSessionLetsTheNextEscapeThroughAndAnAcceptedEndKeepsPromisesAvailable() {
        var filter = MacOSDragEscapeFilter()
        let stale = MacOSDragSessionState()
        let retireHeld = filter.retireIfStale(stale, primaryDown: true)
        #expect(!retireHeld)
        let retireStale = filter.retireIfStale(stale, primaryDown: false)
        #expect(retireStale)
        #expect(stale.finish(.cancelled) == .cancelled)
        let staleEscape = filter.consume(stale, pressed: true, repeating: false, timestamp: 1.5)
        #expect(!staleEscape)
        let retireAgain = filter.retireIfStale(stale, primaryDown: false)
        #expect(!retireAgain)
        let accepted = MacOSDragSessionState()
        #expect(accepted.finish(.copied) == .copied)
        #expect(!accepted.isCancelled)
        #expect(accepted.finish(.cancelled) == nil)
        let rejected = MacOSDragSessionState()
        #expect(rejected.finish(.notAccepted) == .notAccepted)
        #expect(rejected.isCancelled)
    }

    @Test func monitoredCancelIsConsumedExactlyOnceIncludingItsRelease() {
        var filter = MacOSDragEscapeFilter()
        let live = MacOSDragSessionState()
        filter.monitor(live, timestamp: 1.5)
        let press = filter.consume(live, pressed: true, repeating: false, timestamp: 1.5)
        #expect(press)
        let repeatPress = filter.consume(live, pressed: true, repeating: true, timestamp: 1.51)
        #expect(repeatPress)
        let releaseStale = filter.retireIfStale(live, primaryDown: false)
        #expect(releaseStale)
        #expect(live.finish(.moved) == .cancelled)
        let release = filter.consume(nil, pressed: false, repeating: false, timestamp: 1.55)
        #expect(release)
        let nextPress = filter.consume(nil, pressed: true, repeating: false, timestamp: 2.0)
        #expect(!nextPress)
        let next = MacOSDragSessionState()
        filter.monitor(next, timestamp: 0)
        let freshSession = filter.consume(next, pressed: true, repeating: false, timestamp: 0)
        #expect(!freshSession)
    }

    #if !os(WASI)
    @Test func mixedStagingPreservesFileOrderAndAvoidsOverwritingEarlierFiles() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = URL(fileURLWithPath: "/tmp/existing.pdf")
        let received: [MacDropEntry] = [
            .image(uti: "public.png", stem: "Image", data: Data([1])),
            .file(file),
            .image(uti: "public.png", stem: "Image", data: Data([2])),
            .image(uti: "unknown", stem: "reject", data: Data([3]))
        ]
        var requested = 0
        let landed = MacDropEntry.materialize(received) { requested += 1; return base }
        #expect(requested == 1)
        #expect(landed.map(\.lastPathComponent) == ["Image.png", "existing.pdf", "Image 2.png"])
        #expect(try Data(contentsOf: landed[0]) == Data([1]))
        #expect(try Data(contentsOf: landed[2]) == Data([2]))
        #expect(MacDropEntry.materialize(received) { nil } == [file])
        #expect(MacDropEntry.materialize([.file(file)]) { Issue.record("Unnecessary temp directory"); return nil } == [file])
        #expect(DropTempNaming.urlStem(fromURLString: "https://example.org/one/photo.jpg?data=1") == "photo")
        #expect(DropTempNaming.urlStem(fromURLString: "https://example.org/a%5Cb.jpg") == nil)
        #expect(DropTempNaming.urlStem(fromURLString: "https://example.org/" + String(repeating: "a", count: 82) + ".png") == nil)
    }
    #endif

    #if os(macOS)
    @Test @MainActor func nativeCustomMIMEAndFilePromisesRoundTripOnPrivateBoard() throws {
        let item = DragItem().file(path: "/tmp/first.png").file(path: "/tmp/following.png").text("caption")
            .png(Data([0])).data("image/png", Data([1])).data("application/x-rune-test", Data([4]))
            .promiseBytes("deferred.txt") { Data("written".utf8) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writers = MacOSDragOutCoordinator.pasteboardItems(item)
        #expect(writers.count == 2)
        #expect(board.writeObjects(writers))
        let type = try #require(MacOSDragOutCoordinator.pasteboardType(forMime: "application/x-rune-test"))
        let first = try #require(board.pasteboardItems?.first)
        #expect(first.data(forType: .png) == Data([1]))
        #expect(first.data(forType: type) == Data([4]))
        #expect(first.string(forType: .fileURL)?.hasSuffix("/first.png") == true)
        #expect(MacOSDropReader.hasText(board))
        #expect(MacOSDropReader.text(board) == "caption")
        #expect(MacOSDragOutCoordinator.type(for: PromisedFile.bytes("x") { Data() }) == .data)
        #expect(MacOSDragOutCoordinator.type(for: PromisedFile.bytes("x.pdf") { Data() }) == .pdf)
        #expect(MacOSDragOutCoordinator.type(for: PromisedFile.bytes("x.pdf") { Data() }.mime("image/png")) == .png)
        let start = DragOutStart(item: item, bounds: .fromXYWH(0, 0, 80, 80), press: .init(20, 20))
        let all = MacOSDragOutCoordinator().buildDraggingItems(start: start, picture: nil, state: MacOSDragSessionState())
        #expect(all.count == 3)
        #expect(all.last?.item is NSFilePromiseProvider)
    }
    #endif
}
