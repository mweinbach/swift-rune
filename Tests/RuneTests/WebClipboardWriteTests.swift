import Foundation
import Testing
@testable import Rune

@Suite("Browser clipboard acknowledgments and deferred encoding")
@MainActor
struct WebClipboardWriteTests {
    private struct State {
        var results: [String] = []
    }

    private func session() -> (Runtime<State>, WebClipboardSession<State>) {
        let spec = AppSpec<State>(title: "Write", size: Vec2(120, 60), state: State()) { _, _ in col() }
        let host = WebAppHost(spec: spec)
        _ = host.runtime.frame(at: 0)
        return (host.runtime, WebClipboardSession(host))
    }

    private func raster() -> Pixels {
        Pixels.fromRGBA(width: 2, height: 1, rgba: [15, 128, 21, 255, 10, 18, 147, 255])
    }

    private static func copied(_ state: inout State, _ result: Result<Void, CopyError>, _: inout Tx) {
        switch result {
        case .success: state.results.append("text")
        case .failure(.superseded): state.results.append("replaced")
        case .failure(.failed(let reason)): state.results.append(reason)
        }
    }

    private static func copiedImage(_ state: inout State, _ result: Result<Void, CopyImageError>, _: inout Tx) {
        switch result {
        case .success: state.results.append("image")
        case .failure(.superseded): state.results.append("superseded")
        case .failure(.notReady): state.results.append("not ready")
        case .failure(.decodeFailed): state.results.append("decode")
        case .failure(.tooLarge): state.results.append("too large")
        case .failure(.failed(let reason)): state.results.append(reason)
        }
    }

    private func take(_ clipboard: WebClipboardSession<State>, _ operation: String) throws -> String {
        let data = try #require(clipboard.takeRequests())
        let requests = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request["operation"] as? String == operation)
        if operation == "writeImage" {
            #expect(request["content"] == nil, "the event turn must not encode or base64 the image")
        }
        return try #require(request["id"] as? String)
    }

    @Test func URLOnlyWriteUsesPlainTextWithoutReplacingExplicitLabels() throws {
        let (rt, clipboard) = session()
        let url = "https://example.org/notes"
        let raw = try #require(ClipboardContent.fromReadForms(.init(url: url, urlTitle: "Notes")))
        #expect(raw.text.isEmpty)
        rt.update { _, tx in tx.copyRichThen(raw, Self.copied) }
        let data = try #require(clipboard.takeRequests())
        let request = try #require((JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first)
        let content = try #require(request["content"] as? [String: Any])
        #expect(content["text"] as? String == url)
        #expect(request["allowPlainTextFallback"] as? Bool == true)
        #expect(WebClipboardContent(ClipboardContent("Read now").withURL(url)).text == "Read now")
    }

    @Test func onlyTheBrowserCanConfirmAWrite() throws {
        let (rt, clipboard) = session()
        rt.update { _, tx in tx.copyThen("request", Self.copied) }
        let id = try take(clipboard, "write")
        _ = rt.frame(at: 0.05)
        #expect(rt.state.results.isEmpty)
        #expect(clipboard.finishWrite(id, ok: false, errorCode: "permission denied"))
        #expect(!clipboard.finishWrite(id, ok: true))
        _ = rt.frame(at: 0.1)
        #expect(rt.state.results == ["permission denied"])
        rt.update { _, tx in tx.copyRichThen(ClipboardContent("yes", html: "<b>yes</b>"), Self.copied) }
        let second = try take(clipboard, "write")
        #expect(clipboard.finishWrite(second, ok: true))
        _ = rt.frame(at: 0.2)
        #expect(rt.state.results == ["permission denied", "text"])
    }

    @Test func canRetryWithoutConsumingSourceOrReply() throws {
        let (rt, clipboard) = session()
        rt.update { _, tx in tx.copyImageThen(raster(), Self.copiedImage) }
        let id = try take(clipboard, "writeImage")
        guard case .raw(let pixels) = clipboard.extractImage(id, request: .raw),
              case .png(let png) = clipboard.extractImage(id, request: .png) else {
            Issue.record("expected raw and fallback encodings for the same pending source")
            return
        }
        #expect(pixels.width == 2 && pixels.height == 1)
        let image = try #require(ClipboardImage.fromPNG(png))
        #expect(image.decodeRGBA() == Data(pixels.toStraightRGBA()))
        #expect(clipboard.extractImage(id, request: .current) != nil)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.results.isEmpty)
        #expect(clipboard.finishWrite(id, ok: true))
        #expect(clipboard.extractImage(id, request: .raw) == nil)
        #expect(!clipboard.finishWrite(id, ok: false, errorCode: "duplicate"))
        _ = rt.frame(at: 0.1)
        #expect(rt.state.results == ["image"])
    }

    @Test func replacingStagedAndInFlightCopiesInvalidatesOnlyOlderTokens() throws {
        let (rt, clipboard) = session()
        rt.update { _, tx in tx.copyThen("old", Self.copied) }
        rt.update { _, tx in tx.copyImageThen(raster(), Self.copiedImage) }
        let id = try take(clipboard, "writeImage")
        #expect(clipboard.extractImage(id, request: .raw) != nil)
        rt.update { _, tx in tx.copyThen("new", Self.copied) }
        let next = try take(clipboard, "write")
        #expect(clipboard.extractImage(id, request: .current) == nil)
        #expect(!clipboard.finishWrite(id, ok: true))
        #expect(clipboard.finishWrite(next, ok: true))
        _ = rt.frame(at: 0.05)
        #expect(rt.state.results == ["replaced", "superseded", "text"])
    }

    @Test func errorsPreserveTheSourceFailureAndSizeLimit() throws {
        let (rt, clipboard) = session()
        let cached = CachedImage(id: .contentHash(Data([1])), pixels: Pixels())
        rt.update { _, tx in tx.copyImageThen(cached, Self.copiedImage) }
        let id = try take(clipboard, "writeImage")
        #expect(clipboard.extractImage(id, request: .raw) == nil)
        #expect(clipboard.finishWrite(id, ok: false, errorCode: "image copy aborted"))
        cached.resolve(with: .failure(ImageLoadError("decode")))
        rt.update { _, tx in tx.copyImageThen(cached, Self.copiedImage) }
        let decoded = try take(clipboard, "writeImage")
        #expect(clipboard.extractImage(decoded, request: .png) == nil)
        #expect(clipboard.finishWrite(decoded, ok: false, errorCode: "image copy aborted"))
        rt.update { _, tx in tx.copyImageThen(raster(), Self.copiedImage) }
        let capped = try take(clipboard, "writeImage")
        #expect(clipboard.finishWrite(capped, ok: false, errorCode: "too_large"))
        _ = rt.frame(at: 0.1)
        #expect(rt.state.results == ["not ready", "decode", "too large"])
    }
}
