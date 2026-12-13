import Foundation
import Testing
@testable import Rune

@Suite("Drag-out promises and Escape")
struct DragPromiseTests {
    @Test func safeLeafAndHints() {
        #expect(PromisedFile.sanitize("../../report.pdf") == "report.pdf")
        #expect(PromisedFile.sanitize("..\\..\\COM2.txt") == "_COM2.txt")
        #expect(PromisedFile.sanitize("... ") == "file")
        #expect(PromisedFile.sanitize("\u{202E}file:bad\0.txt") == "file_bad.txt")
        let name = PromisedFile.sanitize(String(repeating: "😃", count: 255) + ".pdf")
        #expect(name.utf8.count <= 255)
        #expect(name.hasSuffix(".pdf"))
        // The native transfer contract accepts printable atom names such
        // as X11's UTF8_STRING in addition to type/subtype identifiers.
        let original = PromisedFile.bytes("test.txt") { Data() }.mime("text/plain")
        #expect(original.mime("UTF8_STRING").mimeType == "UTF8_STRING")
        for bad in ["", " text/plain", "text/plain ", "text/\0plain", "text/plain\n",
                    "têxt/plain", String(repeating: "a", count: 256)] {
            #expect(original.mime(bad).mimeType == "text/plain")
            #expect(PromisedFile.bytes("test.txt") { Data() }.mime(bad).mimeType == nil)
        }
        let file = original.mime("invalid\n").sizeHint(5)
        #expect(file.mimeType == "text/plain")
        #expect(file.size == 5)
        let item = DragItem().promisedFile(file)
        #expect(!item.isEmpty)
        #expect(item.promises == [file])
        #expect(item != DragItem().promiseBytes("test.txt") { Data() })
    }

    @Test func escapeCancelsEvenIfTheOSReportsCopy() throws {
        var filter = MacOSDragEscapeFilter()
        let state = MacOSDragSessionState()
        filter.monitor(state, timestamp: 1)
        #expect(state.finish(.copied) == .cancelled)
        #expect(state.finish(.copied) == nil)
        #expect(filter.consume(nil, pressed: true, repeating: false, timestamp: 1) == true)
        #expect(filter.consume(nil, pressed: true, repeating: true, timestamp: 2) == true)
        #expect(filter.consume(nil, pressed: false, repeating: false, timestamp: 3) == true)
        #expect(filter.consume(nil, pressed: true, repeating: false, timestamp: 4) == false)
        let file = PromisedFile("never") { _ in Issue.record("A cancelled writer ran") }
        #expect(throws: CocoaError.self) {
            try state.fulfill(file, to: FileManager.default.temporaryDirectory.appendingPathComponent("never"))
        }
    }

    @Test func aNewPressDoesNotBelongToAnOldDrag() {
        var filter = MacOSDragEscapeFilter()
        let state = MacOSDragSessionState()
        #expect(filter.consume(state, pressed: true, repeating: false, timestamp: 1) == true)
        #expect(state.isCancelled)
        #expect(filter.consume(state, pressed: true, repeating: false, timestamp: 2) == false)
        #expect(filter.consume(state, pressed: false, repeating: false, timestamp: 3) == false)
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test func successfulDropAllowsLateWritesAndCopiesOnlyRunTheWriterOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("first.txt")
        let second = dir.appendingPathComponent("second.txt")
        let state = MacOSDragSessionState()
        let file = PromisedFile("hello.txt") { target in
            #expect(target == first)
            try Data("hello".utf8).write(to: target, options: .withoutOverwriting)
        }
        #expect(state.finish(.copied) == .copied)
        state.escape()
        #expect(!state.isCancelled)
        try state.fulfill(file, to: first)
        try file.fulfill(to: first)
        try file.fulfill(to: second)
        #expect(try Data(contentsOf: second) == Data("hello".utf8))
    }

    @Test func writerFailureIsCached() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = PromisedFile("fail") { _ in throw CocoaError(.fileWriteNoPermission) }
        for _ in 0..<2 {
            #expect(throws: CocoaError.self) { try file.fulfill(to: missing) }
        }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }
    #endif
}
