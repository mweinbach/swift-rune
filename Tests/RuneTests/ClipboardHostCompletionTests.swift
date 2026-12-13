import Foundation
import Testing
import Rune

@Suite("External clipboard write completion IDs")
struct ClipboardHostCompletionTests {
    private typealias Log = [String]

    private func window() -> Runtime<Log> {
        let rt = Runtime(state: Log(), viewport: Vec2(120, 80), pixelScale: 1) { _, _ in el() }
        _ = rt.frame(at: 0)
        return rt
    }

    private func copy(_ text: String, in rt: Runtime<Log>) {
        rt.update { _, tx in
            tx.copyThen(text) { (log: inout Log, result, _) in
                switch result {
                case .success: log.append(text)
                case .failure(.superseded): log.append(text + " superseded")
                case .failure(.failed(let reason)): log.append(reason)
                }
            }
        }
    }

    @Test func onlyATakenIDCanSettleAndDeliveryWaitsForInputTurn() throws {
        let rt = window()
        #expect(rt.takeClipboardWrite() == nil)
        #expect(!rt.completeCopy(0, .success(())))
        #expect(!rt.completeCopy(999_999, .failure(.failed("missing"))))
        copy("hello host", in: rt)
        #expect(!rt.completeCopy(1, .success(())))
        #expect(!rt.hasPendingInput)
        let request = try #require(rt.takeClipboardWrite())
        #expect(request.content.text == "hello host")
        #expect(!request.isSecret)
        let id = try #require(request.id())
        #expect(id == 1)
        #expect(rt.takeClipboardWrite() == nil)
        _ = rt.frame(at: 0)
        #expect(rt.state.isEmpty)
        #expect(rt.completeCopy(id, result: .success(())))
        #expect(rt.hasPendingInput)
        #expect(!rt.completeCopy(id, .failure(.failed("duplicate"))))
        _ = rt.frame(at: 0)
        #expect(rt.state == ["hello host"])
        #expect(!rt.completeCopy(id, .success(())))
        #expect(!rt.hasPendingInput)
    }

    @Test func supersededPendingWriteAndReorderedInFlightResults() throws {
        let rt = window()
        copy("untaken", in: rt)
        copy("second", in: rt)
        let second = try #require(rt.takeClipboardWrite()?.id())
        #expect(second > 1)
        #expect(!rt.completeCopy(1, .success(())))
        copy("third", in: rt)
        _ = rt.frame(at: 0)
        #expect(rt.state == ["untaken superseded"])
        let third = try #require(rt.takeClipboardWrite()?.id())
        #expect(third > second)
        #expect(rt.completeCopy(third, .failure(.failed("OSC 52 unavailable"))))
        #expect(rt.completeCopy(second, .failure(.superseded)))
        _ = rt.frame(at: 0)
        #expect(rt.state == ["untaken superseded", "OSC 52 unavailable", "second superseded"])
    }

    @Test func callbackCanStageAnotherWrite() throws {
        let rt = window()
        rt.update { _, tx in
            tx.copyThen("outer") { (s: inout Log, result, tx) in
                if case .success = result { s.append("outer") }
                tx.copyThen("inner") { (inner: inout Log, res, _) in
                    if case .success = res { inner.append("inner") }
                }
            }
        }
        let outer = try #require(rt.takeClipboardWrite()?.id())
        #expect(rt.completeCopy(outer, .success(())))
        _ = rt.frame(at: 0)
        #expect(rt.state == ["outer"])
        let inner = try #require(rt.takeClipboardWrite())
        #expect(inner.content.text == "inner")
        let next = try #require(inner.id())
        #expect(next > outer)
        #expect(rt.completeCopy(next, .success(())))
        _ = rt.frame(at: 0)
        #expect(rt.state == ["outer", "inner"])
    }

    @Test func erasedRichFormatAndImageWritesRetainTheirSpecificPayloads() throws {
        let rt = window()
        rt.update { _, tx in
            tx.copyThenErased("erased") { state, status, _ in
                if case .success = status { state.downcast(Log.self) { $0.append("erased") } }
            }
        }
        let erasedID = try #require(rt.takeClipboardWrite()?.id())
        #expect(rt.completeCopy(erasedID, .success(())))
        rt.update { _, tx in
            tx.copyRichThen(ClipboardContent("rich", html: "<b>rich</b>")) { (log: inout Log, result, _) in
                if case .failure(.failed(let reason)) = result { log.append(reason) }
            }
        }
        let rich = try #require(rt.takeClipboardWrite())
        #expect(rich.content.html == "<b>rich</b>")
        let richID = try #require(rich.id())
        #expect(rt.completeCopy(richID, .failure(.failed("rich unsupported"))))
        let mime = "application/x-rune-test"
        rt.update { _, tx in
            tx.copyFormatsThen(ClipboardOffer().mime(mime, Data([1, 4])).text("item")) { (log: inout Log, result, _) in
                if case .success = result { log.append("formats") }
            }
        }
        let formats = try #require(rt.takeClipboardWrite())
        #expect(formats.clipboardOffer?.resolve(mime) == Data([1, 4]))
        let formatsID = try #require(formats.id())
        #expect(rt.completeCopy(formatsID, .success(())))
        let raster = Pixels.fromRGBA(width: 1, height: 1, rgba: [10, 20, 30, 255])
        rt.update { _, tx in
            tx.copyImageThen(raster) { (log: inout Log, result, _) in
                if case .failure(.failed(let reason)) = result { log.append(reason) }
            }
        }
        var image = try #require(rt.takeClipboardWrite())
        #expect(image.hasPendingImage)
        try image.encodeImage().get()
        #expect(image.content.image?.decodeRGBA() == Data([10, 20, 30, 255]))
        let imageID = try #require(image.id())
        #expect(rt.completeCopy(imageID, .failure(.failed("images unsupported"))))
        _ = rt.frame(at: 0)
        #expect(rt.state == ["erased", "rich unsupported", "formats", "images unsupported"])
    }

    @Test func fireAndForgetCopiesAndLegacyTextTake() throws {
        let rt = window()
        rt.update { _, tx in tx.copy("plain") }
        let plain = try #require(rt.takeClipboardWrite())
        #expect(plain.id() == nil && plain.content.text == "plain")
        rt.update { _, tx in tx.copyRich(ClipboardContent("rich", html: "<b>rich</b>")) }
        let rich = try #require(rt.takeClipboardWrite())
        #expect(rich.id() == nil && rich.content.html == "<b>rich</b>")
        rt.update { _, tx in _ = tx.copySecret("hidden", clearAfter: .seconds(5)) }
        let secret = try #require(rt.takeClipboardWrite())
        #expect(secret.id() == nil && secret.isSecret)
        rt.update { _, tx in tx.copyFormats(ClipboardOffer().text("offer")) }
        let offer = try #require(rt.takeClipboardWrite())
        #expect(offer.id() == nil && offer.content.text == "offer")
        copy("legacy", in: rt)
        #expect(rt.takeCopyRequest() == "legacy")
        #expect(rt.takeClipboardWrite() == nil)
        _ = rt.frame(at: 0)
        #expect(rt.state == ["legacy"])
    }
}
