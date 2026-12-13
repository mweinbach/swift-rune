import Testing
import Rune

struct PackedSRGBTests {
    @Test func packedAndByteInputsUseTheSameTransferFunction() throws {
        #expect(Color.srgb(0x000000) == .black)
        #expect(Color.srgb(0xAAFFFFFF) == .white)
        #expect(Color.srgba(0x00000000) == .transparent)
        #expect(Color.srgba(0xFFFFFFFF) == .white)
        #expect(abs(Color.srgb(0x808080).r - 0.215_860_5) < 1e-6)
        #expect(Color.srgb(0xFF123456) == Color.srgb(0x123456))
        #expect(Color.srgb(0x123456) == Color.hex("#123456"))
        #expect(Color.srgba(0x12345678) == Color.hex("#12345678"))
        for byte in UInt8.min...UInt8.max {
            let rgb = UInt32(byte) << 16 | 0x12D9
            let rgba = rgb << 8 | UInt32(byte)
            #expect(Color.srgb(rgb) == .srgbU8(byte, 0x12, 0xD9))
            #expect(Color.srgba(rgba) == .srgbaU8(byte, 0x12, 0xD9, byte))
            let color = Color.srgba(rgba)
            #expect(color.a == Float(byte) / 255)
            #expect(color == Color.hex(color.hex()))
        }
        #expect(Color.hex("  1aFc  ") == .srgba(0x11AAFFCC))
        #expect(Color.hex("#f0a") == .srgb(0xFF00AA))
    }

    @Test func importedSolidLayersRejectNonASCIIColors() throws {
        for code in ["#é1", "#1é", "#€", "#é1234", "#é123456", "#ＦＦＦ"] {
            #expect(Color.hex(code) == nil)
            let json = #"{"v":"5.12.2","fr":30,"ip":0,"op":30,"w":100,"h":100,"layers":[{"ind":1,"ty":1,"sw":50,"sh":50,"sc":"\#(code)","ip":0,"op":30}]}"#
            let animation = try LottieAnimation.fromJsonStr(json)
            let shape = animation.sampleShape(0)
            let black = shape.ops.contains { op in
                switch op {
                case .rect(_, _, let ink), .fill(_, let ink), .fillCompound(_, _, let ink): return ink == .black
                default: return false
                }
            }
            #expect(black)
        }
    }
}
