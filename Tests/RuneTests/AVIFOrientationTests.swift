import Foundation
import Testing
@testable import Rune

@Suite("AVIF primary item transform properties")
struct AVIFOrientationTests {
    private func be<T: FixedWidthInteger>(_ n: T) -> [UInt8] {
        withUnsafeBytes(of: n.bigEndian) { Array($0) }
    }

    private func box(_ name: String, _ bytes: [UInt8], wide: Bool = false) -> [UInt8] {
        var result = be(UInt32(wide ? 1 : 8 + bytes.count)) + name.utf8
        if wide { result += be(UInt64(16 + bytes.count)) }
        return result + bytes
    }

    private let full: [UInt8] = [0, 0, 0, 0]

    private func metadata(_ entries: [(String, [UInt8])], references: [UInt8]? = nil) -> [UInt8] {
        let pitm = box("pitm", full + [0, 1])
        let props = box("ipco", entries.flatMap { box($0.0, $0.1) })
        let refs = references ?? entries.indices.map { UInt8($0 + 1) }
        let ipma = box("ipma", full + be(UInt32(1)) + [0, 1, UInt8(refs.count)] + refs)
        return box("meta", full + pitm + box("iprp", props + ipma))
    }

    @Test func quarterTurnsAndMirrorAxesRespectIPMAOrder() throws {
        for angle: UInt8 in 0...3 {
            let op = try #require(AvifLimits.orientation(metadata([("irot", [angle | 0xfc])])))
            #expect(op.clockwise == (4 - Int(angle)) % 4)
            #expect(op.uprightSize([7, 4]) == (angle % 2 == 0 ? [7, 4] : [4, 7]))
            #expect(!op.mirrored)
        }
        #expect(AvifLimits.orientation(metadata([("imir", [0])]))?.code == 4)
        #expect(AvifLimits.orientation(metadata([("imir", [1])]))?.code == 2)
        let values: [(String, [UInt8])] = [("irot", [1]), ("imir", [1])]
        #expect(AvifLimits.orientation(metadata(values))?.code == 7)
        #expect(AvifLimits.orientation(metadata(values, references: [0x82, 0x81]))?.code == 5)
        #expect(AvifLimits.orientation(metadata(values, references: [0, 99]))?.code == 1)
        let all: [(String, UInt8, UInt8)] = [("irot", 0, 1), ("irot", 1, 8), ("irot", 2, 3),
                                              ("irot", 3, 6), ("imir", 0, 4), ("imir", 1, 2)]
        let pixels = Array(UInt8(0)..<24)
        for first in all {
            for second in all {
                let transforms = [(first.0, [first.1]), (second.0, [second.1])]
                let composed = try #require(AvifLimits.orientation(metadata(transforms)))
                let a = try RasterDecodePlan.applyOrientation(width: 3, height: 2, rgba: pixels, orientation: first.2)
                let b = try RasterDecodePlan.applyOrientation(width: a.width, height: a.height, rgba: a.rgba,
                                                             orientation: second.2)
                let actual = try RasterDecodePlan.applyOrientation(width: 3, height: 2, rgba: pixels,
                                                                  orientation: composed.code)
                #expect(actual.width == b.width && actual.height == b.height)
                #expect(actual.rgba == b.rgba)
            }
        }
    }

    @Test func wideIDsAndIndicesAndMultipleAssociationTables() {
        let id = be(UInt32(0x1234_5678))
        let primary = box("pitm", [1, 0, 0, 0] + id, wide: true)
        var table = (0..<128).flatMap { _ in box("free", []) }
        table += box("irot", [1], wide: true)
        table += box("imir", [1])
        func associations(_ id: [UInt8], _ index: UInt16) -> [UInt8] {
            box("ipma", [1, 0, 0, 1] + be(UInt32(1)) + id + [1] + be(index | 0x8000), wide: true)
        }
        var children = associations(id, 129)
        children += associations(be(UInt32(77)), 129)
        children += box("ipco", table, wide: true)
        children += associations(id, 130)
        let bytes = box("meta", full + box("iprp", children, wide: true) + primary, wide: true)
        #expect(AvifLimits.orientation(bytes)?.code == 7)
        let oversized = box("meta", full + primary + box("iprp", box("ipco", table) + box("ipco", [])))
        #expect(AvifLimits.orientation(oversized) == nil)
    }

    @Test func boundedMalformedAndZeroSizeBoxes() throws {
        let valid = metadata([("irot", [1])])
        for n in 0..<valid.count { #expect(AvifLimits.orientation(Array(valid.prefix(n))) == nil) }
        var toEnd = valid
        toEnd.replaceSubrange(0..<4, with: be(UInt32(0)))
        #expect(AvifLimits.orientation(toEnd)?.code == 8)
        #expect(AvifLimits.orientation(valid + valid) == nil)
        #expect(AvifLimits.orientation(metadata([("imir", [])])) == nil)
        #expect(AvifLimits.orientation(metadata([("irot", [1, 2])])) == nil)
        #expect(AvifLimits.orientation(box("uuid", []) + valid) == nil)
        #expect(AvifLimits.orientation(be(UInt32(1)) + "meta".utf8 + be(UInt64.max)) == nil)
        #expect(AvifLimits.orientation(box("meta", full + box("iprp", box("iprp", valid)))) == nil)
        let many = (0..<4096).flatMap { _ in box("free", []) }
        #expect(AvifLimits.orientation(many + valid) == nil)
        let assocs = (0..<17).flatMap { _ in [UInt8](arrayLiteral: 0, 1, 255) + [UInt8](repeating: 1, count: 255) }
        let ipma = box("ipma", full + be(UInt32(17)) + assocs)
        let props = box("iprp", box("ipco", box("irot", [2])) + ipma)
        #expect(AvifLimits.orientation(box("meta", full + box("pitm", full + [0, 1]) + props)) == nil)
    }

    // Add primary item properties to the existing 4×2 alpha-ramp AVIF, extending
    // the outer boxes and both mdat extents (the alpha item has its own extent).
    private func fixture(_ transforms: [(String, UInt8)]) throws -> Data {
        var bytes = Array(try #require(Data(base64Encoded: ModernImageCodecTests.alphaAVIF)))
        func add(_ offset: Int, _ value: Int) {
            let prior = bytes[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            bytes.replaceSubrange(offset..<(offset + 4), with: be(prior + UInt32(value)))
        }
        let props = transforms.flatMap { box($0.0, [$0.1]) }
        let refs = transforms.indices.map { UInt8(9 + $0) | 128 }
        for pos in [32, 127, 141, 241] { add(pos, props.count + refs.count) }
        add(249, props.count)
        add(426, refs.count)
        bytes[444] += UInt8(refs.count)
        bytes.insert(contentsOf: refs, at: 449)
        bytes.insert(contentsOf: props, at: 426)
        return Data(bytes)
    }

    @Test func primaryTransformIsReportedWithoutADecoder() throws {
        for angle: UInt8 in 0...3 {
            let data = try fixture([("irot", angle), ("imir", 0)])
            let info = try probeRaster(data)
            #expect(try probeRasterWithFormat(data).format == .avif)
            #expect(info.encodedSize == [4, 2])
            #expect(info.uprightSize == (angle % 2 == 1 ? [2, 4] : [4, 2]))
        }
    }

    #if canImport(CRuneDesktopImages) && !os(macOS)
    @Test(.enabled(if: ModernImageCodec.avif.hasSystemDecoder))
    func realAVIFUprightPixelsAndScaledDecode() throws {
        let original = try DecodedImage.decode(data: fixture([]))
        let pixels = Array(original.frames[0].rgba)
        let cases: [([(String, UInt8)], UInt8)] = [
            ([("irot", 1)], 8), ([("irot", 2)], 3), ([("irot", 3)], 6),
            ([("imir", 0)], 4), ([("imir", 1)], 2),
            ([("irot", 1), ("imir", 1)], 7), ([("imir", 1), ("irot", 1)], 5)
        ]
        for (operations, code) in cases {
            let data = try fixture(operations)
            let decoded = try DecodedImage.decode(data: data)
            let expected = try RasterDecodePlan.applyOrientation(width: 4, height: 2, rgba: pixels, orientation: code)
            #expect(decoded.width == expected.width && decoded.height == expected.height)
            #expect(Array(decoded.frames[0].rgba) == expected.rgba)
            let crop = expected.width == 2
                ? Array(expected.rgba[8..<24])
                : Array(expected.rgba[4..<12]) + Array(expected.rgba[20..<28])
            #expect(try rasterRGBACover(data, px: 2) == crop)
            let scaled = try DecodedImage.decode(data: data, maxDimension: 2)
            #expect(scaled.width == expected.width / 2 && scaled.height == expected.height / 2)
            let (_, _, small) = try LinearMipGenerator.downsampleRGBATo(
                width: expected.width, height: expected.height, bytes: expected.rgba,
                targetWidth: expected.width / 2, targetHeight: expected.height / 2
            )
            #expect(Array(scaled.frames[0].rgba) == small)
        }
    }
    #endif
}
