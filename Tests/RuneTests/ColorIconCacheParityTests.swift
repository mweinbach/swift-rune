import Testing
@testable import Rune

@Suite("Colour icon caches")
struct ColorIconCacheParityTests {
    private let current = SVGIcon(viewBox: 16, body: """
        <svg viewBox="0 0 16 16"><rect width="8" height="16" fill="currentColor"/>
        <rect x="8" width="8" height="16" fill="#ff0000"/></svg>
        """)
    private let own = SVGIcon(viewBox: 16, body: """
        <svg viewBox="0 0 16 16"><rect width="16" height="16" fill="#00ff00"/></svg>
        """)
    private let broken = SVGIcon(viewBox: 16, body: """
        <svg viewBox="0 0 0 16"><rect width="16" height="16" fill="#ff0000"/></svg>
        """)

    private func pixel(_ image: DecodedImage, x: Int, y: Int) throws -> [UInt8] {
        let data = try #require(image.mips.first?.rgba)
        let base = (y * Int(image.width) + x) * 4
        return Array(data[base..<(base + 4)])
    }

    @Test func keysContainOnlyTheColoursUsedByTheIcon() throws {
        let text = TextSystem()
        let cache = text.colorIcons
        let blue = Color.rgba8(0x33, 0x66, 0xcc)
        let red = Color.rgba8(0xcc, 0x33, 0)
        let first = try #require(text.colorIcon(current, pixelSize: 16, currentColor: blue))
        #expect(try pixel(first, x: 2, y: 8) == [0x33, 0x66, 0xcc, 255])
        #expect(try pixel(first, x: 12, y: 8) == [255, 0, 0, 255])
        let near = Color(r: blue.r + 1e-7, g: blue.g, b: blue.b)
        for color in [blue, near, blue.scaleAlpha(0.3)] {
            let again = try #require(text.colorIcon(current, pixelSize: 16, currentColor: color))
            #expect(again.id == first.id)
        }
        #expect(cache.imageCount == 1)
        let other = try #require(text.colorIcon(current, pixelSize: 16, currentColor: red))
        #expect(try pixel(other, x: 2, y: 8) == [0xcc, 0x33, 0, 255])
        #expect(cache.imageCount == 2)
        let one = try #require(text.colorIcon(current, pixelSize: 16, currentColor: red, oneColor: blue))
        #expect(try pixel(one, x: 2, y: 8) == [0x33, 0x66, 0xcc, 255])
        #expect(try pixel(one, x: 12, y: 8) == [0x33, 0x66, 0xcc, 255])
        #expect(cache.imageCount == 3)
        for color in [blue, red] {
            let shape = try #require(text.colorIcon(own, pixelSize: 16, currentColor: color))
            #expect(try pixel(shape, x: 8, y: 8) == [0, 255, 0, 255])
        }
        #expect(cache.imageCount == 4)
        #expect(text.colorIcon(own, pixelSize: 16, oneColor: red) != nil)
        #expect(cache.imageCount == 5)
        #expect(cache.imageBytes > 16 * 16 * 4 * 5)
        text.releaseMasks()
        #expect(cache.imageCount == 0)
        #expect(cache.imageBytes == 0)
        #expect(text.colorIcon(own, pixelSize: 16) != nil)
    }

    @Test func failedImagesCountAgainstTheEntryCap() {
        let text = TextSystem()
        let cache = text.colorIcons
        let over = ColorIconRasterizer.maxImages + 10
        for px in 1...over {
            #expect(text.colorIcon(broken, pixelSize: px) == nil)
        }
        #expect(cache.imageBytes == 0)
        cache.beginFrame()
        #expect(cache.imageCount == over)
        #expect(text.colorIcon(broken, pixelSize: 1) == nil)
        cache.beginFrame()
        #expect(cache.imageCount == 1)
        for px in 2...10 { _ = text.colorIcon(broken, pixelSize: px) }
        cache.beginFrame()
        cache.beginFrame()
        #expect(cache.imageCount == 10)
    }
}
