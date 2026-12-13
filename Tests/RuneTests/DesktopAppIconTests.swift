import Foundation
import Testing
@testable import Rune

@Suite("Application icon artwork")
struct DesktopAppIconTests {
    #if os(Windows) || os(Linux)
    @Test func eachDesktopWindowGetsDecodedLightArtworkAndBothVariantsMustDecode() throws {
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGNg+M/w/z8DAwMAD/kC/nlhB4sAAAAASUVORK5CYII="))
        let malformed = Data(png.prefix(16))
        #expect(try DesktopAppIcon.prepare(.bundle) == nil)
        #expect(throws: AppIconError.self) { try DesktopAppIcon.prepare(.image(malformed)) }
        #expect(throws: AppIconError.self) { try DesktopAppIcon.prepare(.pair(light: png, dark: malformed)) }
        #expect(throws: AppIconError.self) { try DesktopAppIcon.prepare(.pair(light: malformed, dark: png)) }
        let icon = try DesktopAppIcon.prepare(.image(png))
        let single = try #require(icon)
        #expect(try DesktopAppIcon.prepare(.pair(light: png, dark: png)) == single)
        guard case let .pixels(small, big) = single else {
            Issue.record("Expected a decoded icon for every new window")
            return
        }
        #if os(Windows)
        #expect(small.count == 32 * 32 * 4)
        #expect(Array(small.prefix(4)) == [0, 255, 0, 255])
        #else
        #expect(small.isEmpty)
        #endif
        #expect(big.count == 256 * 256 * 4)
        #expect(Array(big.prefix(4)) == [0, 255, 0, 255])
        #expect(Array(big.suffix(4)) == [0, 0, 0, 0])
    }
    #endif

    @Test func integerDownsamplingKeepsLastOddRowAndColumn() {
        for (sw, dw) in [(33, 16), (65, 32)] {
            var source = Data(count: sw * sw * 4)
            for y in 0..<sw {
                for x in 0..<sw {
                    source[(y * sw + x) * 4 + 3] = 255
                    if x == sw - 1 || y == sw - 1 { source[(y * sw + x) * 4] = 255 }
                }
            }
            let resized = IconResize.rgba(source, width: sw, height: sw, toWidth: dw, height: dw)
            #expect(resized[(dw - 1) * 4] > 0)
            #expect(resized[(dw - 1) * dw * 4] > 0)
            #expect(resized[0] == 0)
        }
    }

    @Test func integerResizeTracksThePremultipliedAreaIntegralToOneByte() {
        for (w, h, edge) in [(64, 64, 32), (128, 128, 16), (100, 80, 32), (65, 33, 16), (33, 33, 32)] {
            let src = syntheticIcon(width: w, height: h)
            let expected = areaReference(src, width: w, height: h, edge: edge)
            let got = IconResize.rgba(src, width: w, height: h, toWidth: edge, height: edge)
            let worst = zip(got, expected).map { abs(Int($0) - Int($1)) }.max() ?? 256
            #expect(got.count == expected.count)
            #expect(worst <= 1)
        }
    }

    @Test func largeAppIconSharesReductionsWithoutRoundingDrift() {
        for side in [16, 64, 256, 300, 512, 513, 600, 1024] {
            let src = syntheticIcon(width: side, height: side)
            let pair = IconResize.pair(src, width: side, height: side, small: 32, big: 256)
            #expect(pair.0 == IconResize.rgba(src, width: side, height: side, toWidth: 32, height: 32))
            #expect(pair.1 == IconResize.rgba(src, width: side, height: side, toWidth: 256, height: 256))
        }
    }

    private func syntheticIcon(width w: Int, height h: Int) -> Data {
        var bytes = Data(count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt8.self)
            for y in 0..<h {
                for x in 0..<w {
                    let hash = (UInt32(x) &* 0x9e37_79b9) ^ (UInt32(y) &* 0x85eb_ca6b)
                    let start = (y * w + x) * 4
                    pixels[start] = UInt8(x * 255 / w)
                    pixels[start + 1] = UInt8(y * 255 / h)
                    pixels[start + 2] = UInt8((hash &* 0xc2b2_ae35) >> 24)
                    switch (x / 5 + y / 3) % 4 {
                    case 0: pixels[start + 3] = 255
                    case 1: pixels[start + 3] = 0
                    case 2: pixels[start + 3] = 128
                    default: pixels[start + 3] = UInt8((x + y) * 255 / (w + h))
                    }
                }
            }
        }
        return bytes
    }

    private func areaReference(_ bytes: Data, width w: Int, height h: Int, edge: Int) -> [UInt8] {
        // Match the reference reduction sequence. For a non-integral ratio
        // a single large box cuts through cells the two-pass path first averages.
        func step(_ source: [SIMD4<Double>], _ w: Int, _ h: Int, _ dw: Int, _ dh: Int) -> [SIMD4<Double>] {
            var out: [SIMD4<Double>] = []
            for y in 0..<dh {
                let top = Double(y * h) / Double(dh), bottom = Double((y + 1) * h) / Double(dh)
                for x in 0..<dw {
                    let left = Double(x * w) / Double(dw), right = Double((x + 1) * w) / Double(dw)
                    var coverage = SIMD4<Double>.zero
                    for sy in Int(top)..<min(h, Int(ceil(bottom))) {
                        let row = min(Double(sy + 1), bottom) - max(Double(sy), top)
                        for sx in Int(left)..<min(w, Int(ceil(right))) {
                            let column = min(Double(sx + 1), right) - max(Double(sx), left)
                            coverage += source[sy * w + sx] * (row * column)
                        }
                    }
                    out.append(coverage / ((right - left) * (bottom - top)))
                }
            }
            return out
        }
        var px = stride(from: 0, to: bytes.count, by: 4).map { index -> SIMD4<Double> in
            let alpha = Double(bytes[index + 3]) / 255
            return SIMD4(Double(bytes[index]), Double(bytes[index + 1]), Double(bytes[index + 2]), 1) * alpha
        }
        var width = w, height = h
        while width >= 2 * edge, height >= 2 * edge, width.isMultiple(of: 2), height.isMultiple(of: 2) {
            px = step(px, width, height, width / 2, height / 2)
            width /= 2
            height /= 2
        }
        if width != edge || height != edge { px = step(px, width, height, edge, edge) }
        var result = [UInt8]()
        for p in px {
            let alpha = UInt8(clamping: Int((p.w * 255).rounded()))
            for c in 0..<3 {
                result.append(alpha == 0 ? 0 : UInt8(clamping: Int((p[c] / p.w).rounded())))
            }
            result.append(alpha)
        }
        return result
    }
}
