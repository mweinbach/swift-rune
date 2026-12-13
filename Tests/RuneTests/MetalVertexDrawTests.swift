#if canImport(Metal)
@preconcurrency import Metal
import Testing
@testable import Rune

@Suite("Metal vertex formats and mixed render attachments")
struct MetalVertexDrawTests {
    typealias Probe = MetalDrawProbe

    private func fixture(_ format: GpuVertexFormat) throws -> (String, [UInt8], [Float]) {
        func values<T: BinaryInteger & Sendable>(_ data: [T]) -> (String, [UInt8], [Float]) {
            (T.isSigned ? "int" : "uint", Probe.bytes(data), data.map(Float.init))
        }
        func normalized<T: FixedWidthInteger & Sendable>(_ data: [T]) -> (String, [UInt8], [Float]) {
            ("float", Probe.bytes(data), data.map { max(-1, Float($0) / Float(T.max)) })
        }
        switch format {
        case .unorm8, .unorm8x2, .unorm8x4: return normalized([UInt8(0), 64, 192, 255])
        case .snorm8, .snorm8x2, .snorm8x4: return normalized([Int8(-128), -64, 0, 127])
        case .uint8, .uint8x2, .uint8x4: return values([UInt8(0), 17, 128, 255])
        case .sint8, .sint8x2, .sint8x4: return values([Int8(-128), -42, 7, 127])
        case .unorm16, .unorm16x2, .unorm16x4: return normalized([UInt16(0), 16384, 49152, 65535])
        case .snorm16, .snorm16x2, .snorm16x4: return normalized([Int16(-32768), -16384, 0, 32767])
        case .uint16, .uint16x2, .uint16x4: return values([UInt16(0), 1024, 32768, 65535])
        case .sint16, .sint16x2, .sint16x4: return values([Int16(-32768), -1234, 5678, 32767])
        case .uint32, .uint32x2, .uint32x3, .uint32x4: return values([UInt32(11), 222, 3333, 44444])
        case .sint32, .sint32x2, .sint32x3, .sint32x4: return values([Int32(-99), -1, 42, 123456])
        case .float16, .float16x2, .float16x4:
            return ("float", Probe.bytes([UInt16(0x3c00), 0xc000, 0x3800, 0x4400]), [1, -2, 0.5, 4])
        case .float32, .float32x2, .float32x3, .float32x4:
            let floats: [Float] = [-1.5, 0.25, 3.75, 16]
            return ("float", Probe.bytes(floats), floats)
        case .unorm10_10_10_2:
            let word: UInt32 = 1023 | (512 << 10) | (256 << 20) | (2 << 30)
            return ("float", Probe.bytes([word]), [1, 512 / 1023, 256 / 1023, 2 / 3])
        case .unorm8x4Bgra:
            return ("float", [32, 96, 224, 255], [224 / 255, 96 / 255, 32 / 255, 1])
        case .float64, .float64x2, .float64x3, .float64x4:
            throw GpuValidationError("Unsupported vertex format \(format)")
        }
    }

    @Test func allCoreAttributesUseTheirVertexDescriptorFormat() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let p = try Probe(device)
        var libraries: [String: MTLLibrary] = [:]
        var draws = 0
        for format in GpuVertexFormat.allCases where format.isSupported {
            let components = format.components
            let (type, bytes, values) = try fixture(format)
            let input = components == 1 ? type : "\(type)\(components)"
            let target: GpuTextureFormat = type == "float" ? .rgba32Float : type == "int" ? .rgba32Sint : .rgba32Uint
            let outType = "\(type)4"
            if libraries[input] == nil {
                let pad = ["", ",0,0,1", ",0,1", ",1", ""][components]
                let interpolation = type == "float" ? "" : " [[flat]]"
                libraries[input] = try p.library("""
                struct Input { \(input) data [[attribute(0)]]; };
                struct Output { float4 position [[position]]; \(outType) data\(interpolation); };
                vertex Output vs(uint i [[vertex_id]], Input v [[stage_in]]) {
                    return Output{corner(i), \(outType)(v.data\(pad))};
                }
                fragment \(outType) fs(Output v [[stage_in]]) { return v.data; }
                """)
            }
            let lib = try #require(libraries[input])
            let source = try MetalBufferStore(device: device, size: 16, usage: [.copyDst, .vertex])
            try p.queue.writeBuffer(source, data: bytes)
            let vertex = MetalVertexLayout.Buffer(stride: 0, attributes: [.init(format: format, location: 0)])
            let slot = try #require(MetalVertexBindings.slot(for: 0))
            let result = try p.draw(lib, [target], vertices: [vertex], bind: { encoder in
                encoder.setVertexBuffer(source.metalBuffer, offset: 0, index: slot)
            })[0]
            var expected: [Float] = [0, 0, 0, 1]
            for i in 0..<components { expected[i] = values[i] }
            switch type {
            case "float":
                let actual = Probe.floats(result)
                #expect(actual.count == 4)
                for (v, reference) in zip(actual, expected) {
                    #expect(abs(v - reference) <= 0.000001, "\(format) produced \(v), expected \(reference)")
                }
            case "int": #expect(result == Probe.bytes(expected.map(Int32.init)), "\(format)")
            default: #expect(result == Probe.bytes(expected.map(UInt32.init)), "\(format)")
            }
            draws += 1
        }
        #expect(draws == 41)
    }

    @Test func mixedSixTargetPipelineRespectsPackedAndIntegerAttachments() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let probe = try Probe(device)
        guard probe.limits.maxColorAttachments >= 6 else { return }
        let lib = try probe.library("""
        \(Probe.vs)
        struct Output {
            float4 a [[color(0)]]; uint4 b [[color(1)]]; int4 c [[color(2)]];
            int2 d [[color(3)]]; float e [[color(4)]]; uint4 f [[color(5)]];
        };
        fragment Output fs() {
            return Output{float4(.2f,.4f,.6f,1),uint4(10,20,30,250),int4(-100,-1,42,127),
                          int2(-12345,23456),6.25f,uint4(511,255,1023,3)};
        }
        """)
        let result = try probe.draw(lib, [.rgba8Unorm, .rgba8Uint, .rgba8Sint, .rg16Sint, .r32Float, .rgb10a2Uint])
        let word: UInt32 = 511 | (255 << 10) | (1023 << 20) | (3 << 30)
        #expect(result == [
            [51, 102, 153, 255], [10, 20, 30, 250], [156, 255, 42, 127],
            Probe.bytes([Int16(-12345), 23456]), Probe.bytes([Float(6.25)]), Probe.bytes([word])
        ])
    }

    @Test func denseAndSparseEightSlotOutputLocationsRemainStable() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let probe = try Probe(device)
        guard probe.limits.maxColorAttachments >= 8 else { return }
        let tests: [(GpuTextureFormat, Set<Int>)] = [(.rgba8Sint, []), (.rgba8Sint, [1, 3, 5]), (.rgba8Unorm, [])]
        for (format, skips) in tests {
            let normalized = format == .rgba8Unorm
            if normalized && probe.limits.maxColorAttachmentBytesPerSample < 64 { continue }
            let slots = (0..<8).filter { !skips.contains($0) }
            let type = normalized ? "float4" : "int4"
            let fields = slots.map { "\(type) c\($0) [[color(\($0))]];" }.joined(separator: " ")
            var expected: [[UInt8]] = []
            let colors = slots.map { i in
                if normalized {
                    let byte = (i + 1) * 25
                    expected.append([UInt8(byte), UInt8(byte + 1), UInt8(byte + 2), 255])
                    return "float4(\(byte), \(byte + 1), \(byte + 2), 255) / 255.0f"
                }
                let red = -10 * (i + 1)
                let green = 3 * i + 1
                expected.append([UInt8(truncatingIfNeeded: red), UInt8(green), UInt8(green + 1), UInt8(green + 2)])
                return "int4(\(red), \(green), \(green + 1), \(green + 2))"
            }.joined(separator: ", ")
            let lib = try probe.library("""
            \(Probe.vs)
            struct Output { \(fields) };
            fragment Output fs() { return Output{\(colors)}; }
            """)
            let results = try probe.draw(lib, (0..<8).map { skips.contains($0) ? nil : format })
            #expect(results == expected)
        }
    }
}
#endif
