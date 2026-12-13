import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Clipboard and drag representations")
struct TransferContentTests {
    @Test func textAliasesAndCharsetParametersShareOneOrder() {
        let quoted = "text/plain;charset=\"UTF-8\""
        let flowed = "text/plain; format=flowed"
        #expect(ClipboardMIME.charset("text/plain; format=flowed; charset = \"UTF-8\"") == "UTF-8")
        #expect(ClipboardMIME.mediaType("\t Text/Plain ; charset=utf-8 ") == "Text/Plain")
        #expect(ClipboardMIME.isPlainText(flowed))
        #expect(!ClipboardMIME.isPlainText("text/plain;charset=utf-16;charset=utf-8"))
        #expect(!ClipboardMIME.isPlainText("text/plain;charset=latin1"))
        #expect(ClipboardMIME.match(["STRING", "UTF8_STRING", quoted], "STRING") == "STRING")
        #expect(ClipboardMIME.match(["STRING", "UTF8_STRING", quoted], "text/plain") == quoted)
        #expect(ClipboardMIME.match([flowed], ClipboardMIME.textUTF8) == flowed)
        #expect(ClipboardMIME.match(["text/plain;charset=utf-16"], ClipboardMIME.textUTF8) == nil)
        for alias in ClipboardMIME.textAliases + [quoted] {
            #expect(ClipboardMIME.isPlainText(alias.lowercased()))
            let offer = ClipboardOffer().mime(alias, Data("hello".utf8))
            #expect(offer.resolveText() == "hello")
            #expect(offer.toContent().customType(alias) == nil)
        }
        let foreign = "text/plain;charset=iso-8859-1"
        let offer = ClipboardOffer().mime(foreign, Data([0xE9]))
        #expect(offer.resolveText() == nil)
        #expect(offer.toContent().customType(foreign) == Data([0xE9]))
    }

    @Test func allNativeClientsUseTheSameLocalURIList() {
        let paths = ["/tmp/a:b + #1?.txt", "/tmp/100%_done", "/tmp/café.txt"]
        let data = ClipboardURIList.encode(paths + ["", "relative.txt", "/tmp/null\0x"])
        let expected = "file:///tmp/a:b%20%2B%20%231%3F.txt\r\nfile:///tmp/100%25_done\r\nfile:///tmp/caf%C3%A9.txt\r\n"
        #expect(String(decoding: data, as: UTF8.self) == expected)
        #expect(ClipboardURIList.parse(data) == paths)
        #expect(Array(data) == WaylandDragMime.encodeUriList(paths))
        #expect(WaylandUriList.parse(Array(data)) == paths)
        #expect(ClipboardMIME.uriList(from: paths.map { URL(fileURLWithPath: $0) }) == data)
        let mixed = Data(("  # comment\r\n\nfile://remote/path\nfile:///tmp/%xx\nfile:///bad%\n"
            + " file://LOCALHOST/tmp/a%20b?query#fragment  \nFILE:///tmp/c%3F#ignored\n"
            + "https://example.org/file\nfile:///tmp/%00n\nfile:///last\0\0").utf8)
        #expect(ClipboardMIME.parseURIList(mixed).map(\.path) == ["/tmp/a b", "/tmp/c?", "/last"])
        #expect(IncomingFilesInbox.fileURL(fromURI: "file:///tmp/%xx") == nil)
        #expect(IncomingFilesInbox.fileURL(fromURI: "FiLe://LoCaLhOsT/tmp/z?x")?.path == "/tmp/z")
        #if os(Windows)
        #expect(ClipboardURIList.parse(ClipboardURIList.encode(["C:\\work\\a b", "\\\\server\\share"])) == ["C:/work/a b"])
        #else
        let raw = Array("/tmp/".utf8) + [255, 0x78]
        let encoded = ClipboardURIList.encode(rawPaths: [raw])
        #expect(ClipboardURIList.parseBytes(encoded) == [raw])
        #expect(ClipboardURIList.encode(files: ClipboardURIList.parseFileURLs(encoded)) == encoded)
        #endif
    }

    @Test func rejectedFormsRetainMetadataWithoutDeliveringAnEmptyPaste() throws {
        #expect(ClipboardContent.fromReadForms(.init()) == nil)
        let types = ["image/png", "text/html", "text/rtf"]
        let forms = ClipboardReadForms(html: "", rtf: String(repeating: "x", count: 4 * 1024 * 1024 + 1),
                                       png: Data([1, 2]), offeredTypes: types)
        let rejected = try #require(ClipboardContent.fromReadForms(forms))
        #expect(rejected.offeredTypes == types)
        #expect(rejected.isEmpty && !rejected.hasPlain)
        #expect(rejected.textForms() == nil)
        #expect(RichClipboardPayload(content: rejected).answer(.text) == nil)
        #expect(RichClipboardPayload(content: rejected).answer(.rich) == nil)
        let empty = try #require(ClipboardContent.fromReadForms(.init(text: "", offeredTypes: ["text/plain"])))
        #expect(empty.hasPlain && empty.isEmpty)
        #expect(empty.textForms() != nil)
        let missing = ClipboardOffer().mimeLazy("application/x-failed") { nil }.toContent()
        #expect(missing.isEmpty && !missing.hasPlain)
        #expect(missing.offeredTypes == ["application/x-failed"])
    }

    @Test func onlyAdvertisedFormsAreQueriedAndLegacyOwnersProbeText() {
        var reads: [String] = []
        let aliases = ["UTF8_STRING", "application/x-extra", "image/png"]
        let rich = ClipboardContent.assembleOfferedContent(aliases, all: false) { _, target in
            reads.append(target)
            return Data("hello".utf8)
        }
        #expect(reads == ["UTF8_STRING"])
        #expect(rich?.text == "hello" && rich?.offeredTypes == [])
        reads.removeAll()
        let legacy = ClipboardContent.assembleOfferedContent([], all: true) { _, target in
            reads.append(target)
            return target == "text/plain" ? Data("plain".utf8) : nil
        }
        #expect(reads == ["UTF8_STRING", ClipboardMIME.textUTF8, "text/plain"])
        #expect(legacy?.text == "plain")
        let undecodable = ClipboardContent.assembleOfferedContent(aliases, all: true) { _, _ in Data([255]) }
        #expect(undecodable?.offeredTypes == aliases)
        #expect(undecodable?.hasPlain == false)
    }

    @Test func plainCopiesStayCompactAndRichCopiesDetachOnMutation() {
        #expect(MemoryLayout<ClipboardContent>.size <= 32)
        let original = ClipboardContent("message").withHTML("<b>hello</b>")
            .withRTF("rtf").withType("custom/x", Data([42]))
            .withFiles([URL(fileURLWithPath: "/tmp/a")])
            .withOfferedTypes(["text/html", "custom/x"])
        var copy = original.withType("custom/x", Data([9]))
        copy.html = "changed"
        copy.files.removeAll()
        copy.hasOwnPills = true
        #expect(original.customType("custom/x") == Data([42]))
        #expect(original.html == "<b>hello</b>")
        #expect(original.files.count == 1)
        #expect(!original.hasOwnPills)
        #expect(copy.customType("custom/x") == Data([9]))
        #expect(copy.textForms()?.customTypes.isEmpty == true)
        #expect(copy.textForms()?.hasOwnPills == true)
        #expect(copy.textForms()?.offeredTypes == original.offeredTypes)
        #expect(!String(reflecting: original).contains("message"))
    }

    @Test func allUntrustedHTMLReadsUseTheSameBoundedSanitizer() {
        let board = Clipboard.memory()
        let html = #"<style>p{color:red}</style><a href="jav&#x61;script:alert(1)" onclick="x()">kept</a><svg><script>x</script></svg>"#
        board.setContent(ClipboardContent("kept", html: html))
        #expect(board.readRich().content.html == "<style>p{color:red}</style><a>kept</a>")
        #expect(board.readRich(sanitizeUntrustedHTML: false).content.html == html)
    }

    @Test func claimedFilesStayAliveUntilTheLastClipboardCopyDrops() throws {
        let registry = WebFileRegistry()
        registry.register(id: 3, name: "private.txt", size: 3) { _ in Data([1, 2, 3]) }
        let descriptor = WebFileDescriptor(id: 3, name: "private.txt", type: "text/plain", size: 3)
        var content = ClipboardContent().withWebFiles(WebFile.fromEvent([descriptor], registry: registry, requireClaim: true))
        var copy = content
        #expect(content.webFiles.count == 1 && !content.hasPlain && content.isRich)
        #expect(content.textForms() == nil)
        #expect(!String(reflecting: content.webFiles).contains("private.txt"))
        #expect(content.webFiles.first?.readBytes(max: 2) == nil)
        content = ClipboardContent()
        #expect(copy.webFiles.first?.readBytes(max: 3) == Data([1, 2, 3]))
        copy = ClipboardContent()
        #expect(registry.read(id: 3, maxBytes: 3) == nil)
    }

    @Test @MainActor func webPasteDeliversFileHandlesToTheNormalRichPasteHook() {
        struct State { var files: [WebFile] = [] }
        let spec = AppSpec<State>(title: "paste", size: Vec2(50, 30), state: State()) { _, _ in
            el().onPasteContent { state, content, _ in state.files = content.webFiles }
        }
        let host = WebAppHost(spec: spec)
        _ = host.runtime.frame(at: 0)
        let clipboard = WebClipboardSession(host)
        let descriptor = WebFileDescriptor(id: 307, name: "paste.png", type: "image/png", size: 302)
        #expect(clipboard.paste(WebClipboardContent(ClipboardContent(), files: [descriptor]), at: 1))
        #expect(host.runtime.state.files.first?.name == "paste.png")
        #expect(host.runtime.state.files.first?.mime == "image/png")
        #expect(host.runtime.state.files.first?.size == 302)
    }
}
