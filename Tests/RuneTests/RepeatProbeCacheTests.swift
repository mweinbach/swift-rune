import Testing
@testable import Rune

@Suite("Repeated max-content probes retain their prepared shape")
struct RepeatProbeCacheTests {
    private let sample = "Definite layout evicted while repeat MaxContent probe survives must still re-break without shaping from scratch."

    private func layout(_ system: TextSystem, _ width: Float?, emitGlyphs: Bool = false) -> TextLayoutBox {
        system.layoutKeyed(
            text: sample, style: TextStyle(size: 14, weight: 400, wrap: .wrap), maxWidth: width,
            pixelScale: 1, emitGlyphs: emitGlyphs
        )
    }

    // rune-text/layout/cache/shape_fallback_tests.rs
    @Test func definiteEvictionLeavesTheRepeatShapeAvailable() throws {
        let system = TextSystem()
        func makeDefinite(_ width: Float) throws -> ObjectIdentifier {
            let box = layout(system, width)
            try #require(box.shaped.lineCount > 1)
            return ObjectIdentifier(box)
        }
        _ = try makeDefinite(240)
        system.endCommit()
        let key = layout(system, nil).shapeKey
        #expect(system.cachedLayoutBox(for: key, matchingWidth: nil)?.shaped.lineCount == 1)
        #expect(system.shapedCount == 1)
        #expect(system.cachedLayoutCount == 2)
        system.endCommit()
        system.rest()
        #expect(system.cachedLayoutCount == 1)
        #expect(system.cachedShapeCount == 1)
        #expect(system.cachedLayoutBox(for: key, matchingWidth: 240) == nil)
        #expect(system.cachedLayoutBox(for: key)?.shaped.lineCount == 1)

        let before = system.rebrokenCount
        let old = try makeDefinite(180)
        #expect(system.shapedCount == 1)
        #expect(system.rebrokenCount == before + 1)
        system.endCommit()
        let current = try makeDefinite(140)
        #expect(current == old)
        #expect(system.shapedCount == 1)
        #expect(system.cachedLayoutCount == 2)
        #expect(system.cachedLayoutBox(for: key, matchingWidth: nil)?.shaped.lineCount == 1)
        #expect(system.cachedLayoutBox(for: key)?.maxWidth == 140)
        system.supersede(key)
        #expect(system.cachedLayoutCount == 0)
        #expect(system.cachedShapeCount == 0)
    }

    @Test func layoutReferencesSurviveProbesAndLineBreakChanges() {
        let system = TextSystem()
        let original = layout(system, 240, emitGlyphs: true)
        let height = original.shaped.size.y
        let revision = original.shapeRevision
        let glyphCount = original.shaped.glyphs.count
        system.endCommit()
        let probe = layout(system, nil)
        #expect(probe !== original)
        #expect(layout(system, 240) === original)
        #expect(layout(system, nil) === probe)
        system.endCommit()
        let changed = layout(system, 98)
        #expect(changed !== original)
        #expect(original.maxWidth == 240)
        #expect(original.shaped.size.y == height)
        #expect(original.shapeRevision == revision)
        #expect(original.shaped.glyphs.count == glyphCount)
        #expect(changed.shaped.size.y > height)
        #expect(probe.shaped.lineCount == 1)
        #expect(layout(system, nil) === probe)
    }

    @Test func oneShotUnconstrainedProbeCanMoveToADefiniteSlot() {
        let system = TextSystem()
        let first = ObjectIdentifier(layout(system, nil))
        let width = layout(system, 240)
        #expect(ObjectIdentifier(width) == first)
        #expect(width.shaped.lineCount > 1)
        #expect(system.cachedLayoutCount == 1)
        #expect(system.shapedCount == 1)
    }
}
