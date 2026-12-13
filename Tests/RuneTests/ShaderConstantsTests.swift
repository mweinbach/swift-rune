import Foundation
import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Shader constants, vertex bindings and packed instance ABI")
struct ShaderConstantsTests {
    private typealias C = ShaderConstants

    @Test func exactPrimitiveDecode() {
        let raw = [
            C.KIND_RECT_U8, C.KIND_SHADOW_U8, C.KIND_GLYPH_U8, C.KIND_INSET_U8,
            C.KIND_GRADIENT_U8, C.KIND_SEGMENT_U8, C.KIND_TRIANGLE_U8, C.KIND_IMAGE_U8,
            C.KIND_LAYER_U8, C.KIND_LAYER_END_U8, C.KIND_DASHED_U8, C.KIND_RADIAL_U8,
            UInt8(12), UInt8(13)
        ]
        #expect(raw == RenderPrimitiveKind.allCases.map(\.rawValue))
        #expect(MemoryLayout<RenderPrimitiveKind?>.size == 1)
        #expect(KIND_RADIAL < C.UBER_MAX_KIND_THRESHOLD)
        #expect(KIND_EFFECT > C.UBER_MAX_KIND_THRESHOLD)
        #expect(KIND_BACKDROP_BLUR > C.UBER_MAX_KIND_THRESHOLD)
        var instance = RenderInstance.endLayer()
        for (index, kind) in RenderPrimitiveKind.allCases.enumerated() {
            instance.params.y = Float(index)
            #expect(instance.primitiveKind == kind)
            #expect(kind.floatValue == Float(index))
        }
        #expect(RenderPrimitiveKind.fromFloat(-0.0) == .rect)
        for bad: Float in [-1, -0.5, 0.5, 1.5, 8.5, 9.5, 11.5, 13.5, 14, 255, .nan, .infinity, -.infinity] {
            instance.params.y = bad
            #expect(instance.primitiveKind == nil)
        }
    }

    @Test func clipRadiiCoverBothQuantizersAndCurveSigns() {
        let rect = SIMD4<Float>(0, 0, 1000, 1000)
        let fine = Float(C.CLIP_RADII_LANE_MASK) * C.CLIP_RADII_FINE_STEP
        let coarse = Float(C.CLIP_RADII_LANE_MASK) * C.CLIP_RADII_COARSE_STEP
        let probes: [SIMD4<Float>] = [
            .zero, .init(repeating: 12), .init(repeating: -18.5),
            .init(4, 8.5, 0, fine), .init(-4, -8.5, 0, -fine),
            .init(0, 64, 128, coarse), .init(-2, -66, 0, -coarse)
        ]
        for radii in probes {
            let packed = packClipRadii(clip: rect, radii: radii)
            #expect(unpackClipRadii(packed) == radii)
            if radii.z != radii.w {
                #expect(packed & C.CLIP_RADII_MIXED_TAG == C.CLIP_RADII_MIXED_TAG)
                #expect((packed & C.CLIP_RADII_COARSE_BIT != 0) == (abs(radii.w) > fine))
                #expect((packed & C.CLIP_RADII_CONTINUOUS_BIT != 0) == (radii.w < 0))
            }
        }
    }

    @Test func shadowPlateauAndTransferFunction() {
        #expect(C.CONTINUOUS_PI.bitPattern == 0x4049_0fdb)
        #expect(C.CONTINUOUS_K.bitPattern == CONTINUOUS_K.bitPattern)
        func gaussian(_ x: Float) -> Float {
            exp(-0.5 * x * x) / (2 * C.CONTINUOUS_PI).squareRoot()
        }
        let plateau = 3 * (gaussian(0.75) + gaussian(2.25))
        #expect(abs(C.SHADOW_INSIDE - plateau) < 1e-6)
        #expect(C.OUTLINE_TEX_WIDTH == OutlineStore.width)
        #expect([IMAGE_FLAG_PREMULTIPLIED, IMAGE_FLAG_TINT, IMAGE_FLAG_NEAREST, IMAGE_FLAG_DISPLAY_P3] == [1, 2, 4, 8])
        #expect([IMAGE_FLAG_LINEAR, IMAGE_FLAG_BT2020, IMAGE_FLAG_INVERT, IMAGE_FLAG_OPAQUE] == [16, 32, 64, 128])
        #expect([C.IMAGE_FLAG_LINEAR, C.IMAGE_FLAG_BT2020, C.IMAGE_FLAG_INVERT, C.IMAGE_FLAG_OPAQUE] == [16, 32, 64, 128])
        #expect([IMAGE_WRAP_EXTEND, IMAGE_WRAP_REPEAT, IMAGE_WRAP_MIRROR] == [2, 3, 4])
        for byte in UInt8.min...UInt8.max {
            let x = Float(byte) / 255
            let value = x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
            #expect(abs(MotionColor.srgbEncode(x) - value) < 1e-6)
        }
    }

    @Test func everyBinary16PayloadDecodesInBothLanes() {
        for lo in UInt16.min...UInt16.max {
            let hi = lo &* 257 &+ 0x5a3c
            let lanes = unpackF16x2(UInt32(lo) | (UInt32(hi) << 16))
            for (word, decoded) in [(lo, lanes.x), (hi, lanes.y)] {
                // The integer conversion preserves sign and payload and quiets signaling NaNs.
                let reference = f16BitsToF32(word)
                if decoded.bitPattern != reference.bitPattern {
                    Issue.record("Mismatched binary16 payload \(String(word, radix: 16))")
                    return
                }
                #if !arch(x86_64) || !canImport(Darwin)
                if !reference.isNaN && decoded.bitPattern != Float(Float16(bitPattern: word)).bitPattern {
                    Issue.record("Mismatched native Float16 value \(String(word, radix: 16))")
                    return
                }
                #endif
            }
        }
    }

    @Test func bundledShadersUseTheSameInstanceWordsAndConstants() throws {
        func web(_ file: String) throws -> String {
            guard let url = DefaultFonts.resourceBundle.url(
                forResource: file, withExtension: "wgsl", subdirectory: "Web"
            ) else { throw CocoaError(.fileNoSuchFile) }
            return try String(contentsOf: url, encoding: .utf8)
        }
        let clip = try web("rune-clip")
        #expect(RenderShaders.clipWGSL == clip)
        let frame = try web("rune-frame")
        #expect(clip.contains("fn sd_slanted("))
        #expect(!frame.contains("fn sd_slanted("))
        #expect(frame.contains(C.PINNED_KIND_OFF_DECL))
        func constant(_ name: String, _ text: String) -> Float? {
            guard let range = text.range(of: "const \(name): f32 = ") else { return nil }
            let literal = text[range.upperBound...].prefix { $0 != ";" }
            return Float(literal)
        }
        #expect(constant("CONTINUOUS_K", clip)?.bitPattern == C.CONTINUOUS_K.bitPattern)
        #expect(constant("SHADOW_INSIDE", frame)?.bitPattern == C.SHADOW_INSIDE.bitPattern)
        #expect(constant("PINNED_KIND", frame)?.bitPattern == C.PINNED_KIND.bitPattern)
        let blur = try web("rune-webgpu-gaussian")
        #expect(blur.contains("taps: array<vec4<f32>, \(C.LAYER_BLUR_TAPS)>"))
        #expect(LayerBlurConstants.maxTaps == C.LAYER_BLUR_TAPS)

        typealias Layout = MemoryLayout<RenderInstance>
        let fields: [(String, UInt32, Int, Int?)] = [
            ("rect", C.ATTR_RECT_LOC, InstanceWord.rect, Layout.offset(of: \.rect)),
            ("radii", C.ATTR_RADII_LOC, InstanceWord.radii, Layout.offset(of: \.radii)),
            ("fill", C.ATTR_FILL_LOC, InstanceWord.fill.lowerBound, Layout.offset(of: \.fill)),
            ("border", C.ATTR_BORDER_LOC, InstanceWord.border.lowerBound, Layout.offset(of: \.border)),
            ("params", C.ATTR_PARAMS_LOC, InstanceWord.params, Layout.offset(of: \.params)),
            ("uv", C.ATTR_UV_LOC, InstanceWord.uv, Layout.offset(of: \.uv)),
            ("clip", C.ATTR_CLIP_LOC, InstanceWord.clip, Layout.offset(of: \.clip)),
            ("fade", C.ATTR_FADE_LOC, InstanceWord.fade, Layout.offset(of: \.fade))
        ]
        #expect(fields.count == C.UBER_ATTR_COUNT)
        #expect(Layout.stride == fields.count * 16)
        for (field, location, word, offset) in fields {
            #expect(offset == Int(location) * 16)
            #expect(offset == word * 4)
            let scalar = field == "fade" ? "u32" : "f32"
            #expect(frame.contains("@location(\(location)) \(field): vec4<\(scalar)>"))
        }
    }
}
