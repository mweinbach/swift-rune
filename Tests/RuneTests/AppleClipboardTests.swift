import Foundation
import Testing
@testable import Rune

@Suite("UIPasteboard format metadata and expiry")
struct IOSClipboardParityTests {
    @Test func offeredButUndecodableContentKeepsTypeMetadata() throws {
        let types = ["image/png", "org.example.private"]
        let result = try #require(IOSPasteboard.assembleContent(
            text: nil, html: nil, rtf: nil, png: Data("invalid".utf8), offeredTypes: types
        ))
        #expect(result.offeredTypes == types)
        #expect(result.content.offeredTypes == types)
        #expect(!result.hasPlain)
        #expect(result.content.image == nil)
        #expect(result.content.offeredOnly)
        let empty = try #require(IOSPasteboard.assembleContent(text: "", html: nil, rtf: nil, png: nil))
        #expect(empty.hasPlain)
        #expect(IOSPasteboard.maxImageBytes == ClipboardImage.maxImageBytes)
        #expect(IOSPasteboard.maxFormatBytes == ClipboardOffer.maxFormatBytes)
    }

    @Test func concealedWritesForwardExpirationAndDiscardOtherRepresentations() throws {
        let content = RichClipboardPayload(
            text: "code", html: "<b>code</b>", customPayloads: ["dev.rune.private": Data([3])], isConcealed: true
        )
        let plan = try Clipboard.iosWritePlan(content, clearAfter: 1.25).get()
        #expect(plan.localOnly)
        #expect(plan.expirationSecs == 1.25)
        #expect(plan.types == ["public.utf8-plain-text"])
        let invalid = try Clipboard.iosWritePlan(content, clearAfter: .infinity).get()
        #expect(invalid.expirationSecs == nil)
    }
}

#if os(macOS)
import AppKit
import ImageIO

@Suite("AppKit clipboard and ImageIO")
struct MacClipboardParityTests {
    private func picture() throws -> ClipboardImage {
        try #require(ClipboardImage.fromRGBA(
            width: 2, height: 1, rgba: Data([255, 0, 0, 255, 0, 255, 0, 255])
        ))
    }

    @Test func nativeURLAndNameRoundTripWithoutPublishingARawURIList() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = Clipboard(namedPasteboard: board.name.rawValue)
        let url = "https://example.com/docs"
        clipboard.setContent(ClipboardContent().withURLAndTitle(url, title: "Example Docs"))
        #expect(board.string(forType: .init("public.url")) == url)
        #expect(board.string(forType: .init("public.url-name")) == "Example Docs")
        #expect(board.string(forType: .string) == url)
        #expect(clipboard.readFormat(ClipboardMIME.uriList) == Data((url + "\r\n").utf8))
        let read = clipboard.readRich().content
        #expect(read.url == url && read.urlTitle == "Example Docs")
        let uri = "https://example.com/offer"
        clipboard.setOffer(ClipboardOffer().mime(ClipboardMIME.uriList, Data((uri + "\r\n").utf8)))
        #expect(board.string(forType: .init("public.url")) == uri)
        #expect(board.string(forType: .string) == uri)
        #expect(board.data(forType: .init(ClipboardMIME.uriList)) == nil)
        #expect(clipboard.readRich().content.url == uri)
        clipboard.setContent(ClipboardContent().withFiles([URL(fileURLWithPath: "/tmp/rune.url")]))
        #expect(clipboard.readRich().content.url == nil)
    }

    @Test func allFormsShareTheFirstFileAndPNGBytesSurvive() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let clipboard = Clipboard(namedPasteboard: pb.name.rawValue)
        let urls = [URL(fileURLWithPath: "/tmp/rune map/first.txt"), URL(fileURLWithPath: "/tmp/rune map/second.txt")]
        let image = try picture()
        let rtf = #"{\rtf1\ansi\b Hello}"#
        let content = ClipboardContent("Hello", html: "<b>Hello</b>", rtf: rtf, image: image, files: urls)
            .withType("org.rune.record", Data([4, 1, 2]))
        let revision = pb.changeCount
        clipboard.setContent(content)
        #expect(pb.changeCount == revision + 1)
        #expect(pb.pasteboardItems?.count == 2)
        #expect(pb.data(forType: .png) == image.pngData)
        #expect(pb.data(forType: .tiff)?.isEmpty == false)
        #expect(pb.data(forType: .rtf) == Data(rtf.utf8))
        let read = clipboard.readRich(sanitizeUntrustedHTML: false)
        #expect(read.content.html?.hasSuffix("<b>Hello</b>") == true)
        #expect(read.content.html?.contains("utf-8") == true)
        #expect(read.image == image)
        #expect(read.files == urls)
        #expect(read.customPayloads["org.rune.record"] == Data([4, 1, 2]))
        let text = clipboard.readRich(sanitizeUntrustedHTML: false, all: false)
        #expect(text.content.text == "Hello")
        #expect(text.image == nil)
        #expect(text.files.isEmpty)
    }

    @Test func rtfFallbackAndUnknownOffers() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let clipboard = Clipboard(namedPasteboard: pb.name.rawValue)
        clipboard.setContent(ClipboardContent("", rtf: #"{\rtf1\ansi Text \b bold}"#))
        #expect(clipboard.readRich(sanitizeUntrustedHTML: false).content.html?.contains("bold") == true)
        #expect(Clipboard.macRTFToHTML(Data(count: 1024 * 1024 + 1)) == nil)
        let key = "org.rune.private"
        clipboard.setContent(ClipboardContent("").withType(key, Data([4, 2])))
        let result = clipboard.readRich()
        #expect(result.content.offeredTypes.contains(key))
        #expect(!result.content.hasPlain)
        #expect(clipboard.readFormat(key) == Data([4, 2]))
    }

    @Test func jpegAndTiffOrientationAndRasterFallbacks() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let clipboard = Clipboard(namedPasteboard: pb.name.rawValue)
        let bytes = try picture().pngData
        let cg = try #require(AppleClipboardRaster.image(bytes, limit: bytes.count))
        #expect(AppleClipboardRaster.image(bytes, limit: bytes.count - 1) == nil)
        #expect(AppleClipboardRaster.image(Data([7, 8, 9]), limit: 3) == nil)
        for uti in ["public.jpeg", "public.tiff", "com.compuserve.gif", "public.heic"] {
            let data = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(data as CFMutableData, uti as CFString, 1, nil) else {
                #expect(uti == "public.heic")
                continue
            }
            let rotates = uti == "public.jpeg" || uti == "public.tiff"
            let props: [CFString: Any] = [kCGImagePropertyOrientation: rotates ? 6 : 1]
            CGImageDestinationAddImage(output, cg, props as CFDictionary)
            guard CGImageDestinationFinalize(output) else {
                #expect(uti == "public.heic")
                continue
            }
            let item = NSPasteboardItem()
            #expect(item.setData(data as Data, forType: NSPasteboard.PasteboardType(uti)))
            pb.clearContents()
            #expect(pb.writeObjects([item]))
            #expect(clipboard.availableFormats().contains("image/png"))
            let image = try #require(clipboard.readRich().image)
            #expect(image.width == (rotates ? 1 : 2))
            #expect(image.height == (rotates ? 2 : 1))
            #expect(clipboard.readFormat("image/png").flatMap(ClipboardImage.fromPNG) != nil)
        }
    }
}
#endif
