import Foundation
import Testing
import RuneRef
@testable import Rune

@Suite("Native cursor scaling, caching and ownership")
struct NativeCursorRasterTests {
    private func image(_ w: Int = 32, _ h: Int = 20, hot: SIMD2<Float> = [3, 5], crisp: Bool = false) throws -> CursorImage {
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                if x == 0 { rgba[i + 2] = 255 }
                else { rgba[i] = 255; rgba[i + 3] = 255 }
            }
        }
        return CursorImage(png: try PortablePNG.encode(width: w, height: h, rgba: rgba), hot: hot, crisp: crisp)
    }

    @Test func displayScalePreservesTransparentEdgesAndPhysicalHotspot() throws {
        let source = try image()
        let small = try CursorRaster.decode(source, scale: 1)
        #expect(small.width == 16 && small.height == 10)
        #expect(small.hot == [3, 5])
        #expect(small.rgba.count == 16 * 10 * 4)
        #expect(small.rgba[0] == 255 && small.rgba[2] == 0)
        #expect(small.rgba[3] > 0 && small.rgba[3] < 255)
        let large = try CursorRaster.decode(source, scale: 3)
        #expect(large.width == 48 && large.height == 30)
        #expect(large.hot == [9, 15])
        #expect(large.rgba[2] == 0 && large.rgba[6] == 0)
        let crisp = try CursorRaster.decode(image(crisp: true), scale: 1)
        #expect(Array(crisp.rgba.prefix(4)) == [255, 0, 0, 255])
    }

    @Test func validatesSourceSizeAndNormalizesDegenerateScales() throws {
        let source = try image(5, 3, hot: [.infinity, -.infinity])
        for scale: Float in [0, -1, .nan, .infinity] {
            let value = try CursorRaster.decode(source, scale: scale)
            #expect(value.scale == 2 && value.width == 5 && value.height == 3)
            #expect(value.hot == [4, 0])
        }
        let odd = try CursorRaster.decode(source, scale: 1)
        #expect(odd.width == 3 && odd.height == 2 && odd.hot == [2, 0])
        let tiny = try CursorRaster.decode(image(1, 1, hot: [100, .nan]), scale: 0.1)
        #expect(tiny.width == 1 && tiny.height == 1 && tiny.hot == .zero)
        let oversized = try image(257, 1)
        #expect(throws: CursorImageError.self) { try CursorRaster.decode(oversized, scale: 1) }
        #expect(throws: CursorImageError.self) { try CursorRaster.decode(source, scale: .greatestFiniteMagnitude) }
    }

    @Test func cacheUsesImageContentsScaleAndHotspotAndRetainsDecodeFailures() throws {
        let cache = CursorImageCache<Int>()
        let source = try image()
        var makes = 0
        func make(_ value: CursorRaster) -> Int { makes += 1; return value.width }
        let first = cache.get(source, scale: 2, make: make)
        let second = cache.get(try image(), scale: 2, make: make)
        #expect(first == 32 && second == 32 && makes == 1 && cache.decodes == 1)
        let smaller = cache.get(source, scale: 1, make: make)
        #expect(smaller == 16 && makes == 2 && cache.decodes == 2)
        let bad = CursorImage(png: [0, 1], hot: .zero)
        for _ in 0..<3 {
            let denied = cache.get(bad, scale: 1, make: make)
            #expect(denied == nil)
        }
        #expect(cache.decodes == 3 && makes == 2)
        #expect(cache.bytes == (32 * 20 + 16 * 10) * 4)
        _ = cache.get(try image(hot: [2, 3]), scale: 2, make: make)
        _ = cache.get(try image(crisp: true), scale: 2, make: make)
        #expect(cache.decodes == 5 && cache.count == 5 && makes == 4)
    }

    @Test func cacheEvictsByRecencyAndBytes() throws {
        let cache = CursorImageCache<Int>()
        let base = try image(2, 2)
        func lookup(_ id: Int) {
            let adjusted = CursorImage(png: base.bytes, hot: [Float(id), 1])
            _ = cache.get(adjusted, scale: 2) { _ in id }
        }
        for i in 0..<32 { lookup(i) }
        lookup(0)
        lookup(32)
        lookup(0)
        #expect(cache.decodes == 33 && cache.count == 32)
        lookup(1)
        #expect(cache.decodes == 34)
        let large = try image(256, 256, crisp: true)
        for i in 0..<3 {
            let adjusted = CursorImage(png: large.bytes, hot: [Float(i), 1], crisp: true)
            _ = cache.get(adjusted, scale: 8) { _ in i }
        }
        #expect(cache.count == 2 && cache.bytes == 8 * 1024 * 1024)
    }

    @Test func activeImageReappliesAfterScaleChangeAndReleasesTheArrowOnce() throws {
        var state = NativeCursorState()
        let custom = Cursor.image(try image())
        #expect(state.next(.pointer, active: false) == nil)
        #expect(state.next(.pointer, active: true) == .pointer)
        #expect(state.next(.pointer, active: true, scale: 1) == nil)
        #expect(state.next(custom, active: true, scale: 1) == custom)
        #expect(state.holdsImage)
        #expect(state.next(custom, active: true, scale: 1) == nil)
        #expect(state.next(custom, active: true, scale: 2) == custom)
        #expect(state.next(custom, active: false) == .default)
        #expect(!state.holdsImage)
        #expect(state.next(.wait, active: false) == nil)
        #expect(state.next(.default, active: true) == .default)
    }

    @Test func bundledCursorFallbacksAreReadyAtEachDesktopScale() throws {
        for name: Cursor in [.alias, .copy, .grab, .grabbing, .cell, .zoomIn, .zoomOut] {
            let source = try #require(Cursor.bundledImage(for: name))
            #expect(source.crisp)
            let decoded = try CursorRaster.decode(source, scale: 1.5)
            #expect(decoded.hot.x >= 0 && decoded.hot.x < decoded.width)
            #expect(decoded.hot.y >= 0 && decoded.hot.y < decoded.height)
        }
    }
}
