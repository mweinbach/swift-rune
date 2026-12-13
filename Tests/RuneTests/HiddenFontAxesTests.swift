import Foundation
import Testing
@testable import Rune

@Suite("Hidden variable font axes")
struct HiddenFontAxesTests {
    static func table(_ rows: [[Int32]]) -> Data {
        var bytes = Data()
        func word(_ v: UInt16) { withUnsafeBytes(of: v.bigEndian) { bytes.append(contentsOf: $0) } }
        func fixed(_ v: Int32) { withUnsafeBytes(of: (v * 65536).bigEndian) { bytes.append(contentsOf: $0) } }
        word(1)
        word(0)
        word(16)
        word(2)
        word(4)
        word(20)
        word(UInt16(rows.count))
        word(20)
        for (tag, normal, hidden): (String, Int32, Bool) in [
            ("wght", 400, false), ("opsz", 14, false), ("YAXS", 0, true), ("GRAD", 0, true),
        ] {
            bytes.append(contentsOf: tag.utf8)
            fixed(-900)
            fixed(normal)
            fixed(900)
            word(hidden ? 1 : 0)
            word(256)
        }
        for r in rows {
            word(257)
            word(0)
            r.forEach(fixed)
        }
        return bytes
    }

    @Test func interpolatesNearestGradeAndClampsToEnds() {
        let data = Self.table([
            [400, 14, 80, 30], [400, 14, 12, 0], [500, 18, 200, 0], [700, 14, 60, 18],
        ])
        let mid = HiddenFontAxes.read(data, weight: 550)
        #expect(mid.map(\.0) == [0x59415853, 0x47524144])
        #expect(mid.map(\.1) == [36, 9])
        #expect(HiddenFontAxes.read(data, weight: 100).map(\.1) == [12])
        #expect(HiddenFontAxes.read(data, weight: 900).map(\.1) == [60, 18])
        #expect(HiddenFontAxes.read(data, weight: .nan).isEmpty)
    }

    @Test func nonDefaultVisibleAxesAndTruncatedTables() {
        let data = Self.table([[400, 8, -32, 0], [600, 8, 32, 0]])
        #expect(HiddenFontAxes.read(data, weight: 450).map(\.1) == [-16])
        #expect(HiddenFontAxes.read(data, weight: 500).isEmpty)
        for i in 0..<data.count {
            #expect(HiddenFontAxes.read(data.prefix(i), weight: 450).isEmpty)
        }
        var excessive = data
        excessive[8] = 255
        excessive[9] = 255
        #expect(HiddenFontAxes.read(excessive, weight: 450).isEmpty)
    }
}
