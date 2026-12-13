import RuneRef
import Testing
@testable import Rune

@Suite("Effect slots shared by scaled and compositor paints")
struct ScaledEffectSlotTests {
    @Test func slotsRetainOriginalGeometryAndZeroMarks() throws {
        let authored = EffectSlot(index: 0, mark: 0xa5b6_cd77, data: SIMD4(1, 2, 3, 4),
                                  rect: SIMD4(4, 8, 12, 16), scale: 2.5, opacity: 0.65,
                                  slant: -0.4, bleed: 3, backdrop: true)
        #expect(authored.instance.effectMarkValue() == 0xa5b6_cd77)
        #expect(authored.instance.effectSlant == -0.4)
        var instance = authored.instance
        instance.clip = SIMD4(1, 2, 20, 30)
        let zero = EffectSlot(index: 1, mark: 0).instance
        let instances = [RenderInstance(), zero, instance, instance]
        let packed = effectSlotsIn(instances)
        #expect(packed.map(\.mark) == [0, 0xa5b6_cd77, 0xa5b6_cd77])
        let frame = RenderFrame(width: 20, height: 60, srgbBlend: true, instances: instances,
                                marks: [31, 0, 88, 88], fadeStops: SIMD2(0.2, 0.8))
        let paint = ScaledPaint(frame: frame, scale: 2.5)
        #expect(paint.size.width == 20 && paint.size.height == 60)
        #expect(paint.fadeStops == frame.fadeStops && paint.srgbBlend)
        #expect(paint.instanceRange() == 0..<4)
        #expect(paint.effectSlots().map(\.index) == [1, 2, 3])
        #expect(paint.effectSlots().map(\.mark) == [0, 88, 88])
        let first = try #require(paint.effectSlot(mark: 88))
        #expect(first.index == 2)
        #expect(first.instance == instance)
        #expect(first.opacity == 0.65 && first.scale == 2.5)
        #expect(first.slant == -0.4 && first.bleed == 3 && first.backdrop)
        #expect(first.data == SIMD4(1, 2, 3, 4))
        #expect(first.rect == SIMD4(4, 8, 12, 16))
        #expect(paint.effectSlot(mark: 31) == nil)
    }

    @Test func malformedPackedMarksAreSaturatedWithoutTrapping() {
        let instance = RenderInstance(border: SIMD4(.infinity, -.infinity, 0, 0),
                                      params: SIMD4(0, KIND_EFFECT, 0, 1))
        #expect(instance.effectMarkValue() == 0xffff)
        var invalid = instance
        invalid.border = SIMD4(.nan, Float.greatestFiniteMagnitude, 0, 0)
        #expect(invalid.effectMarkValue() == 0xffff0000)
    }
}
