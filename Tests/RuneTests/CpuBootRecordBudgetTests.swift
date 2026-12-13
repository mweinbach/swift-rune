import Foundation
import Testing
@testable import Rune

@Suite("RCB1 recording limits")
struct CpuBootRecordBudgetTests {
    private func little(_ words: [UInt32]) -> [UInt8] {
        words.flatMap { word in withUnsafeBytes(of: word.littleEndian, Array.init) }
    }

    private func header(_ width: UInt32 = 16, _ height: UInt32 = 16) -> [UInt8] {
        Array("RCB1".utf8) + little([width, height, 0, 0, 0, Float(1).bitPattern, 1])
    }

    @Test("The frame dimension and target-byte limits apply independently")
    func frameSizes() throws {
        for (w, h): (UInt32, UInt32) in [(0, 0), (0, 16), (16, 0), (16_385, 1), (1, 16_385),
                                        (16_384, 16_384), (16_384, 4_097), (65_536, 65_536),
                                        (0x4000_0000, 1), (1, 0x4000_0000), (.max, 1), (.max, .max)] {
            let encoded = header(w, h) + little([0, 0, 0])
            #expect(CpuBootRecord.decode(encoded) == nil)
        }
        for (w, h): (UInt32, UInt32) in [(1, 1), (8_192, 8_192), (16_384, 4_096)] {
            let frame = try #require(CpuBootRecord.decode(header(w, h) + little([0, 0, 0])))
            #expect(frame.size.0 == Int(w) && frame.size.1 == Int(h))
        }
        let bytes = header() + little([0, 0, 0])
        for count in 0..<bytes.count {
            #expect(CpuBootRecord.decode(Array(bytes.prefix(count))) == nil)
        }
        #expect(CpuBootRecord.decode([0] + bytes.dropFirst()) == nil)
    }

    @Test("Inactive gaps retain page indices but malformed and oversized dimensions fail")
    func imageDimensions() throws {
        for (w, h): (UInt32, UInt32) in [(0, 1), (0, .max), (.max, 0), (16_385, 0),
                                        (16_385, 1), (1, 16_385), (16_384, 16_384),
                                        (65_536, 65_536), (0x4000_0001, 1), (.max, .max)] {
            let data = header() + little([0, 0, 1, w, h])
            #expect(CpuBootRecord.decode(data) == nil)
        }
        let rgba: [UInt8] = [110, 22, 33, 255]
        let bytes = header() + little([0, 0, 4, 0, 0, 1, 1]) + rgba + little([1_024, 0, 1, 1]) + rgba
        let recording = try #require(CpuBootRecord.decode(bytes))
        #expect(recording.images.map { $0.0 } == [0, 1, 1_024, 1])
        #expect(recording.images.map { $0.1 } == [[], rgba, [], rgba])
        #expect(try CpuBootRecord.encodeForReplay(recording.scene()) == bytes)
        #expect(CpuBootRecord.decode(Array(bytes.dropLast())) == nil)
        let invalidAfterValid = header() + little([0, 0, 2, 1, 1]) + rgba + little([65_536, 65_536])
        #expect(CpuBootRecord.decode(invalidAfterValid) == nil)
    }

    @Test("Section counts must fit the input and all limits before any copied payload is built")
    func sectionCounts() throws {
        let instance = RenderInstance(rect: [0, 0, 16, 16], fill: [1, 0, 0, 1], params: [0, KIND_RECT, 0, 1])
        let scene = CpuBootScene(instances: [instance], images: [.init(width: 1, data: [1, 2, 3, 255])],
                                 size: (16, 16))
        let encoded = try CpuBootRecord.encodeForReplay(scene)
        let restored = try #require(CpuBootRecord.decode(encoded))
        #expect(restored.instances.count == 1)
        #expect(restored.images.count == 1)
        let limited: [CpuBootRecord.Budget] = [
            .init(maxBytes: encoded.count - 1), .init(maxFrameDimension: 15), .init(maxFrameBytes: 1023),
            .init(maxInstances: 0), .init(maxImagePages: 0), .init(maxImageDimension: 0), .init(maxImageBytes: 3)
        ]
        for budget in limited {
            #expect(CpuBootRecord.decode(encoded, budget: budget) == nil)
        }
        for n: UInt32 in [.max, 0x0200_0000, 0x0200_0001, 1_000_001, 2] {
            var malformed = encoded
            malformed.replaceSubrange(32..<36, with: little([n]))
            #expect(CpuBootRecord.decode(malformed) == nil)
        }
        let raw = header() + little([1]) + [UInt8](repeating: 0, count: 128)
        #expect(CpuBootRecord.decode(raw + little([0])) == nil)
        for n: UInt32 in [.max, 1_024, 1_025, 65, 1] {
            #expect(CpuBootRecord.decode(header() + little([0, n]) + [UInt8](repeating: 0, count: 36)) == nil)
        }
        #expect(CpuBootRecord.decode(header() + little([0, 0, 257]) + [UInt8](repeating: 0, count: 257 * 8)) == nil)
        let pageBytes = GlyphAtlas.atlasSize * GlyphAtlas.atlasSize
        let glyph = header() + little([0, 1]) + [UInt8](repeating: 0x33, count: pageBytes)
        #expect(CpuBootRecord.decode(glyph) == nil)
        #expect(CpuBootRecord.decode(glyph + little([0]), budget: .init(maxGlyphPages: 0)) == nil)
        let valid = try #require(CpuBootRecord.decode(glyph + little([0])))
        #expect(valid.glyphPages.first?.count == pageBytes)
    }

    @Test("Unrepresentable row-byte counts fail safely at encode and decode")
    func overflow() {
        var budget = CpuBootRecord.Budget()
        budget.maxFrameDimension = Int.max
        budget.maxFrameBytes = Int.max
        budget.maxImageDimension = Int.max
        budget.maxImageBytes = Int.max
        #expect(!budget.acceptsFrame(width: Int.max, height: Int.max))
        #expect(budget.imageBytes(width: Int.max, height: 2) == nil)
        #expect(budget.imageBytes(width: Int.max, height: 0) == 0)
        let bad = CpuBootImage(width: Int.max, data: [1, 2, 3, 4])
        #expect(bad.height == 0)
        let scene = CpuBootScene(instances: [], images: [bad], size: (16, 16))
        #expect(CpuBootRecord.encode(scene).isEmpty)
        if let width = Int(exactly: UInt32.max) {
            let page = CpuBootImage(width: width, data: [])
            let encoded = CpuBootRecord.encode(CpuBootScene(instances: [], images: [page], size: (16, 16)))
            #expect(CpuBootRecord.decode(encoded) == nil)
        }
    }
}
