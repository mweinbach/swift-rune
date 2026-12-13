import Testing
import RuneRef

struct Blake3BufferTests {
    @Test func chunkBoundariesDoNotChangeTheDigest() {
        let input = (0..<4617).map { UInt8(truncatingIfNeeded: $0 * 37) }
        let digest = Blake3.hash(input)
        for size in [1, 7, 63, 64, 65, 1023, 1024, 1025, 2048, input.count] {
            var chunks = [[UInt8]()]
            for start in stride(from: 0, to: input.count, by: size) {
                chunks.append(Array(input[start..<min(input.count, start + size)]))
                chunks.append([])
            }
            #expect(Blake3.hash(chunks: chunks) == digest)
        }
        #expect(Blake3.hashHex(chunks: [[], []]) == "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
    }
}
