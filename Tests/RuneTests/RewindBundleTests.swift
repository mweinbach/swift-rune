import Foundation
import Testing
@testable import Rune

@Suite("Rewind selection export")
struct RewindBundleTests {
    private func temporary() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rune-clip-\(UUID().uuidString)")
    }

    @Test func exactSubpixelsAndUnicodeRoundTripWithoutSparseRowLeakage() throws {
        let label = "A\"\\/\t\n\u{1f} 窗🪟"
        let spot = RewindElementSnapshot(key: label, rect: .fromXYWH(0.0000625, 7, 2, 4), opacity: 0.456789)
        let a = RewindElementSnapshot(key: "A", rect: .fromXYWH(0, 4, 28, 8), opacity: 1)
        let clip = RewindClip(frames: [
            .init(index: 0, timeSeconds: 12, elements: [a, spot]),
            .init(index: 1, timeSeconds: 12.02, elements: [a, spot]),
            .init(index: 2, timeSeconds: 12.04, elements: [a]),
            .init(index: 3, timeSeconds: 12.06, elements: [a]),
            .init(index: 4, timeSeconds: 12.08, elements: [a, spot]),
        ], viewport: Vec2(64, 32))
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = try clip.writeBundle(to: dir, range: 1..<5, note: " one\nsecond ")
        #expect(bundle.summary.contains("> one\n> second"))
        let input = try Data(contentsOf: dir.appendingPathComponent("trace.jsonl"))
        let rows = try input.split(separator: 10).map { line in
            try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        }
        #expect(rows.count == 5)
        let meta = try #require(rows[1]["m"] as? [[String: Any]])
        #expect(meta.last?["nm"] as? String == label)
        let initial = try #require(rows[1]["e"] as? [[NSNumber]])
        #expect(initial[1][1].floatValue == 0.0000625)
        #expect(initial[1][5].floatValue == 0.456789)
        #expect(rows[2]["g"] as? [Int] == [2])
        #expect(rows[2]["m"] == nil && rows[2]["e"] == nil)
        #expect(rows[3].keys.sorted() == ["n", "t"])
        #expect(rows[4]["m"] == nil && rows[4]["g"] == nil)
        #expect((rows[4]["e"] as? [[NSNumber]])?.count == 1)
    }

    @Test func equalActivitySelectsTheEarliestTwelveAndPeaksFollowFirstChanges() throws {
        var frames: [RewindFrame] = []
        for k in 0...20 {
            var elements: [RewindElementSnapshot] = []
            for i in 0..<14 {
                let x = i == 0 ? max(k - 1, 0) : k
                elements.append(.init(key: "dot-\(i)", rect: .fromXYWH(Float(x), Float(i), 8, 6), opacity: 1))
            }
            frames.append(.init(index: k, timeSeconds: Double(k) / 60, elements: elements))
        }
        let clip = RewindClip(frames: frames, viewport: Vec2(80, 40))
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = try clip.writeBundle(to: dir, range: 1..<21)
        let summary = bundle.summary
        let top = try #require(summary.components(separatedBy: "## Moved most\n\n").last)
            .components(separatedBy: "\n\n").first ?? ""
        #expect(top.split(separator: "\n").count == 12)
        #expect(top.hasPrefix("- dot-1 "))
        #expect(!top.contains("- dot-0 "))
        let picked = (1...12).map(String.init).joined(separator: ", ")
        #expect(summary.contains("frames \(picked) drawn"))
    }
}
