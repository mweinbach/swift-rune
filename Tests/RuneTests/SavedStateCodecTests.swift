import Testing
@testable import Rune

@Suite("Saved state bytes and integrity")
struct SavedStateCodecTests {
    @Test func wrappersAndEnvelopeLimits() throws {
        let largest = [UInt8](repeating: 0xA0, count: 256 * 1024)
        #expect(SavedState.maxBytes == largest.count)
        #expect(SavedState([])?.isEmpty == true)
        #expect(SavedState.new(largest)?.asBytes() == largest)
        let copy = try #require(SavedState(largest))
        let bytes = copy.intoBytes()
        #expect(bytes == largest)
        #expect(SavedState(largest + [0]) == nil)
        #expect(SavedStateBundle.decode([]) == nil)
        #expect(SavedStateBundle.decode(largest + [0]) == nil)
        #expect(throws: SavedStateBundle.EncodeError.oversized) {
            try SavedStateBundle(entries: [("A", largest)]).encode()
        }
        #expect(throws: SavedStateBundle.EncodeError.invalidStructure) {
            try SavedStateBundle(entries: [(String(repeating: "é", count: 129), [1])]).encode()
        }
        #expect(throws: SavedStateBundle.EncodeError.invalidStructure) {
            try SavedStateBundle(visibleStack: (0...64).map { String($0) }).encode()
        }
        #expect(throws: SavedStateBundle.EncodeError.empty) {
            try SavedStateBundle(visibleStack: ["main"]).encode()
        }
        let bytesOnly = try SavedStateBundle(visibleStack: ["root", "child"]).encode()
        #expect(SavedStateBundle.decode(bytesOnly)?.visibleStack == ["root", "child"])
    }

    @Test func stackAndKeysRoundTripWithoutNormalization() throws {
        let decomposed = "e\u{301}"
        let bundle = SavedStateBundle(
            visibleStack: ["first", "é", decomposed],
            entries: [(decomposed, [5, 1]), ("é", [3]), ("hidden", [7, 0, 255])])
        let data = try bundle.encode()
        #expect(Array(data.prefix(8)) == Array("RNSS0001".utf8))
        #expect(data[8] == UInt8(data.count - SavedStateBundle.headerLength))
        #expect(Array(data[9..<12]) == [0, 0, 0])
        var decoded = try #require(SavedStateBundle.decode(data))
        #expect(decoded.visibleStack.map { Array($0.utf8) } == bundle.visibleStack.map { Array($0.utf8) })
        #expect(decoded.take("é") == [3])
        #expect(decoded.take("é") == nil)
        #expect(decoded.take(decomposed) == [5, 1])
        #expect(decoded.take("hidden") == [7, 0, 255])
        var raw = try #require(SavedStateBundle.decode([8, 6]))
        #expect(raw.take("custom", root: true) == [8, 6])
        #expect(raw.take("custom", root: true) == nil)
    }

    @Test func rejectsTruncationTamperingAndTrailingData() throws {
        let data = try SavedStateBundle(visibleStack: ["main"], entries: [("main", [7])]).encode()
        for i in 8..<data.count {
            var modified = data
            modified[i] ^= 0x80
            #expect(SavedStateBundle.decode(modified) == nil)
            #expect(SavedStateBundle.decode(Array(data.prefix(i))) == nil)
        }
        #expect(SavedStateBundle.decode(data + [0]) == nil)
    }
}
