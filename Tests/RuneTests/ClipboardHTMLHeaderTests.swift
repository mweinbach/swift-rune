import Foundation
import Testing
@testable import Rune

@Suite("CF_HTML validation")
struct ClipboardHTMLHeaderTests {
    private func envelope(_ fragment: String, version: String = "0.9", extra: String = "") -> String {
        let prefix = "<html>\n<body>\n<!--StartFragment-->"
        let suffix = "<!--EndFragment-->\n</body>\n</html>"
        let a = 100 + extra.utf8.count
        let b = a + prefix.utf8.count
        let c = b + fragment.utf8.count
        let d = c + suffix.utf8.count
        let fields = String(format: "Version:%@\nStartHTML:%010d\nEndHTML:%010d\nStartFragment:%010d\nEndFragment:%010d\n",
                            version, a, d, b, c)
        return fields + extra + prefix + fragment + suffix
    }

    @Test func validHeadersRetainByteOffsetsAndAreNeverDoubleWrapped() throws {
        let html = "<b>Café 🌍</b>"
        let ordinary = String(decoding: ClipboardHTMLSanitizer.packCFHTML(html), as: UTF8.self)
        for value in [ordinary, envelope(html), envelope(html, version: "1.0"),
                      envelope(html, extra: "SourceURL:https://example.com/\n")] {
            #expect(ClipboardHTMLSanitizer.isCFHTML(value))
            #expect(ClipboardHTMLSanitizer.packCFHTML(value) == Data(value.utf8))
            for suffix in ["", "\0", "\0\0"] {
                let encoded = try #require(WindowsDragFormats.encodeHTML(Data((value + suffix).utf8)))
                #expect(encoded == Data((value + "\0").utf8))
                #expect(ClipboardHTMLSanitizer.unpackCFHTML(encoded) == html)
            }
        }
    }

    @Test func malformedOrMisalignedHeadersBecomeLiteralFragments() {
        let valid = envelope("<b>Café</b>")
        let start = "StartFragment:0000000134"
        let malformed = [
            "Version:0.9\n", "Version:1.0\nStartFragment:0\nEndFragment:1\nabc",
            valid.replacingOccurrences(of: "Version:0.9", with: "Version:1.1"),
            valid.replacingOccurrences(of: start, with: "StartFragment:0000000141"),
            valid.replacingOccurrences(of: start, with: "StartFragment:-1"),
            valid.replacingOccurrences(of: start, with: "StartFragment:0000000099"),
            valid.replacingOccurrences(of: start, with: "StartFragment:0000000147"),
            valid.replacingOccurrences(of: start, with: "StartFragment:9999999999999999999999999999"),
            valid.replacingOccurrences(of: "EndHTML:0000000180", with: "EndHTML:0000000181"),
            envelope("hi", extra: "StartFragment:0000000134\n"),
            envelope("hi", extra: "EndHTML:0000000180\n")
        ]
        for value in malformed {
            #expect(!ClipboardHTMLSanitizer.isCFHTML(value))
            let packed = ClipboardHTMLSanitizer.packCFHTML(value)
            #expect(ClipboardHTMLSanitizer.isCFHTML(String(decoding: packed, as: UTF8.self)))
            #expect(ClipboardHTMLSanitizer.unpackCFHTML(packed) == value)
        }
    }
}
