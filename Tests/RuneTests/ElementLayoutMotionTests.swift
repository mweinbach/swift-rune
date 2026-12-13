import Testing
@testable import Rune

@Suite("Element layout and motion setters")
struct ElementLayoutMotionTests {
    @Test func copiedAndMutatingSettersResolveIdentically() {
        var value: El<Void> = el()
        let original = value
        value.setW(123)
        value.setH(34)
        let fixed = original.size(123, 34)
        #expect(value.layout.width == fixed.layout.width)
        #expect(value.layout.height == fixed.layout.height)
        value.setSize(321, 65)
        #expect(value.layout.width == .points(321))
        #expect(value.layout.height == .points(65))
        value.setWFrac(0.25)
        value.setHFrac(0.75)
        value.setAspectRatio(1.5)
        let fractional = original.wFrac(0.25).hFrac(0.75).aspectRatio(1.5)
        #expect(value.layout.width == fractional.layout.width)
        #expect(value.layout.height == fractional.layout.height)
        #expect(value.layout.aspectRatio == fractional.layout.aspectRatio)
        value.setAspectRatio(.infinity)
        #expect(value.layout.aspectRatio == nil)
        value.setHidden(true)
        #expect(value.layout.displayNone)
        #expect(!original.layout.displayNone && original.layout.aspectRatio == nil)
    }

    @Test func nonfiniteOffsetsAreCleanedOneComponentAtATime() {
        let root: El<Void> = el()
        #expect(root.offset(.nan, 4).offset == Vec2(0, 4))
        #expect(root.offset(-8, -.infinity).offset == Vec2(-8, 0))
        let authored = root.motionBlur(.velocity(12, 4))
        #expect(authored.motionBlur != nil)
        #expect(authored.clearMotionBlur().motionBlur == nil)
        #expect(root.clearMotionBlur()._cold == nil)
    }

    @Test func intentsPreserveUnknownBitsAndCompose() {
        let intent = MotionIntent.fromBits(0x8000).union(.kick)
        #expect(intent.contains(.bounce) && intent.contains(.impulse))
        #expect(intent.bits() == 0x800F)
        #expect(MotionIntent.typing.contains([.step, .cut]))
    }
}
