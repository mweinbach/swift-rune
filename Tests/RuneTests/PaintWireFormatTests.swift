import Testing
@testable import Rune

@Suite("Portable shader paint words")
struct PaintWireFormatTests {
    @Test("The common paint payload and the Swift projection extension share their prefix")
    func wireLayout() throws {
        #expect(MemoryLayout<PaintGlobals>.size == 32)
        #expect(MemoryLayout<RenderGlobals>.offset(of: \.projection) == 32)
        #expect(MemoryLayout<RenderInstance>.size == 128)
        let bases = [
            MemoryLayout<RenderInstance>.offset(of: \.rect), MemoryLayout<RenderInstance>.offset(of: \.radii),
            MemoryLayout<RenderInstance>.offset(of: \.fill), MemoryLayout<RenderInstance>.offset(of: \.border),
            MemoryLayout<RenderInstance>.offset(of: \.params), MemoryLayout<RenderInstance>.offset(of: \.uv),
            MemoryLayout<RenderInstance>.offset(of: \.clip), MemoryLayout<RenderInstance>.offset(of: \.fade)
        ]
        let words = [InstanceWord.rect, InstanceWord.radii, InstanceWord.fill.lowerBound, InstanceWord.border.lowerBound,
                     InstanceWord.params, InstanceWord.uv, InstanceWord.clip, InstanceWord.fade]
        #expect(bases == words.map { $0 * 4 })
        var globals = RenderGlobals(projection: [1, 2, 3, 4])
        let compact = PaintGlobals(viewport: [1, 2], pad: [3, 4], flags: [5, 6, 7, 8])
        globals.paintGlobals = compact
        #expect(globals.paintGlobals == compact && globals.projection == SIMD4(1, 2, 3, 4))
    }

    @Test("Scalar half conversion round-trips all encodings and rounds midpoints to even")
    func binary16() {
        for bits in UInt16.min...UInt16.max {
            let nan = bits & 0x7fff > 0x7c00
            let expected = nan ? bits | 0x0200 : bits
            let decoded = f16BitsToF32(bits)
            if f32ToF16Bits(decoded) != expected {
                Issue.record("Half round trip failed at \(bits)")
                return
            }
            if bits < 0x7bff {
                let midpoint = (decoded + f16BitsToF32(bits + 1)) * 0.5
                let even = bits + (bits & 1)
                if f32ToF16Bits(midpoint) != even || f32ToF16Bits(midpoint.nextDown) != bits
                    || f32ToF16Bits(midpoint.nextUp) != bits + 1
                    || f32ToF16Bits(-midpoint) != even | 0x8000 {
                    Issue.record("Incorrect half rounding above \(bits)")
                    return
                }
            }
        }
        #expect(f32ToF16Bits(Float(bitPattern: 0x7f80_0001)) == 0x7e00)
        #expect(f32ToF16Bits(Float(bitPattern: 0xff80_0001)) == 0xfe00)
        #expect(f32ToF16Bits(65520) == 0x7c00)
        #expect(f32ToF16Bits(65519) == 0x7bff)
    }

    @Test("Explicit stops share a word with saturated edge distances")
    func stopBits() {
        let packed = packFade(
            width: [20, -10, STOP_FADE_BIAS + 20, 0],
            origin: [-10, .nan, 150, 140], clip: [0, 0, 100, 100]
        )
        #expect(packed.z == 0x00ff_0040)
        let decoded = unpackFade(packed)
        #expect(decoded.width == SIMD4(20, -10, 20, 0))
        #expect(decoded.offset == SIMD4(64 / Float(127), 0, 1, 0))
        #expect(packed.w == 0)
    }

    @Test("Signed mixed corner packing sanitizes invalid extents, infinities and NaN")
    func clipPacking() {
        let clip = SIMD4<Float>(0, 0, 40, 40)
        func unpack(_ radii: SIMD4<Float>) -> SIMD4<Float> {
            unpackClipRadii(packClipRadii(clip: clip, radii: radii))
        }
        #expect(unpack([.nan, -.infinity, 0, -4.5]) == SIMD4(0, -20, 0, -4.5))
        #expect(unpack([.nan, .infinity, 0, 4.5]) == SIMD4(0, 20, 0, 4.5))
        #expect(unpack([12.25, 12.25, 12.25, 12.25]) == SIMD4(repeating: 12.25))
        #expect(packClipRadii(clip: clip, radii: [-0.0, 0, .nan, -0.0]) == 0)
        for invalid: SIMD4<Float> in [[0, 0, 0, 10], [20, 0, 1, 10], [0, .nan, 40, 50]] {
            #expect(packClipRadii(clip: invalid, radii: SIMD4(repeating: 1)) == 0)
        }
        let infinite = SIMD4<Float>(0, 0, .infinity, .infinity)
        #expect(packClipRadii(clip: infinite, radii: SIMD4(repeating: .infinity)) == 0x5fff_ffff)
        #expect(unpackClipRadii(packClipRadii(clip: infinite, radii: [0, 63.5, 150, 500])) == SIMD4(0, 64, 150, 254))
    }

    @Test("Public clip curves sanitize invalid radii without changing fade, opacity or blur")
    func clipCurve() {
        #expect(MemoryLayout<ClipCurve>.stride == 1)
        #expect(MemoryLayout<ClipCurve?>.stride == 1)
        #expect(MemoryLayout<LayerSpec?>.stride == 16)
        let clip = SIMD4<Float>(0, 0, 40, 40)
        for curve: ClipCurve in [.circular, .continuous] {
            var marker = RenderInstance.beginLayer(
                bounds: [0, 0, 40, 40], clip: clip,
                spec: .init(opacity: 0.5, blend: .plusLighter, blur: 15, clipRadius: 22, clipCurve: curve)
            )
            #expect(marker.fill.w == 0.5 && marker.params.z == 15 && marker.layerBlend == .plusLighter)
            #expect(unpackClipRadii(marker.fade.w) == SIMD4(repeating: curve == .continuous ? -20 : 20))
            marker.fade = [314, 222, 99, 1]
            for radius: Float in [0, -1, .infinity, -.infinity, .nan] {
                marker.roundClip(radius, curve: curve)
                #expect(marker.fade == SIMD4(314, 222, 99, 0))
            }
        }
    }

    @Test("Unknown or nonfinite kind tags never trap during culling")
    func kindFallback() {
        var item = RenderInstance(rect: [2, 4, 5, 5], params: [0, .nan, 1, 0], clip: NO_CLIP)
        #expect(item.quadBounds() == SIMD4(-1, 1, 10, 12))
        #expect(item.layerBoundsNonScope() == SIMD4(1, 3, 8, 10))
        item.params.y = 7.5
        #expect(item.damageQuadBounds() == SIMD4(-1, 1, 10, 12))
        item.params.y = 12.25
        #expect(item.damageQuadBounds() == nil && item.quadBounds() == nil)
        item.params.y = -.infinity
        #expect(item.damageQuadBounds() == SIMD4(-1, 1, 10, 12))
    }
}
