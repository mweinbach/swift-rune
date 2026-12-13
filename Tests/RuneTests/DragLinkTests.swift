import Foundation
import Testing
@testable import Rune

@Suite("Link drag formats")
struct DragLinkTests {
    private let link = "https://example.com/docs?q=1"

    @Test func typedLinksAreValidatedAndFileDragsKeepNativePrecedence() throws {
        let item = DragItem().urlWithTitle("  " + link + "  ", title: "  Rune\nDocs\0 ")
        #expect(!item.isEmpty && item.urlStr == link && item.urlTitle == "Rune Docs")
        let other = item.url("https://example.org")
        #expect(other.urlTitle == nil && other.urlStr == "https://example.org")
        #expect(other != item)
        let invalid = DragItem().url("file:///etc/passwd").url("javascript:alert(1)")
            .url("https://example.com/\r\nevil").urlWithTitle("invalid", title: "Ignored")
        #expect(invalid.isEmpty && invalid.urlStr == nil && invalid.urlTitle == nil)
        let path = item.file(path: "/tmp/example.txt")
        #expect(path.nativeWebURL == nil)
        let mac = try #require(MacDragPasteboard.items(path) { _ in nil }.first)
        #expect(mac.values["public.url"] == .text("file:///tmp/example.txt"))
        #expect(mac.values["public.url-name"] == nil)
        #expect(WindowsDragFormats(path).registered.isEmpty)
    }

    @Test func applePasteboardKeepsTitleAndExplicitLabelAlongsideTheURL() throws {
        let item = DragItem().urlWithTitle(link, title: "Rune Docs")
        let first = try #require(MacDragPasteboard.items(item) { _ in nil }.first)
        #expect(first.values["public.url"] == .text(link))
        #expect(first.values["public.url-name"] == .text("Rune Docs"))
        #expect(first.values[MacDragPasteboard.string] == .text(link))
        let labeled = try #require(MacDragPasteboard.items(item.text("Label")) { _ in nil }.first)
        #expect(labeled.values[MacDragPasteboard.string] == .text("Label"))
        let raw = DragItem().data("text/uri-list", link + "\r\n")
        let fields = try #require(MacDragPasteboard.items(raw) { _ in "org.example.uri-list" }.first)
        #expect(fields.values["public.url"] == .text(link))
        #expect(fields.values[MacDragPasteboard.string] == .text(link))
        #expect(fields.values["org.example.uri-list"] == .bytes(Data((link + "\r\n").utf8)))
    }

    @Test func windowsFormatsPreferExplicitRepresentationsAndPreserveRawURIs() {
        let uriList = link + "\r\n"
        let item = DragItem().data("text/uri-list", uriList).data("text/plain", "Label")
            .data("text/html", "<i>Label</i>").data("text/rtf", "rtf")
            .data("application/rtf", "ignored").data("image/png", Data([1]))
        let formats = WindowsDragFormats(item)
        #expect(formats.text == "Label")
        #expect(formats.registered.map(\.name) ==
                ["UniformResourceLocatorW", "UniformResourceLocator", "text/uri-list", "HTML Format", "Rich Text Format", "PNG"])
        let values = Dictionary(uniqueKeysWithValues: formats.registered.map { ($0.name, $0.bytes) })
        #expect(values["text/uri-list"] == Data(uriList.utf8))
        #expect(values["Rich Text Format"] == Data("rtf".utf8))
        #expect(values["HTML Format"].flatMap(ClipboardHTMLSanitizer.unpackCFHTML) == "<i>Label</i>")
        #expect(WindowsClipboardURL.read(from: values) == link)
        let explicit = WindowsDragFormats(item.text("Override").png(Data([2])))
        #expect(explicit.text == "Override" && !explicit.registered.contains { $0.name == "PNG" })
        #expect(WindowsDragFormats(DragItem().url(link)).text == link)
        #expect(WindowsDragFormats(DragItem().url(link + "é")).registered.map(\.name) == ["UniformResourceLocatorW"])
        #expect(WindowsDragFormats(DragItem().data("text/html", Data([255]))).registered.isEmpty)
    }

    @Test func linuxTransfersRetainOfferOrderExplicitContentAndPromises() {
        let item = DragItem().data("application/x-sample", Data([2])).url(link)
        let offers = WaylandDragMime.offers(from: item)
        #expect(offers.map(\.mime) == ["application/x-sample", "text/uri-list", "text/plain;charset=utf-8", "text/plain"])
        #expect(offers[1].resolve() == Array((link + "\r\n").utf8))
        #expect(offers[2].resolve() == Array(link.utf8))
        let x11 = X11Xdnd.offers(from: item)
        #expect(Array(x11.dropLast()) == offers)
        #expect(x11.last?.mime == "UTF8_STRING")
        #expect(x11.last?.resolve() == Array(link.utf8))
        let override = item.text("Custom").data("text/uri-list", "sftp://host/path\n")
        let changed = WaylandDragMime.offers(from: override)
        #expect(changed[1].resolve() == Array("sftp://host/path\n".utf8))
        #expect(changed[2].resolve() == Array("Custom".utf8))
        #if !os(WASI)
        let promise = item.promiseBytes("sample.txt") { Data([4]) }
        let pending = WaylandDragMime.offers(from: promise)
        #expect(pending.map(\.mime) == ["application/x-sample", "text/uri-list"])
        #expect(pending.last?.lazyPayload != nil)
        #endif
    }

    @Test func customFormatsEnforceSharedLimitsWhileAllowingInPlaceReplacement() {
        #expect(DragItem.maxCustomDataEntries == 64)
        #expect(DragItem.maxCustomDataBytes == 32 * 1024 * 1024)
        var item = DragItem()
        for index in 0..<64 { item = item.data("application/x-sample-\(index)", "a") }
        #expect(item.customData.count == 64)
        #expect(item.data("application/x-overflow", "b") == item)
        let updated = item.data("application/x-sample-31", "replacement")
        #expect(updated.customData.count == 64)
        #expect(updated.customData[31].data == Data("replacement".utf8))
        let half = Data(repeating: 2, count: 16 * 1024 * 1024)
        let full = DragItem().data("test/a", half).data("test/b", half)
        #expect(full.customData.count == 2)
        #expect(full.data("test/c", "x").customData.count == 2)
        let shrunk = full.data("test/b", "smaller")
        #expect(shrunk.data("test/c", "x").customData.count == 3)
        #expect(shrunk.data("test/c", half).customData.count == 2)
    }

    @Test func nativeNamesAndMIMEParametersRespectByteAndDelimiterLimits() {
        let boundary = String(repeating: "a", count: 255)
        let payload = Data([1, 2])
        for bad in ["", " abc", "abc ", "a\0b", "a\nb", "a\rb", "a\tb", "a\u{1F}", "a\u{7F}", "text/café", boundary + "x"] {
            #expect(DragItem().data(bad, payload).isEmpty)
        }
        let typed = DragItem().data(boundary, payload)
            .data("text/plain; charset=utf-8", "Hi café 🚀")
            .data("TEXT/HTML; charset=UTF-8", "<b>Hi</b>")
            .data("application/rtf; charset=utf-8", payload)
            .data("image/png; name=icon", payload)
            .data("text/plain; charset=latin1", payload)
            .data("text/rtf", "duplicate")
            .data("text/plain", "duplicate")
        #expect(typed.data(for: boundary) == payload)
        let win = WindowsDragFormats(typed)
        #expect(win.text == "Hi café 🚀")
        #expect(win.registered.map(\.name) == [boundary, "HTML Format", "Rich Text Format", "PNG", "text/plain; charset=latin1"])
        #expect(win.registered.first { $0.name == "Rich Text Format" }?.bytes == payload)
    }

    @Test func operationModifiersSelectOnlyConcreteOfferedActions() {
        #expect(WindowsDragFormats.effects(DragItem()) == 1)
        #expect(WindowsDragFormats.effects(DragItem().allowMove().allow(.ask)) == 3)
        #expect(WindowsDragFormats.effects(DragItem().operation(.ask)) == 0)
        let all = DragOperations.all
        #expect(DragOperations.none.resolve(.none) == nil)
        #expect(all == [.copy, .move, .link])
        #expect(!all.contains(.ask))
        #expect(all.resolve(.init(shift: true)) == .move)
        #expect(all.resolve(.init(ctrl: true)) == .copy)
        #expect(all.resolve(.init(shift: true, ctrl: true)) == .link)
        #expect(all.resolve(.init(alt: true)) == .link)
        #expect(all.resolve(.init(cmd: true)) == .move)
        #expect(DragOperations.fromOperation(.ask).resolve(.init(alt: true)) == .ask)
        #expect(DragOperation.ask.with(.move).resolve(.init(ctrl: true)) == .move)
        #expect(DragOperation.copy.with(.move).resolve(.init(ctrl: true, alt: true)) == .copy)
        #expect(DragOperation.generic.resolve(.none) == .generic)
    }
}
