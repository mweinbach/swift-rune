import Foundation
import Testing
@testable import Rune

@Suite("Transaction clipboard writes and callback ordering")
struct ClipboardWriteRequestTests {
    private struct AppState {
        var answers: [String] = []
        var content: ClipboardContent?
    }

    private func runtime(_ clipboard: Clipboard? = nil) -> Runtime<AppState> {
        let runtime = Runtime(state: AppState(), viewport: Vec2(150, 80), pixelScale: 1) { _, _ in col() }
        if let clipboard { runtime.useClipboard(clipboard) }
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func raster() -> Pixels {
        Pixels.fromRGBA(width: 2, height: 1, rgba: [255, 0, 0, 255, 0, 255, 0, 255])
    }

    private static func copied(_ state: inout AppState, _ result: Result<Void, CopyError>, _: inout Tx) {
        switch result {
        case .success: state.answers.append("written")
        case .failure(.superseded): state.answers.append("superseded")
        case .failure(.failed(let reason)): state.answers.append(reason)
        }
    }

    private static func copiedImage(_ state: inout AppState, _ result: Result<Void, CopyImageError>, _: inout Tx) {
        switch result {
        case .success: state.answers.append("image")
        case .failure(.superseded): state.answers.append("superseded-image")
        case .failure(.notReady): state.answers.append("pending")
        case .failure(.decodeFailed(let error)): state.answers.append("decode " + error.description)
        case .failure(.failed(let reason)): state.answers.append(reason)
        case .failure(.tooLarge): state.answers.append("too large")
        }
    }

    @Test func eachFormCommitsOnlyOnceAndLastCopyWinsAcrossMerge() {
        let board = Clipboard.memory(), rt = runtime(board)
        rt.update { _, tx in
            tx.copyRichThen(ClipboardContent("hello", html: "<b>hello</b>"), Self.copied)
        }
        #expect(board.revision() == 1)
        #expect(rt.state.answers.isEmpty)
        _ = rt.frame(at: 0.1)
        #expect(rt.state.answers == ["written"])
        #expect(board.readRich().content.html == "<b>hello</b>")
        rt.update { _, tx in
            tx.copyFormatsThen(ClipboardOffer().text("first"), Self.copied)
            tx.copyImageThen(raster(), Self.copiedImage)
            var next = Tx()
            next.copyRichThen(ClipboardContent("rich", html: "<i>rich</i>"), Self.copied)
            next.copyThen("plain", Self.copied)
            tx.merge(next)
        }
        #expect(board.revision() == 2)
        #expect(board.readRich().content == ClipboardContent("plain"))
        _ = rt.frame(at: 0.2)
        #expect(rt.state.answers == ["written", "superseded", "superseded-image", "superseded", "written"])
        _ = rt.frame(at: 0.3)
        #expect(rt.state.answers.count == 5)
    }

    @Test func imageCopyIsVisibleToImmediateReadsAndRejectsUnresolvedOrFailedImages() throws {
        let board = Clipboard.memory(), rt = runtime(board)
        let pixels = raster()
        rt.update { _, tx in
            tx.copy("replaced")
            tx.copyImageThen(pixels, Self.copiedImage)
            tx.readClipboard { (state: inout AppState, value, _) in state.content = value }
        }
        _ = rt.frame(at: 0.1)
        #expect(rt.state.answers == ["image"])
        #expect(board.revision() == 1)
        let image = try #require(rt.state.content?.image)
        #expect(image.width == 2 && image.height == 1)
        #expect(image.decodeRGBA() == Data([255, 0, 0, 255, 0, 255, 0, 255]))
        #expect(board.readRich().image == image)
        let cached = CachedImage(id: .contentHash(Data([1])), pixels: Pixels())
        rt.update { _, tx in tx.copyImageThen(cached, Self.copiedImage) }
        _ = rt.frame(at: 0.2)
        #expect(rt.state.answers.last == "pending")
        cached.resolve(with: .failure(ImageLoadError("test decode")))
        rt.update { _, tx in tx.copyImageThen(cached, Self.copiedImage) }
        _ = rt.frame(at: 0.3)
        #expect(rt.state.answers.last?.contains("test decode") == true)
        #expect(board.revision() == 1)
        #expect(board.readRich().image == image)
    }

    @Test func failedCopiesReportErrorsAndKeepThePreviousPayload() {
        let board = Clipboard.memory(), rt = runtime(board)
        rt.update { _, tx in tx.copy("last") }
        board.setFailWrites("blocked")
        rt.update { _, tx in tx.copyImageThen(raster(), Self.copiedImage) }
        _ = rt.frame(at: 0.1)
        rt.update { _, tx in tx.copyThen("next", Self.copied) }
        _ = rt.frame(at: 0.2)
        #expect(rt.state.answers == ["blocked", "blocked"])
        #expect(rt.clipboard.text == "last")
        #expect(board.readRich().content.text == "last")
        #expect(board.revision() == 1)
    }

    @Test func erasedCallbacksAndCopiedTransactionsTakeEachReplyOnce() {
        let rt = runtime()
        var transaction = Tx()
        transaction.copyImageThenErased(raster()) { app, result, _ in
            if case .success = result { app.downcast(AppState.self) { $0.answers.append("image") } }
        }
        rt.update { _, tx in tx.merge(transaction) }
        rt.update { _, tx in tx.merge(transaction) }
        _ = rt.frame(at: 0.1)
        #expect(rt.state.answers == ["image"])
        rt.update { _, tx in
            tx.copyThenErased("plain") { app, status, _ in
                if case .success = status { app.downcast(AppState.self) { $0.answers.append("text") } }
            }
            tx.readClipboardErased { app, content, _ in app.downcast(AppState.self) { $0.content = content } }
        }
        _ = rt.frame(at: 0.2)
        #expect(rt.state.answers == ["image", "text"])
        #expect(rt.state.content?.text == "plain")
    }

    @Test func clearSecretAndSupersedeOnlyAffectOurClaims() {
        let board = Clipboard.memory(), rt = runtime(board)
        var held: SecretClipboardHold?
        rt.update { _, tx in
            held = tx.copySecret("pending", clearAfter: .seconds(30))
            tx.copyImage(raster())
        }
        #expect(held?.state == .replaced)
        #expect(board.readRich().image != nil)
        rt.update { _, tx in
            held = tx.copySecret("second", clearAfter: .seconds(30))
            tx.clearSecretClipboard()
        }
        #expect(held?.state == .cleared)
        #expect(board.readRich().image != nil)
        rt.update { _, tx in held = tx.copySecret("third", clearAfter: .seconds(30)) }
        #expect(held?.state == .holding)
        rt.update { _, tx in tx.clearSecretClipboard() }
        #expect(held?.state == .cleared)
        #expect(board.readRich().isEmpty)
        rt.update { _, tx in held = tx.copySecret("fourth", clearAfter: .seconds(30)) }
        board.setText("external")
        rt.update { _, tx in tx.clearSecretClipboard() }
        #expect(held?.state == .replaced)
        #expect(board.readRich().content.text == "external")
    }

    @Test func cancelledPendingSecretAndFailedOfferNeverAcquireAClipboardHold() {
        let board = Clipboard.memory(), rt = runtime(board)
        var pending: SecretClipboardHold?
        board.writeText("existing")
        rt.update { _, tx in
            pending = tx.copySecret("cancel", clearAfter: .seconds(15))
            _ = pending?.clearNow()
        }
        #expect(pending?.state == .cleared)
        #expect(board.readRich().content.text == "existing")
        rt.update { _, tx in
            pending = tx.copySecret("merge", clearAfter: .seconds(15))
            var later = Tx()
            later.clearSecretClipboard()
            tx.merge(later)
        }
        #expect(pending?.state == .cleared)
        #expect(board.readRich().content.text == "existing")
        board.setFailWrites("disallowed")
        rt.update { _, tx in pending = tx.copySecret("failed", clearAfter: .seconds(15)) }
        if case .failed = pending?.state {} else { Issue.record("A failed copy has no hold") }
        #expect(board.readRich().content.text == "existing")
    }
}
