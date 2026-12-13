import Foundation
import Testing
@testable import RuneNotify

@Suite("Notification media validation and delivery")
struct NotificationMediaTests {
    @Test func localFilesRequireAbsolutePathsAndRasterExtensions() {
        typealias Format = NotificationImageFormat
        #expect(Format(mime: " image/JpG ") == .jpeg)
        #expect(Format(mime: "image/WeBP") == .webp)
        #expect(Format(mime: "image/svg+xml") == nil)
        #expect(Format(mime: "image/png;foo") == nil)
        #expect(Format.localPath("D:\\data\\file.JPEG") == .jpeg)
        #expect(Format.localPath("/Pictures/hero.GIF") == .gif)
        #expect(Format.fileURI("C:\\Users\\a b\"&é.jpg") == "file:///C:/Users/a%20b%22%26%C3%A9.jpg")
        #expect(Format.fileURI("/a/100%?#.png") == "file:///a/100%25%3F%23.png")
        for path in ["a.png", "//server/share/image.jpg", "\\\\server\\share\\note.gif",
                     "https://example.org/p.png", "file:///tmp/f.png", "/x/../a.jpg", "/x/..\\a.webp",
                     "D:relative.jpg", "D:\\x:alt.png", "/foo.svg", "/foo.jpg\n", "/img.png/",
                     "/blob\0.jpg", "/z/" + String(repeating: "a", count: 4096) + ".png"] {
            #expect(Format.localPath(path) == nil, "\(path)")
            #expect(Format.fileURI(path) == nil)
        }
    }

    @Test func storedDeflateProducesTheExpectedChecksumsAndPreservesAlpha() throws {
        let img = NotificationImage.rgba(width: 2, height: 1, pixels: [255,0,0,255,0,255,0,255])
        let bytes = try #require(img.inMemory())
        #expect(bytes.format == .png)
        // Exact file produced with Python struct, zlib.compress(level=0) and crc32.
        let expected = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAFElEQVR4AQEJAPb/AP8AAP8A/wD/EPgD/dlkvFMAAAAASUVORK5CYII="
        #expect(Data(bytes.bytes).base64EncodedString() == expected)
        #expect(bytes.format.acceptsDimensions(of: bytes.bytes))
        let big = NotificationImage.rgba(width: 1024, height: 17, pixels: [UInt8](repeating: 11, count: 1024*17*4))
        let data = try #require(big.inMemory()?.bytes)
        #expect(Array(data[43..<48]) == [0, 255, 255, 0, 0])
        #expect(data[48 + 65535] == 1)
    }

    @Test func bothEncodedAndExpandedDataStayWithinTheConfiguredBounds() {
        #expect(NotificationImage.encoded(mime: "image/gif", bytes: [1]).inMemory()?.format == .gif)
        #expect(NotificationImage.encoded(mime: "text/html", bytes: [1]).inMemory() == nil)
        #expect(NotificationImage.jpeg([]).inMemory() == nil)
        #expect(NotificationImage.png([UInt8](repeating: 0, count: RuneNotify.maxImageBytes + 1)).inMemory() == nil)
        for w in [0, -1, 4097, Int.max] {
            #expect(NotificationImage.rgba(width: w, height: w, pixels: []).inMemory() == nil)
        }
        #expect(NotificationImage.rgba(width: 2, height: 2, pixels: [1]).inMemory() == nil)
        let full = [UInt8](repeating: 0, count: RuneNotify.maxImageBytes)
        #expect(NotificationImage.rgba(width: 4096, height: 512, pixels: full).inMemory() == nil)
        #expect(NotificationImage.path("/tmp/a.png").inMemory() == nil)
    }

    @Test func headerProbesBoundImageDecodingBeforeNativeAllocation() {
        typealias Format = NotificationImageFormat
        let png: [UInt8] = [137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]
        #expect(Format.png.acceptsDimensions(of: png + [0,0,16,0, 0,0,0,1]))
        #expect(!Format.png.acceptsDimensions(of: png + [0,0,16,1, 0,0,0,1]))
        #expect(!Format.png.acceptsDimensions(of: png + [0,0,0,0, 0,0,0,1]))
        let gif = Array("GIF89a".utf8)
        #expect(Format.gif.acceptsDimensions(of: gif + [0,16,1,0]))
        #expect(!Format.gif.acceptsDimensions(of: gif + [1,16,1,0]))
        let web = Array("RIFF0000WEBP".utf8)
        let vp8x = web + Array("VP8X".utf8) + [10,0,0,0,0,0,0,0]
        #expect(Format.webp.acceptsDimensions(of: vp8x + [255,15,0,0,0,0]))
        #expect(!Format.webp.acceptsDimensions(of: vp8x + [0,16,0,0,0,0]))
        let vp8l = web + Array("VP8L".utf8) + [5,0,0,0,0x2f,1,0x40,0,0]
        #expect(Format.webp.dimensions(of: vp8l)?.height == 2)
        let lossy = web + Array("VP8 ".utf8) + [10,0,0,0,0,0,0,0x9d,1,0x2a,7,0,8,0]
        #expect(Format.webp.dimensions(of: lossy)?.height == 8)
        for marker: UInt8 in [0xc0, 0xc2] {
            let jpg: [UInt8] = [255,216, 255,224,0,4,1,2, 255,255,marker, 0,7,8,0,1]
            #expect(Format.jpeg.acceptsDimensions(of: jpg + [16,0]))
            #expect(!Format.jpeg.acceptsDimensions(of: jpg + [16,1]))
            #expect(!Format.jpeg.acceptsDimensions(of: jpg))
        }
        #expect(!Format.jpeg.acceptsDimensions(of: [255,216,255,218,0,2]))
    }

    #if !os(WASI)
    @Test func materializationNeverHandsTheOriginalToAnAttachmentOwner() throws {
        let source = NotificationImage.jpeg([1, 2, 3])
        let url = try #require(source.temporaryCopy())
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.pathExtension == "jpg")
        let local = NotificationImage.path(url)
        #expect(local.localFile() == url)
        let copy = try #require(local.temporaryCopy())
        defer { try? FileManager.default.removeItem(at: copy) }
        #expect(copy != url)
        #expect(local.validatedBytes()?.bytes == [1, 2, 3])
        let data = try Data(contentsOf: copy)
        #expect(data == Data([1, 2, 3]))
        #if !os(Windows)
        let attrs = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        #endif
        #expect(NotificationImage.path("relative.jpg").validatedBytes() == nil)
    }
    #endif

    @Test func existingBuildersRemainSourceCompatibleAndDeliverySummariesExcludePrivateData() async {
        let backend = MockNotificationBackend()
        let service = NotificationService(backend: backend)
        let original = Notification(id: "thread", title: "First").info("hidden", "not in summaries")
        let updated = original.group("chat").image(.png([1])).avatar(.jpeg([2]))
            .urgency(.normal).expiresAfter(.seconds(6))
        #expect(original.group == nil && original.avatar == nil && original.image == nil)
        #expect(updated.group("").group == nil)
        #expect(updated != original)
        #expect(updated.expiresAfter == .seconds(6))
        #expect(service.post(updated))
        #expect(service.post(Notification(id: "other", title: "Second")))
        let delivered = await service.delivered()
        #expect(delivered == [DeliveredNotification(id: "thread", group: "chat", title: "First"),
                              DeliveredNotification(id: "other", title: "Second")])
        service.removeGroup("")
        #expect(backend.activeNotifications.count == 2)
        service.removeGroup("chat")
        #expect(backend.removedIds == ["thread"])
        let remaining = await service.delivered()
        #expect(remaining == [DeliveredNotification(id: "other", title: "Second")])
        backend.setAvailable(false)
        let unavailable = await service.delivered()
        #expect(unavailable.isEmpty)
    }
}
