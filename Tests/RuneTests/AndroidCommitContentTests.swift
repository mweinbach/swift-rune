import Foundation
import Testing
@testable import Rune

@MainActor @Suite("Android keyboard image commits")
struct AndroidCommitContentTests {
    private struct Editor {
        var draft = TextEdit("draft")
        var second = TextEdit("other")
        var accepts = true
        var delivered: [ClipboardContent] = []
        var root: [ClipboardContent] = []
        var protected = false
    }

    private var gif: Data { Data("GIF89a".utf8) + Data([4, 0, 3, 0, 0, 0, 0]) }
    private var png: Data {
        Data([137,80,78,71,13,10,26,10, 0,0,0,13, 73,72,68,82, 0,0,0,2, 0,0,0,3, 8,6,0,0,0])
    }

    @Test func validatesMIMEContainerAndLinkIndependently() throws {
        let jpeg = Data([255, 216, 255, 192, 0, 11, 8, 0, 3, 0, 4, 1, 1, 17, 0])
        let webp = Data([82,73,70,70,22,0,0,0,87,69,66,80,86,80,56,32,10,0,0,0,0,0,0,157,1,42,4,0,3,0])
        for (mime, bytes) in [("image/png", png), (" image/JpG ; x=1", jpeg),
                            ("image/gif", gif), ("IMAGE/WEBP", webp)] {
            let payload = try #require(AndroidCommitContent.buildClipboardContent(
                mime, bytes: bytes, linkURI: " https://example.org/photo "))
            let canonical = try #require(AndroidCommitContent.canonicalMIME(mime))
            #expect(payload.offeredTypes == [canonical])
            #expect(payload.customType(canonical) == bytes)
            #expect(payload.text.isEmpty && !payload.hasPlain)
            #expect(payload.url == "https://example.org/photo")
            #expect((payload.image != nil) == (canonical == "image/png"))
        }
        for mime in ["image/*", "text/plain", "image/bmp", "image/svg+xml", "video/mp4", ""] {
            #expect(AndroidCommitContent.canonicalMIME(mime) == nil)
        }
        #expect(AndroidCommitContent.buildClipboardContent("image/png", bytes: gif) == nil)
        #expect(AndroidCommitContent.buildClipboardContent("image/jpeg", bytes: Data([255,216])) == nil)
        #expect(AndroidCommitContent.buildClipboardContent("image/gif", bytes: Data()) == nil)
        let huge = Data(count: AndroidCommitContent.maxContentBytes + 1)
        #expect(AndroidCommitContent.buildClipboardContent("image/webp", bytes: huge) == nil)
        let untrusted = try #require(AndroidCommitContent.buildClipboardContent("image/png", bytes: png,
                                                                             linkURI: "javascript:bad"))
        #expect(untrusted.url == nil && untrusted.text.isEmpty)
        let prefix = Data("https://example.com/🖼".utf8)
        let packed = try #require(AndroidCommitContent.unpack(2 << 16 | Int32(prefix.count), prefix + gif))
        #expect(packed.0 == "image/gif")
        #expect(packed.1 == gif)
        #expect(packed.2 == "https://example.com/🖼")
        #expect(AndroidCommitContent.unpack(-1, gif) == nil)
        #expect(AndroidCommitContent.unpack(4 << 16, gif) == nil)
        #expect(AndroidCommitContent.unpack(Int32(gif.count), gif) == nil)
    }

    private func editor() -> Runtime<Editor> {
        let rt = Runtime(state: Editor(), viewport: Vec2(320, 260), pixelScale: 1) { state, _ in
            col().sizeFull()
                .child(el().size(260, 44).secure(state.protected)
                    .child(textInput(key: "chat", \Editor.draft).size(200, 40)
                        .onInputPaste { state, payload, _ in
                            state.delivered.append(payload)
                            return state.accepts
                        }))
                .child(textInput(key: "plain", \Editor.second).size(200, 40))
                .child(textInput(key: "password", \Editor.second).secure().size(200, 40)
                    .onInputPaste { state, payload, _ in
                        state.delivered.append(payload)
                        return true
                    })
                .onPasteContent { state, payload, _ in state.root.append(payload) }
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.focus("chat") }
        _ = rt.frame(at: 0.02)
        return rt
    }

    @Test func declaresCapabilitiesOnlyForWritableConsentingFields() throws {
        let secure = try #require(AndroidEditor.config(mode: .text, singleLine: true, secure: true,
                                                        acceptsContent: true))
        #expect(!secure.acceptsContent)
        let rt = editor()
        #expect(AndroidEditor.activeConfig(for: rt)?.acceptsContent == true)
        #expect(AndroidNativeField.sample(rt).acceptsContent)
        #expect(AndroidCommitContent.dispatch(to: rt, mime: "image/png", bytes: png))
        #expect(rt.state.delivered.first?.image?.width == 2)
        rt.update(at: 0.03) { state, _ in state.accepts = false }
        #expect(!AndroidCommitContent.dispatch(to: rt, mime: "image/gif", bytes: gif))
        #expect(rt.state.delivered.count == 2)
        #expect(rt.state.draft.text == "draft")
        for (i, key) in ["plain", "password"].enumerated() {
            rt.update(at: 0.1 + Double(i)) { _, tx in tx.focus(key) }
            _ = rt.frame(at: 0.2 + Double(i))
            #expect(AndroidEditor.activeConfig(for: rt)?.acceptsContent == false)
            #expect(!AndroidCommitContent.dispatch(to: rt, mime: "image/png", bytes: png))
        }
        #expect(rt.state.delivered.count == 2)
        #expect(rt.state.root.isEmpty)
    }

    @Test func staleTargetOrNewlySecureFieldsRejectQueuedBytes() throws {
        let content = try #require(AndroidCommitContent.buildClipboardContent("image/gif", bytes: gif))
        for key in ["plain", "password"] {
            let rt = editor()
            let target = try #require(rt.pasteTarget)
            rt.update(at: 0.03) { _, tx in tx.focus(key) }
            _ = rt.frame(at: 0.04)
            rt.commitContentPaste(target: target, content)
            _ = rt.frame(at: 0.05)
            #expect(!rt.takePasteAccepted())
            #expect(rt.state.delivered.isEmpty && rt.state.root.isEmpty)
        }
        let rt = editor()
        rt.commitContentPaste(target: rt.pasteTarget, content)
        rt.update(at: 0.03) { state, _ in state.draft.isSecure = true }
        _ = rt.frame(at: 0.04)
        #expect(!rt.takePasteAccepted())
        #expect(rt.state.delivered.isEmpty && rt.state.root.isEmpty)

        let protected = editor()
        protected.update(at: 0.03) { state, _ in state.protected = true }
        _ = protected.frame(at: 0.04)
        #expect(!AndroidCommitContent.dispatch(to: protected, mime: "image/png", bytes: png))
        #expect(protected.state.delivered.isEmpty && protected.state.root.isEmpty)
    }

    @Test func appOwnedIMEUsesOnlyTheRichRootHook() {
        let rt = Runtime(state: [ClipboardContent](), viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
            el().sizeFull().onPasteContent { state, content, _ in state.append(content) }
                .child(el().size(1, 24).imeCursor())
        }
        _ = rt.frame(at: 0)
        #expect(AndroidEditor.activeConfig(for: rt)?.acceptsContent == true)
        #expect(AndroidCommitContent.dispatch(to: rt, mime: "image/gif", bytes: gif))
        #expect(rt.state.first?.customType("image/gif") == gif)
        let plain = Runtime(state: [String](), viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
            el().sizeFull().onPaste { state, text, _ in state.append(text) }.child(el().size(1, 24).imeCursor())
        }
        _ = plain.frame(at: 0)
        #expect(AndroidEditor.activeConfig(for: plain)?.acceptsContent == false)
        #expect(!AndroidCommitContent.dispatch(to: plain, mime: "image/gif", bytes: gif))
        #expect(plain.state.isEmpty)
    }
}
