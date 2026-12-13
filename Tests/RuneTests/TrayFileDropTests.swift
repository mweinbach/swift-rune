import Foundation
import Testing
@testable import Rune

@Suite("Local tray file drops")
struct TrayFileDropTests {
    @Test func acceptOnlyLocalAbsoluteFileURLsAndDeduplicateInOrder() {
        let files = TrayFileDrop.files([
            "file:///tmp/A/", "file://localhost/tmp/A", "FILE://LOCALHOST/tmp/%41",
            "file:///tmp/caf%C3%A9", "file:///tmp/q%3F%23ignored?query#fragment", "file:///",
        ])
        #expect(files.map(\.path) == ["/tmp/A", "/tmp/café", "/tmp/q?#ignored", "/"])
        #expect(TrayEvent.filesDropped(files) != .menu("files"))
    }
    @Test func rejectInvalidUTF8MalformedEscapesRemoteHostsAndReferences() {
        for raw in ["", "/tmp/a", "http://localhost/a", "file://", "file://localhost", "file:/tmp/a",
                    "file://remote/tmp/a", "file://127.0.0.1/a", "file://user@localhost/a",
                    "file://localhost:80/a", "file:///tmp/%2", "file:///tmp/%XX", "file:///tmp/%00",
                    "file:///tmp/%FF", "file:///tmp/raw\0nul", "file:///tmp/cr\r", "file:///tmp/name\n",
                    "file:///.file/id=6571367.1234567"] {
            #expect(TrayFileDrop.localPath(raw) == nil)
        }
    }
    @Test func preferCopyThenGenericAndRefuseMoveOnly() {
        #expect(TrayFileDrop.operation(mask: 5) == 1)
        #expect(TrayFileDrop.operation(mask: 4 | 16) == 4)
        #expect(TrayFileDrop.operation(mask: 16) == 0)
    }
}

#if os(macOS)
import AppKit

@MainActor @Test func trayPasteboardReadsOnlyLocalFiles() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let items = ["file:///tmp/A", "file://server/B", "file://localhost/tmp/A", "file:///tmp/c%20d"].map { url in
        let item = NSPasteboardItem()
        item.setString(url, forType: .fileURL)
        return item
    }
    #expect(board.writeObjects(items))
    #expect(TrayDropView.read(board).map(\.path) == ["/tmp/A", "/tmp/c d"])
}
#endif
