import CRuneBrotli
import Testing

@Suite("Brotli font streams")
struct BrotliTests {
    // "Rune" repeated 1000 times, compressed with the reference encoder at quality 11.
    private let compressed: [UInt8] = [
        27, 159, 15, 248, 165, 165, 202, 220, 234, 196, 105, 1, 128, 213, 1, 0, 39,
    ]

    private func decode(_ stream: [UInt8], count: Int) -> [UInt8]? {
        var output = [UInt8](repeating: 0xAF, count: count + 2)
        let result = stream.withUnsafeBufferPointer { data in
            output.withUnsafeMutableBufferPointer { buffer in
                rune_brotli_decode(
                    data.baseAddress, data.count, buffer.baseAddress?.advanced(by: 1), count
                )
            }
        }
        #expect(output.first == 0xAF && output.last == 0xAF)
        return result == 1 ? Array(output.dropFirst().dropLast()) : nil
    }

    @Test func decodesOnlyCompleteStreamsOfTheDeclaredSize() {
        #expect(decode(compressed, count: 4000) == Array(String(repeating: "Rune", count: 1000).utf8))
        #expect(decode(compressed, count: 3999) == nil)
        #expect(decode(compressed, count: 4001) == nil)
        #expect(decode(Array(compressed.dropLast()), count: 4000) == nil)
        #expect(decode(compressed + [0], count: 4000) == nil)
        #expect(decode([], count: 0) == nil)
    }

    @Test func distinguishesMalformedStreamsFromIncorrectTableSizes() {
        var output = [UInt8](repeating: 0, count: 4001)
        for (limit, status, count) in [(0, 2, 1), (3990, 2, 3991), (4000, 1, 4000), (4001, 2, 4000)] {
            var written = -1
            let result = rune_brotli_decode_sized(compressed, compressed.count, &output, limit, &written)
            #expect(result == Int32(status))
            #expect(written == count)
        }
        var written = -1
        let result = rune_brotli_decode_sized(compressed, compressed.count - 1, &output, 4000, &written)
        #expect(result == 0)
        #expect(written == 0)
    }

    @Test func emptyStreamAndMissingBuffers() {
        #expect(rune_brotli_decode([59], 1, nil, 0) == 1)
        #expect(rune_brotli_decode([59], 1, nil, 1) == 0)
        #expect(rune_brotli_decode(nil, 1, nil, 0) == 0)
        #expect(rune_brotli_decode(nil, 0, nil, 0) == 0)
    }
}
