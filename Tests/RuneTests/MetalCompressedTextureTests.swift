#if canImport(Metal)
@preconcurrency import Metal
import Testing
@testable import Rune

@Suite("Metal compressed texture copies and sampling")
struct MetalCompressedTextureTests {
    private static let formats: [GpuTextureFormat] = [
        .bc1RgbaUnorm, .bc1RgbaUnormSrgb, .bc7RgbaUnorm, .bc7RgbaUnormSrgb,
        .etc2Rgb8Unorm, .etc2Rgb8UnormSrgb, .eacR11Unorm,
        .astc4x4Unorm, .astc4x4UnormSrgb, .astc6x5Unorm, .astc4x4Hdr
    ]

    /// Mode 6 has two seven-bit RGBA endpoints and one shared least
    /// significant bit per endpoint. Equal endpoints need no index bits.
    private func bc7(_ rgba: SIMD4<UInt8>) -> [UInt8] {
        var bits: UInt64 = 1 << 6
        for component in 0..<4 {
            let value = UInt64(rgba[component] >> 1)
            bits |= value << (7 + 14 * component)
            bits |= value << (14 + 14 * component)
        }
        return withUnsafeBytes(of: bits.littleEndian) { Array($0) } + Array(repeating: 0, count: 8)
    }

    private func block(_ format: GpuTextureFormat, green: Bool) -> [UInt8] {
        switch format.removingSrgbSuffix() {
        case .bc1RgbaUnorm:
            return green ? [0xe0, 7, 0, 0, 0, 0, 0, 0] : [0, 0xf8, 0, 0, 0, 0, 0, 0]
        case .bc7RgbaUnorm:
            return bc7(green ? .init(0, 254, 0, 254) : .init(254, 0, 0, 254))
        case .etc2Rgb8Unorm:
            return green ? [0, 255, 0, 0, 0, 0, 0, 0] : [255, 0, 0, 0, 0, 0, 0, 0]
        case .eacR11Unorm:
            return [green ? 0xc0 : 0x80, 0, 0, 0, 0, 0, 0, 0]
        default:
            // A void-extent ASTC block uses either UNORM16 or binary16 RGBA.
            let hdr = format == .astc4x4Hdr
            let value: UInt16 = hdr ? 0x4000 : 0xffff
            let alpha: UInt16 = hdr ? 0x3c00 : 0xffff
            let rgba = SIMD4<UInt16>(green ? 0 : value, green ? value : 0, 0, alpha)
            let header: [UInt8] = [0xfc, hdr ? 0xff : 0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]
            return header + withUnsafeBytes(of: rgba) { Array($0) }
        }
    }

    /// Exercise padded CPU rows, 256-byte buffer transfers and a full
    /// texture-to-texture copy even when only one block remains in the mip.
    private func upload(_ format: GpuTextureFormat, queue: MetalUploadQueue) throws -> MetalTextureResource {
        let (bw, bh) = format.blockDimensions
        let bytes = try #require(format.blockCopySize())
        let size = GpuExtent3D(width: bw * 3, height: bh * 3)
        let levels = UInt32(UInt32.bitWidth - max(size.width, size.height).leadingZeroBitCount)
        let target = MetalWriteCheck.Target(format: format, size: size, mips: levels)
        let src = try queue.makeTexture(target, usage: .sampleAndCopy)
        let dest = try queue.makeTexture(target, usage: .sampleAndCopy)
        let view = try src.makeView()
        let rec = try queue.makeRecording()
        var checks: [(MetalBufferStore, [UInt8], Int, Int)] = []
        try rec.withBlits { batch in
            for mip in 0..<levels {
                let x = (max(1, size.width >> mip) + bw - 1) / bw
                let y = (max(1, size.height >> mip) + bh - 1) / bh
                let pitch = Int(x * bytes)
                let extent = GpuExtent3D(width: x * bw, height: y * bh)
                let color = block(format, green: mip % 2 != 0)
                let line = Array(Array(repeating: color, count: Int(x)).joined())
                let stride = mip % 2 == 0 ? pitch + 4 : 256
                var data = [UInt8](repeating: 0x5a, count: stride * Int(y))
                for row in 0..<Int(y) {
                    let at = row * stride
                    data.replaceSubrange(at..<(at + pitch), with: line)
                }
                let layout = GpuTexelCopyLayout(bytesPerRow: UInt32(stride))
                if mip % 2 == 0 {
                    _ = try queue.writeTexture(view, mip: mip, size: extent, layout: layout, data: data)
                } else {
                    let staging = try MetalBufferStore(device: queue.device, size: data.count, usage: [.copyDst, .copySrc])
                    _ = try queue.writeBuffer(staging, data: data)
                    try batch.copyBufferToTexture(from: staging, layout: layout, to: .init(src, mip: mip), size: extent)
                }
                try batch.copyTexture(from: .init(src, mip: mip), to: .init(dest, mip: mip), size: extent)
                let output = try MetalBufferStore(device: queue.device, size: 256 * Int(y), usage: [.copyDst, .mapRead])
                try batch.copyTextureToBuffer(from: .init(dest, mip: mip), to: output,
                                              layout: .init(bytesPerRow: 256), size: extent)
                checks.append((output, line, pitch, Int(y)))
            }
        }
        _ = try queue.submit([rec])
        _ = queue.poll(wait: true)
        try #require(rec.commandBuffer.status == .completed)
        for (store, line, pitch, rows) in checks {
            let data = store.snapshot().bytes
            for row in 0..<rows {
                let at = row * 256
                #expect(Array(data[at..<(at + pitch)]) == line, "Compressed block mismatch for \(format)")
            }
        }
        return dest
    }

    @Test func mipChainsKeepBlockPayloadsAcrossAllSupportedFamilies() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let features = MetalCapabilities(device: device, includeCounters: false).features
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        for format in Self.formats where format.isSupported(by: features) {
            _ = try upload(format, queue: queue)
        }
    }

    @Test func fullAndFractionalLodSamplingAndSrgbAliases() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let features = MetalCapabilities(device: device, includeCounters: false).features
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let library = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        kernel void decode(texture2d<float> source [[texture(0)]], device float4 *pixels [[buffer(0)]],
                           uint index [[thread_position_in_grid]]) {
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
            pixels[index] = source.sample(s, float2(0.5f), level(0.5f * float(index)));
        }
        """, on: device)
        let pipeline = try device.makeComputePipelineState(function: #require(library.makeFunction(name: "decode")))
        func sample(_ view: MetalTextureBinding) throws -> [SIMD4<Float>] {
            let rec = try queue.makeRecording()
            let output = try #require(device.makeBuffer(length: 48, options: .storageModeShared))
            let compute = try #require(rec.commandBuffer.makeComputeCommandEncoder())
            compute.setComputePipelineState(pipeline)
            compute.setTexture(view.texture, index: 0)
            compute.setBuffer(output, offset: 0, index: 0)
            compute.dispatchThreadgroups(.init(width: 1, height: 1, depth: 1),
                                        threadsPerThreadgroup: .init(width: 3, height: 1, depth: 1))
            compute.endEncoding()
            _ = try queue.submit([rec])
            _ = queue.poll(wait: true)
            try #require(rec.commandBuffer.status == .completed)
            return Array(UnsafeBufferPointer(start: output.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: 3))
        }
        for format in Self.formats where format.isSupported(by: features) {
            let texture = try upload(format, queue: queue)
            let values = try sample(texture.makeView())
            if format == .eacR11Unorm {
                #expect(abs(values[0].x - 0.5) < 0.02 && abs(values[2].x - 0.75) < 0.02)
            } else {
                let solid: Float = format == .astc4x4Hdr ? 2 : 1
                #expect(abs(values[0].x - solid) < 0.02 && values[0].y < 0.02)
                #expect(abs(values[2].y - solid) < 0.02 && values[2].x < 0.02)
            }
            #expect(abs(values[1].x - (values[0].x + values[2].x) / 2) < 0.02)
        }
        if features.contains(.textureCompressionBC) {
            let size = GpuExtent3D(width: 4, height: 4)
            let tex = try queue.makeTexture(.init(format: .bc7RgbaUnorm, size: size), usage: [.copyDst, .textureBinding],
                                            viewFormats: [.bc7RgbaUnormSrgb])
            _ = try queue.writeTexture(tex.makeView(), size: size, layout: .init(), data: bc7(.init(128, 64, 192, 254)))
            let linear = try sample(tex.makeView())
            let srgb = try sample(tex.makeView(format: .bc7RgbaUnormSrgb))
            #expect(linear[0].x > 0.45 && srgb[0].x < 0.3)
        }
    }
}
#endif
