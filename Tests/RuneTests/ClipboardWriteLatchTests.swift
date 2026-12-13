// crates/rune-transfer/src/clipboard/write.rs
// crates/rune/src/runtime/frame/latch.rs
import Foundation
import Testing
@testable import Rune

@Suite("Taking complete clipboard writes from a runtime")
struct ClipboardWriteLatchTests {
    private final class EventLog: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        func add(_ event: String) { lock.withLock { events.append(event) } }
        var entries: [String] { lock.withLock { events } }
    }

    private func runtime() -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(120, 60), pixelScale: 1) { _, _ in col() }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func completePayloadSurvivesTheLatchAndTextAccessRemainsSingleUse() throws {
        let rt = runtime()
        let rich = ClipboardContent("chip", html: "<span data-pill=\"id\">chip</span>", rtf: "rtf")
        rt.update { _, tx in tx.copyRich(rich) }
        let request = try #require(rt.takeClipboardWrite())
        #expect(request.content == rich)
        #expect(request.hasOwnPills)
        #expect(request.clipboardOffer == nil)
        #expect(rt.takeClipboardWrite() == nil)
        #expect(rt.takeCopyRequest() == nil)
        let board = Clipboard.memory()
        try board.write(request).get()
        #expect(board.readRich(sanitizeUntrustedHTML: false).content.rtf == "rtf")
        rt.update { _, tx in tx.copyText("old API") }
        #expect(rt.takeCopyRequest() == "old API")
        #expect(rt.takeClipboardWrite() == nil)
        rt.useClipboard(board)
        rt.update { _, tx in tx.copyText("bound") }
        #expect(rt.takeClipboardWrite() == nil)
        #expect(board.readRich().content.text == "bound")
    }

    @Test func customFormatsRetainOwnershipAndFireLossOnlyOnce() throws {
        let rt = runtime()
        let events = EventLog()
        let mime = "application/x-rune-test"
        let offer = ClipboardOffer().mime(mime, Data([1, 4, 7])).text("item").onLost {
            events.add("lost")
        }
        rt.update { _, tx in tx.copyFormats(offer) }
        let request = try #require(rt.takeClipboardWrite())
        #expect(request.clipboardOffer?.resolve(mime) == Data([1, 4, 7]))
        let board = Clipboard.memory()
        try board.write(request).get()
        #expect(events.entries.isEmpty)
        try board.write(ClipboardWrite(ClipboardContent("new"))).get()
        request.fireLost()
        #expect(events.entries == ["lost"])
    }

    @Test func pendingImagesKeepTheirSourceUntilEncodingAndFailuresLeaveTheBoardIntact() throws {
        let rgba: [UInt8] = [12, 34, 56, 255, 0, 255, 0, 255]
        var request = ClipboardWrite.pixels(Pixels.fromRGBA(width: 2, height: 1, rgba: rgba))
        #expect(request.hasPendingImage)
        #expect(request.content.image == nil)
        #expect(request.id() == nil)
        request.setCopyImageId(7)
        #expect(request.copyImageId == 7)
        #expect(request.id() == 7)
        #expect(request.takeCopyImageId() == 7)
        #expect(request.id() == nil)
        #expect(request.takeCopyImageId() == nil)
        try request.encodeImage().get()
        #expect(!request.hasPendingImage)
        #expect(request.content.image?.decodeRGBA() == Data(rgba))
        let board = Clipboard.memory()
        try board.write(request).get()
        let old = board.revision()
        let cached = CachedImage(id: .contentHash(Data([1])), pixels: Pixels())
        let events = EventLog()
        var pending = ClipboardWrite.image(cached)
        pending.attachCopyReply(CopyReply(id: 23, sender: { id, result in
            if case .failure(.notReady) = result { events.add("pending \(id)") }
            return true
        }, wake: { events.add("wake") }))
        #expect(throws: CopyImageError.notReady) { try board.write(pending).get() }
        #expect(throws: CopyImageError.notReady) { try board.write(pending).get() }
        #expect(events.entries == ["pending 23", "wake"])
        #expect(board.revision() == old)
        #expect(board.readRich().content.image?.decodeRGBA() == Data(rgba))
        #expect(throws: CopyImageError.notReady) { try pending.encodeImage().get() }
        #expect(!pending.hasPendingImage)
    }

    @Test func pendingSecretBindsTheOriginalHoldAndNeverAppearsInDebugOutput() throws {
        let rt = runtime()
        var hold = SecretClipboardHold.pending()
        rt.update { _, tx in hold = tx.copySecret("sensitive", clearAfter: .seconds(90)) }
        let request = try #require(rt.takeClipboardWrite())
        #expect(request.isSecret)
        #expect(request.slot === hold.slot)
        #expect(request.content.html == nil && request.content.rtf == nil)
        #expect(!String(reflecting: request).contains("sensitive"))
        #expect(rt.takeClipboardWrite() == nil)
        #expect(rt.takeCopyRequest() == nil)
        #expect(hold.state == .pending)
        let board = Clipboard.memory()
        try board.write(request).get()
        #expect(hold.holds)
        #expect(board.readRich().isConcealed)
        #expect(hold.clearNow())
        #expect(hold.state == .cleared)
        #expect(board.readRich().content.text.isEmpty)
    }

    @Test func anUnwrittenSecretSettlesOnlyAfterTheFinalCopyIsDropped() {
        var owner: ClipboardWrite?
        let hold: SecretClipboardHold
        do {
            let (pending, route) = ClipboardWrite.secret("text", clearAfter: .seconds(60))
            hold = route
            owner = pending
        }
        #expect(owner?.slot === hold.slot)
        #expect(hold.state == .pending)
        owner = nil
        #expect(hold.state == .replaced)
    }
}
