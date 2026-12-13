import Foundation
import Testing
@testable import Rune

@Suite("Native URL offers, URI lists and MIME parameters")
struct ClipboardURLTests {
    @Test func acceptedSchemesAndUnsafeOrMalformedURLs() {
        for url in ["https://example.com", "https://[::1]:8080/path", "https://example.com/café",
                    "mailto:hello@example.com", "sftp://host/file", "my-app+v2.0://open/item?id=42"] {
            #expect(ClipboardURIList.sanitizeURL("  " + url + "  ") == url)
        }
        for raw in ["", "   ", "//example.org", "example.org", "https:", "https://", "https:///missing",
                    "https://x/a b", "\thttps://x", "https://x\n", "https://x\r\nhttps://y",
                    "https://x/\0hidden", "https://x/\u{a0}", "https://x/\u{0080}", "C:/Windows/File",
                    "file:///tmp/test", "FILE://localhost/etc", "1bad:scheme", "javascript:alert(1)",
                    "JavaScript:void(0)", "vbscript:msgbox(1)", "https://x/" + String(repeating: "é", count: 8192)] {
            #expect(ClipboardURIList.sanitizeURL(raw) == nil)
            #expect(ClipboardOffer().url(raw).isEmpty)
            #expect(ClipboardContent().withURL(raw).url == nil)
        }
        let boundary = "https://x/" + String(repeating: "a", count: ClipboardURIList.maxURLBytes - 10)
        #expect(ClipboardURIList.sanitizeURL(boundary) == boundary)
        #expect(ClipboardURIList.sanitizeURL(boundary + "x") == nil)
    }

    @Test func titlesAreBoundedInBytesAndURLTitlesAreRedactedInDebugText() {
        #expect(ClipboardURIList.sanitizeURLTitle("  Rune\r\n\tDocs\0  ") == "Rune Docs")
        #expect(ClipboardURIList.sanitizeURLTitle("\n\0") == nil)
        let title = String(repeating: "é", count: 1024)
        #expect(ClipboardURIList.sanitizeURLTitle(title) == String(repeating: "é", count: 512))
        let content = ClipboardContent().withURLAndTitle("https://private.test/notes", title: "secret")
        #expect(!content.description.contains("private.test"))
        #expect(!content.debugDescription.contains("secret"))
        #expect(content.withURL("mailto:a@b").urlTitle == nil)
        #expect(content.withURL("file:///tmp/x").urlTitle == "secret")
    }

    @Test func uriListDistinguishesFilesAndBookmarks() throws {
        let first = "https://example.com/first"
        let input = Data(("# lines\r\n\r\nfile:///tmp/local.txt\r\n" + first + "\r\nhttps://example.com/other\r\n\0\0").utf8)
        #expect(ClipboardURIList.parseFirstURL(input) == first)
        #expect(ClipboardURIList.parseFirstURL(Data("file:///tmp/local.txt\n".utf8)) == nil)
        #expect(ClipboardURIList.parseFirstURL(Data("# only comments\n\0".utf8)) == nil)
        #expect(ClipboardURIList.encodeURL(" " + first + " ") == Data((first + "\r\n").utf8))
        #expect(ClipboardURIList.percentEncodeNonASCII("https://ex/café") == "https://ex/caf%C3%A9")
        #expect(ClipboardURIList.appleURLString("https://ex/café") == "https://ex/caf%C3%A9")
        #expect(ClipboardURIList.appleURLString("file:///tmp/local.txt") == nil)
        let mixed = try #require(ClipboardContent.assembleOfferedContent([ClipboardMIME.uriList], all: true) { _, _ in input })
        #expect(mixed.url == first)
        #expect(mixed.files.map(\.lastPathComponent) == ["local.txt"])
        #expect(!mixed.hasPlain && mixed.textForms() == nil)
        let urlOnly = try #require(ClipboardContent.fromReadForms(.init(url: first, urlTitle: "Line\nTwo")))
        #expect(urlOnly.url == first && urlOnly.urlTitle == "Line Two")
        #expect(urlOnly.text.isEmpty && !urlOnly.hasPlain && urlOnly.isRich)
        #expect(urlOnly.textForms() == nil)
        let payload = RichClipboardPayload(content: urlOnly)
        #expect(payload.answer(.all)?.url == first)
        #expect(payload.answer(.text) == nil && payload.answer(.rich) == nil)
        #expect(ClipboardContent.fromReadForms(.init(url: "file:///tmp/test", urlTitle: "invalid")) == nil)
    }

    @Test func offersPreserveExplicitTextAndGiveFilesPrecedence() {
        let url = "https://example.com/docs"
        let content = ClipboardContent().withURLAndTitle("  " + url, title: "  Example\nDocs  ")
        #expect(content.text == url && content.urlTitle == "Example Docs")
        let derived = ClipboardOffer.fromContent(content)
        #expect(derived.urlTitle == "Example Docs")
        #expect(derived.resolve(ClipboardMIME.uriList) == Data((url + "\r\n").utf8))
        #expect(derived.toContent() == content)
        #expect(ClipboardOffer().urlWithTitle(url, title: "Docs").toContent().urlTitle == "Docs")
        #expect(ClipboardOffer().url(url).resolveText() == url)
        #expect(ClipboardOffer().text("Before").url(url).resolveText() == "Before")
        #expect(ClipboardOffer().url(url).text("After").resolveText() == "After")
        #expect(ClipboardContent("Label").withURL(url).text == "Label")
        let files = content.withFiles([URL(fileURLWithPath: "/tmp/rune.txt")])
        let native = ClipboardOffer.fromContent(files)
        #expect(native.toContent().url == nil && native.urlTitle == nil)
        #expect(native.toContent().files == files.files)
        #expect(content.textForms()?.url == nil && content.textForms()?.text == url)
    }

    @Test func MIMEParsingIgnoresQuotesAndUsesTheFirstRealCharset() {
        #expect(ClipboardMIME.charset(#"text/plain; note="a; charset=iso-8859-1; b""#) == nil)
        #expect(ClipboardMIME.charset(#"text/plain; note="a; charset=utf-8; b"; charset=iso-8859-1"#) == "iso-8859-1")
        #expect(ClipboardMIME.charset(#"text/plain; note="a\"; charset=utf-8"; charset=iso-8859-1"#) == "iso-8859-1")
        #expect(ClipboardMIME.charset(#"text/plain; note="a\\"; charset=iso-8859-1"#) == "iso-8859-1")
        #expect(ClipboardMIME.charset(#"text/plain; charset="utf-8;extra""#) == "utf-8;extra")
        #expect(ClipboardMIME.charset(#"text/plain;note="a;b";CHARSET="UTF-8";charset=ascii"#) == "UTF-8")
        #expect(ClipboardMIME.isPlainText(#"text/plain;note="a; charset=x""#))
        #expect(!ClipboardMIME.isPlainText(#"text/plain;note="a; charset=utf-8";charset=latin1"#))
        #expect(ClipboardMIME.nativeType("APPLICATION/RTF; charset=ascii") == "text/rtf")
        #expect(ClipboardMIME.nativeType("TEXT/PLAIN; charset=ISO-8859-1") == "TEXT/PLAIN; charset=ISO-8859-1")
        #expect(ClipboardMIME.nativeType("TEXT/HTML; charset=UTF-8") == "text/html")
        #expect(ClipboardMIME.nativeType("text/plain;format=flowed") == ClipboardMIME.textUTF8)
        #expect(ClipboardMIME.appleUTIToMIME("public.url") == ClipboardMIME.uriList)
        #expect(ClipboardMIME.appleUTIToMIME("private.example") == "private.example")
        #expect(IOSPasteboard.mapPasteboardTypes(["public.url", "public.file-url", "com.compuserve.gif"]) ==
                [ClipboardMIME.uriList, ClipboardMIME.png])
    }

    @Test func windowsURLsAreUnicodeFirstWithAnASCIIOnlyCompatibilityForm() throws {
        let url = "https://example.com/café🌍"
        var bytes = try #require(WindowsClipboardURL.encodeUnicode(url))
        #expect(bytes.suffix(2) == Data([0, 0]))
        #expect(bytes.count == (url.utf16.count + 1) * 2)
        bytes.append(0xff)
        #expect(WindowsClipboardURL.decodeUnicode(bytes) == url)
        #expect(WindowsClipboardURL.encodeASCII(url) == nil)
        let ascii = try #require(WindowsClipboardURL.encodeASCII("https://x/"))
        #expect(ascii == Data("https://x/\0".utf8))
        #expect(WindowsClipboardURL.read(from: [WindowsClipboardURL.unicode: bytes, WindowsClipboardURL.ansi: ascii]) == url)
        #expect(WindowsClipboardURL.read(from: [WindowsClipboardURL.unicode: Data([0, 0]), WindowsClipboardURL.ansi: ascii]) == "https://x/")
        #expect(WindowsClipboardURL.decodeANSI(Data([255, 0])) == nil)
        #expect(WindowsClipboardURL.decodeANSI(Data("javascript:abc\0".utf8)) == nil)
        let offer = ClipboardOffer().mime("TEXT/HTML;charset=UTF-8", Data("ok".utf8))
            .mime("application/rtf", Data("rtf".utf8)).windowsProjection()
        #expect(offer.formats == ["text/html", "text/rtf"])
    }
}
