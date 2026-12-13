import Foundation
import Testing
@testable import Rune

@Suite("Save Image As suggestions")
struct ImageSaveNameTests {
    @Test func sanitizesTheLastPathComponentAcrossPlatforms() {
        #expect(ImageSaveName.sanitized("../bad\\dir/..n?ame*:<>.png.. ") == "name.png")
        #expect(ImageSaveName.sanitized("C:\\img\\ Café\u{7f}\n.雪 ") == "Café.雪")
        #expect(ImageSaveName.sanitized("a..b") == nil)
        #expect(ImageSaveName.sanitized("dir/") == nil)
        #expect(ImageSaveName.sanitized("../..") == nil)
    }

    @Test func formatsAreDetectedByBoundedDataHeaders() {
        let formats: [([UInt8], String)] = [
            ([137, 80, 78, 71, 13, 10, 26, 10], "png"), ([255, 216, 255, 224], "jpg"),
            (Array("RIFFxxxxWEBP".utf8), "webp"), (Array("GIF87a".utf8), "gif"), (Array("GIF89a".utf8), "gif"),
            (Array("xxxxftypavif".utf8), "avif"), (Array("xxxxftyp....avis".utf8), "avif"),
            ([255, 10], "jxl"), ([0, 0, 0, 12, 74, 88, 76, 32, 13, 10, 135, 10], "jxl"),
            ([31, 139, 8], "svgz"), (Array("\u{feff}  <SVG />".utf8), "svg"),
            (Array("<?xml version='1.0'?>\n<svg>".utf8), "svg"), (Array("BM".utf8), "bmp"),
            ([0, 0, 1, 0], "ico"), (Array("icns".utf8), "icns"), ([], "png"),
            (Array(("<?xml " + String(repeating: " ", count: 1024) + "<svg>").utf8), "png"),
            (Array("🤝<svg>".utf8), "png")
        ]
        for (bytes, expected) in formats {
            let data = Data([7] + bytes).dropFirst()
            #expect(ImageSaveName.detectedExtension(data) == expected)
        }
    }

    @Test func explicitNamesTakePriorityAndUnknownExtensionsUsePathURLThenMagic() {
        let url = "https://example.org/assets/pic.avif?token=x#tail"
        let source = ImageMenu.SaveSource.bytes(Data("<svg/>".utf8))
        let picked = ImageSaveName.options(source, name: "a.JPEG", address: url)
        #expect(picked.fileName == "a.JPEG")
        #expect(picked.filters == [FileDialogFilter(name: "JPEG Image", extensions: ["jpg", "jpeg"])])
        let path = ImageSaveName.options(.filePath("/a/b.webp"), name: "name", address: url)
        #expect(path.fileName == "name")
        #expect(path.filters.first?.extensions == ["webp"])
        #expect(ImageSaveName.options(source, name: nil, address: url).fileName == "pic.avif")
        #expect(ImageSaveName.options(source, name: nil, address: "data:blob.png").fileName == "image.svg")
        #expect(ImageSaveName.options(source, name: nil, address: "https://host/id/48").fileName == "image.svg")
    }
}
