#if os(macOS) || os(Windows) || os(Linux)
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Core Text reference glyph export")
struct PixelComparePositionsTests {
    @Test(arguments: [Float(1), 2]) func layoutDigestSignsExactExportedPens(_ scale: Float) throws {
        let exported = PixelCompare.exportJSON(for: .inter, scale: scale)
        let cases = try #require(exported["cases"] as? [[String: Any]])
        #expect(cases.count == PixelCompare.cases(for: .inter).count)
        var bytes: [UInt8] = []
        var count = 0
        for row in cases {
            let glyphs = try #require(row["glyphs"] as? [[Double]])
            try #require(!glyphs.isEmpty, "Missing positions in case \(String(describing: row["name"]))")
            for glyph in glyphs {
                try #require(glyph.count == 3)
                let id = try #require(UInt32(exactly: glyph[0]))
                let x = Float(glyph[1]), y = Float(glyph[2])
                #expect(x.isFinite && y.isFinite)
                for word in [id, x.bitPattern, y.bitPattern] {
                    bytes.append(contentsOf: [UInt8(truncatingIfNeeded: word), UInt8(truncatingIfNeeded: word >> 8),
                                              UInt8(truncatingIfNeeded: word >> 16), UInt8(truncatingIfNeeded: word >> 24)])
                }
                count += 1
            }
        }
        #expect(count > 100)
        let digest = try PixelCompare.layoutDigestChecked(for: .inter, scale: scale)
        #expect(digest == String(Blake3.hashHex(bytes).prefix(16)))
        #expect(PixelCompare.layoutDigest(for: .inter, scale: scale) == digest)
        #expect(JSONSerialization.isValidJSONObject(exported))
    }

    @Test func fileErrorsIdentifyTheBrokenPath() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("unreadable.png")
        let image = PixelCompareImage(width: 1, height: 1, rgb: [10, 20, 30])
        for operation in [
            { _ = try PixelCompareImage.readPNG(at: missing) },
            { try image.writePNG(to: missing) },
            { try image.writeGreenPNG(to: missing) }
        ] {
            do {
                try operation()
                Issue.record("PNG operation unexpectedly succeeded")
            } catch {
                #expect(String(describing: error).contains(missing.path))
            }
        }
    }
}
#endif
