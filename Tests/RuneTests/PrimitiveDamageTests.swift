import Testing
import RuneRef
@testable import Rune

@Suite("Dense primitive and retained-frame damage")
struct PrimitiveDamageTests {
    private let size: (UInt32, UInt32) = (1600, 1000)

    private func band(y: Float, base: Int) -> [RenderInstance] {
        (0..<600).map { i in
            RenderInstance(rect: SIMD4(40 + Float(i) * 2, y, 2, 54),
                           fill: SIMD4(Float(base + i) / 4096, 0, 0, 1),
                           params: SIMD4(0, KIND_TRIANGLE, 0, 0))
        }
    }

    @Test("Disjoint additions, removals and recolors cover both bands without repainting the middle")
    func bands() {
        let old = band(y: 32, base: 0) + band(y: 860, base: 700)
        let new = band(y: 32, base: 1400) + band(y: 860, base: 2100)
        var scratch = FrameDamageScratch()
        for (a, b) in [([], new), (old, []), (old, new)] {
            let result = FrameDamage.changed(oldFull: a, newFull: b, size: size, scratch: &scratch)
            #expect(result == .rects([SIMD4(38, 30, 1242, 88), SIMD4(38, 858, 1242, 916)]))
        }
        for kind in [KIND_EFFECT, KIND_BACKDROP_BLUR, KIND_LAYER, Float.nan, 21] {
            let hazard = RenderInstance(params: SIMD4(0, kind, 0, 1))
            #expect(FrameDamage.changed(oldFull: [], newFull: new + [hazard], size: size, scratch: &scratch) == .all)
        }
        let bad = RenderInstance(rect: SIMD4(0, .infinity, 1, 1))
        #expect(FrameDamage.changed(oldFull: old + [bad], newFull: [], size: size, scratch: &scratch) == .all)
    }

    @Test("A bounded set of disjoint scissors covers every dirty pixel")
    func multipleTiles() {
        let full = FrameDamage.clipBounds(SIMD4(0, 0, 1e12, 1e12), size: (.max, .max))
        #expect(full == SIMD4<UInt32>(0, 0, .max, .max))
        #expect(FrameDamage.gatherRects([.zero, SIMD4(10, 20, 9, 35)]) == [])
        let tiles: [SIMD4<UInt32>] = (0..<12).map { i in
            let x = UInt32(i % 4) * 400 + 40
            let y = UInt32(i / 4) * 420 + 40
            return SIMD4(x, y, x + 80, y + 40)
        }
        let merged = FrameDamage.gatherRects(tiles)
        #expect(merged.count == 8)
        for tile in tiles {
            #expect(merged.contains { FrameDamage.intersectRect(tile, $0) == tile })
        }
        for i in merged.indices {
            for j in merged.indices where i < j {
                #expect(FrameDamage.intersectRect(merged[i], merged[j]) == nil)
            }
        }
    }

    @Test("Dirty glyph rows and changed fade stops cancel patches on a transparent canvas")
    func retainedInvalidation() {
        var d = FrameDamage()
        let box = RenderInstance(rect: SIMD4(30, 10, 60, 10))
        let glyph = RenderInstance(rect: SIMD4(300, 200, 20, 18), params: SIMD4(0, KIND_GLYPH, 0, 0))
        let frame = [box, glyph]
        _ = d.plan(instances: frame, size: size, clear: .zero, swap: 1)
        var moved = frame
        moved[0].rect.x += 4
        let dirty = FrameDamageGlyphAtlas(dirtyRows: true)
        if case .success = d.canPatchLoop(instances: moved, patched: [0], size: size,
                                          clear: .zero, swap: 1, atlas: dirty) {
            Issue.record("dirty atlas rows cannot be patched")
        }
        #expect(d.plan(instances: moved, size: size, clear: .zero, swap: 1, atlas: dirty) == .all("glyph atlas"))
        #expect(d.plan(instances: moved, size: size, clear: .zero, swap: 1,
                       fadeStops: SIMD2(1, 0)) == .all("fade stops"))
        moved[1].uv.x += 1
        guard case .part = d.plan(instances: moved, size: size, clear: .zero, swap: 1,
                                  atlas: dirty, fadeStops: SIMD2(1, 0)) else {
            Issue.record("a fully covered glyph can be redrawn locally")
            return
        }
    }

    @Test("Degenerate clips are empty before rounding and NaN corners do not enter the packed ABI")
    func clips() {
        var inst = RenderInstance(rect: SIMD4(0, 0, 100, 100), clip: SIMD4(10.5, 5, 10.5, 20))
        #expect(inst.pixelBounds(width: 100, height: 100) == .zero)
        #expect(CpuBootShade.Clip.of(inst).alpha(SIMD2(10.5, 10.5)) == 0)
        #expect(CpuBootBackdrop.bounds(inst, viewport: (100, 100)) == .zero)
        #expect(FrameDamage.instanceBounds(inst, size: size) == nil)
        inst.clip.z = 10.75
        #expect(CpuBootShade.Clip.of(inst).alpha(SIMD2(10.5, 10.5)) > 0)

        let clip = SIMD4<Float>(0, 0, 40, 40)
        let radii = SIMD4<Float>(.nan, -8, -.infinity, -4.5)
        let packed = packClipRadii(clip: clip, radii: radii)
        #expect(unpackClipRadii(packed) == SIMD4(0, -8, -20, -4.5))
        #expect(OraclePrimitive.packClipRadii(clip: [0, 0, 40, 40], radii: [.nan, -8, -.infinity, -4.5]) == packed)
        #expect(packClipRadii(clip: SIMD4(0, .nan, 40, 40), radii: radii) == 0)
    }
}
