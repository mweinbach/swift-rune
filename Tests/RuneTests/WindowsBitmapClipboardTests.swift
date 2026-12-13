#if os(Linux) || os(Windows)
import Foundation
import Testing
import CRuneDesktopServices

@Suite("Win32 packed clipboard bitmap wire formats")
struct WindowsBitmapClipboardTests {
    private let bgra: [UInt32] = [0xFF0000, 0xFF00, 0xFF, 0xFF000000]

    private func put(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { bytes.replaceSubrange(offset..<offset + 4, with: $0) }
    }

    private func header(_ size: Int, _ width: Int32, _ height: Int32, bits: UInt8 = 32,
                        encoding: UInt32 = 3, masks: [UInt32]? = nil) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: size)
        put(&data, 0, UInt32(size))
        put(&data, 4, UInt32(bitPattern: width))
        put(&data, 8, UInt32(bitPattern: height))
        data[12] = 1
        data[14] = bits
        put(&data, 16, encoding)
        if encoding == 3 || encoding == 6 {
            let channels = masks ?? (size >= 56 || encoding == 6 ? bgra : Array(bgra.prefix(3)))
            if size == 40 { data += [UInt8](repeating: 0, count: channels.count * 4) }
            for (index, mask) in channels.enumerated() { put(&data, 40 + index * 4, mask) }
        }
        return data
    }

    private func decode(_ bytes: [UInt8], expecting status: RuneDibStatus = RUNE_DIB_DECODED,
                        width: UInt32 = 1, height: UInt32 = 1) -> [UInt8] {
        var length = 123
        var result: UnsafeMutablePointer<UInt8>?
        let got = bytes.withUnsafeBufferPointer {
            rune_dib_decode($0.baseAddress, $0.count, &result, &length)
        }
        #expect(got == status)
        guard let result else {
            #expect(length == 0)
            return []
        }
        defer { free(result) }
        #expect(length == 8 + Int(width * height * 4))
        let data = UnsafeBufferPointer(start: result, count: length)
        var expected = [UInt8](repeating: 0, count: 8)
        put(&expected, 0, width)
        put(&expected, 4, height)
        #expect(Array(data.prefix(8)) == expected)
        return Array(data.dropFirst(8))
    }

    @Test func mixedAlphaRoundTripAndRowDirections() {
        let pixels: [UInt8] = [210, 55, 87, 0, 33, 44, 55, 64, 18, 99, 7, 255, 0, 1, 2, 128]
        let bitmap: [UInt8] = [2, 0, 0, 0, 2, 0, 0, 0] + pixels
        var dib = [UInt8](repeating: 0, count: 124 + pixels.count)
        let count = dib.count
        let success = rune_dib_encode_v5(bitmap, bitmap.count, &dib, count)
        #expect(success == 1)
        #expect(decode(dib, width: 2, height: 2) == pixels)
        #expect(Array(dib[124..<128]) == [87, 55, 210, 0])
        put(&dib, 8, 2)
        #expect(decode(dib, width: 2, height: 2) == Array(pixels.suffix(8) + pixels.prefix(8)))
        var malformed = bitmap
        put(&malformed, 0, 0xFFFF_FFFF)
        let invalid = rune_dib_encode_v5(malformed, malformed.count, &dib, count)
        #expect(invalid == 0)
        let short = rune_dib_encode_v5(bitmap, bitmap.count, &dib, count - 1)
        #expect(short == 0)
    }

    @Test func implicitAlphaPaddingPalettesAndBitfields() {
        let rgb = header(40, 1, 2, bits: 24, encoding: 0) + [0, 0, 255, 77, 0, 255, 0, 88]
        #expect(decode(rgb, height: 2) == [0, 255, 0, 255, 255, 0, 0, 255])
        #expect(decode(header(40, 1, 1, encoding: 0) + [1, 2, 3, 7]) == [3, 2, 1, 255])
        var explicit = header(56, 1, 1, encoding: 0)
        put(&explicit, 52, 0xFF00_0000)
        #expect(decode(explicit + [1, 2, 3, 7]) == [3, 2, 1, 7])
        var palette = header(40, 1, 1, bits: 16, encoding: 0)
        put(&palette, 32, 1)
        #expect(decode(palette + [1, 2, 3, 4, 0xE0, 0x7F, 0, 0]) == [255, 255, 0, 255])
        for size in [40, 52, 56, 108, 124] {
            let rgb565 = header(size, 1, -1, bits: 16, masks: [0xF800, 0x07E0, 0x001F])
            #expect(decode(rgb565 + [0, 0xFC, 88, 77]) == [255, 130, 0, 255])
        }
        for size in [40, 56, 108, 124] {
            let argb = header(size, 1, -1, bits: 16, encoding: 6, masks: [0xF00, 0xF0, 0xF, 0xF000])
            #expect(decode(argb + [0xF3, 0x81, 88, 77]) == [17, 255, 51, 136])
            let rgba = header(size, 1, -1, encoding: 6, masks: [255, 0xFF00, 0xFF0000, 0xFF000000])
            #expect(decode(rgba + [1, 2, 3, 4]) == [1, 2, 3, 4])
        }
    }

    @Test func gdiDuplicateMasksOrCoincidentallyMatchingPixels() {
        for size in [108, 124] {
            let raw = header(size, 3, -1)
            let duplicate = Array(raw[40..<52])
            let pixels: [UInt8] = [255, 0, 0, 0, 0, 255, 0, 0, 0, 0, 255, 0]
            #expect(decode(raw + duplicate, width: 3) == pixels)
            #expect(decode(raw + duplicate + pixels, width: 3) == duplicate)
        }
    }

    @Test func embeddedOrLinkedColorProfileBeforeOrAfterPixels() {
        let profile = [UInt8](repeating: 0x55, count: 32)
        for tag: UInt32 in [0x4D42_4544, 0x4C49_4E4B] {
            var raw = header(124, 3, -1)
            put(&raw, 56, tag)
            put(&raw, 116, UInt32(profile.count))
            let duplicate = Array(raw[40..<52])
            let pixels: [UInt8] = [255, 0, 0, 0, 0, 255, 0, 0, 0, 0, 255, 0]
            put(&raw, 112, 136)
            #expect(decode(raw + duplicate + profile, width: 3) == pixels)
            #expect(decode(raw + duplicate + profile + [0, 0, 0, 0], width: 3) == pixels)
            #expect(decode(raw + duplicate + profile + pixels, width: 3) == duplicate)
            put(&raw, 112, 124)
            #expect(decode(raw + profile + pixels, width: 3) == duplicate)
            put(&raw, 112, 148)
            #expect(decode(raw + duplicate + pixels + profile, width: 3) == duplicate)
            put(&raw, 112, 140)
            put(&raw, 4, 4)
            let bgraPixels = duplicate + [40, 50, 60, 210]
            #expect(decode(raw + bgraPixels + profile, width: 4) == pixels + [60, 50, 40, 210])
        }
    }

    @Test func malformedAndTruncatedBitmapsDoNotFallBack() {
        let image = header(124, 2, -1) + [UInt8](repeating: 0, count: 8)
        for length in 0..<image.count {
            _ = decode(Array(image.prefix(length)), expecting: RUNE_DIB_INVALID)
        }
        for invalid: (Int32, Int32) in [(0, 1), (-1, 1), (1, 0), (.max, .min), (10_000, 10_000)] {
            _ = decode(header(40, invalid.0, invalid.1), expecting: RUNE_DIB_INVALID)
        }
        let masks: [[UInt32]] = [[0, 0xFF00, 255, 0], [0xFF0000, 0, 255, 0], [0xFF0000, 0xFF00, 0, 0],
                                 [0xFF0000, 0xFF0000, 255, 0], [0xFF0000, 0xFF00, 0xFF00, 0],
                                 [0xFF0000, 0xFF00, 255, 0x800000], [0xF0000F, 0xFF00, 0xF0, 0]]
        for invalid in masks {
            _ = decode(header(124, 1, 1, masks: invalid) + [0, 0, 0, 0], expecting: RUNE_DIB_INVALID)
        }
        _ = decode(header(124, 1, 1, bits: 16, masks: [0x10000, 0x07E0, 31]) + [0, 0, 0, 0], expecting: RUNE_DIB_INVALID)
        for (start, length, colors): (UInt32, UInt32, UInt32) in
            [(80, 16, 0), (123, 4, 0), (.max, 16, 0), (124, .max, 0), (124, 200, 0), (124, 8, 2), (126, 4, 0), (124, 1, .max)] {
            var raw = header(124, 1, -1)
            put(&raw, 32, colors)
            put(&raw, 56, 0x4D42_4544)
            put(&raw, 112, start)
            put(&raw, 116, length)
            _ = decode(raw + [UInt8](repeating: 0, count: 8), expecting: RUNE_DIB_INVALID)
        }
    }

    @Test func legacyFormatFallbackRequiresValidDimensions() {
        _ = decode(header(40, 64, 64, bits: 8, encoding: 0), expecting: RUNE_DIB_UNSUPPORTED)
        _ = decode(header(40, 64, 64, bits: 4, encoding: 2), expecting: RUNE_DIB_UNSUPPORTED)
        _ = decode([12, 0, 0, 0, 8, 0, 8, 0, 1, 0, 8, 0], expecting: RUNE_DIB_UNSUPPORTED)
        _ = decode(header(40, 10_000, 10_000, bits: 8, encoding: 1), expecting: RUNE_DIB_INVALID)
        _ = decode(header(40, 1, .min, bits: 8, encoding: 0), expecting: RUNE_DIB_INVALID)
    }
}
#endif
