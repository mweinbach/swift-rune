import Foundation
import Testing
@testable import Rune
@testable import RuneFX

#if canImport(Metal)
@preconcurrency import Metal
#endif
#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL
import CRuneOffscreenGL
#endif

/// Rust rune-fx at eb55b61a1, rendered by wgpu Vulkan (SwiftShader).
/// The gzip member stores the revision, sorted scene names (one per
/// line), then every top-down, premultiplied RGBA8 readback in that order.
/// Both renderers use linear RGBA8Unorm, no dithering and a 64×64 viewport.
@MainActor
struct FxGPUOracleTests {
    private let size = SIMD2<UInt32>(64, 64)
    private let rowBytes = 64 * 4
    private let byteCount = 64 * 64 * 4

    private func compare(
        enableFire: () -> Void,
        render: (FxLayer) throws -> [UInt8]
    ) throws {
        let cases = FxPackingOracleTests.effects()
        let names = (cases.map(\.0) + ["sim-0", "sim-1", "sim-2"]).sorted()
        let revision = "eb55b61a13473307437afbb0f68c5047da52c6ab"
        let header = Data(([revision] + names).map { $0 + "\n" }.joined().utf8)
        let expectedLength = header.count + names.count * byteCount
        let url = try #require(Bundle.module.url(forResource: "upstream-fx-gpu.rgba", withExtension: "gz"))
        let data = try PortablePNG.gunzip(Data(contentsOf: url), maximumSize: expectedLength)
        try #require(names.count == 64)
        try #require(data.count == expectedLength)
        try #require(data.prefix(header.count) == header)
        func check(_ name: String, _ layer: FxLayer) throws {
            let index = try #require(names.firstIndex(of: name))
            let start = header.count + index * byteCount
            let actual = try render(layer)
            try #require(actual.count == byteCount)
            var maximum = 0
            var total = 0
            for offset in actual.indices {
                let delta = abs(Int(actual[offset]) - Int(data[start + offset]))
                maximum = max(maximum, delta)
                total += delta
            }
            // Texture interpolation precision is device-dependent. Bound
            // both a single outlier and aggregate drift, including alpha.
            #expect(maximum <= 4, "\(name) peak channel error \(maximum)")
            #expect(total <= byteCount / 3, "\(name) total channel error \(total)")
        }
        for (name, effect) in cases {
            try check(name, FxPackingOracleTests.layer(named: name, effect: effect))
        }
        enableFire()
        let emitter = FxShape.rounded(x: 4, y: 24, w: 52, h: 36, radius: 8)
        for (i, t) in [Float(0.05), 0.10, 0.15].enumerated() {
            try check("sim-\(i)", Fx.fire(FireParams(style: .top)).on(emitter).seed(17).at(t))
        }
    }

    /// A linear backdrop gradient and a premultiplied diamond for mask
    /// glow, shimmer and both motion-blur sampling modes.
    private func pixels(mask: Bool, bottomUp: Bool) -> [UInt8] {
        var result = [UInt8]()
        result.reserveCapacity(64 * 64 * 4)
        for row in 0..<64 {
            let y = bottomUp ? 63 - row : row
            for x in 0..<64 {
                let a = mask ? min(255, max(0, (32 - abs(x - 32) - abs(y - 32)) * 12)) : 255
                for component in [x * 4, y * 4, 255 - (x + y) * 2] {
                    result.append(UInt8(component * a / 255))
                }
                result.append(UInt8(a))
            }
        }
        return result
    }

    #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
    @Test func allFamiliesAndFireMatchPinnedWgpuOnGL() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let fx = try FxGLRenderer(resolve: OffscreenGLContext.resolve)
        defer { fx.close() }
        var target = try fx.target(size, format: RuneGLPassRGBA8)
        defer { rune_gl_pass_delete_target(fx.device, &target) }
        var backdrop = try fx.target(size, format: RuneGLPassRGBA8)
        defer { rune_gl_pass_delete_target(fx.device, &backdrop) }
        var source = try fx.target(size, format: RuneGLPassRGBA8)
        defer { rune_gl_pass_delete_target(fx.device, &source) }
        var error = [CChar](repeating: 0, count: 512)
        for (texture, isMask) in [(backdrop.texture, false), (source.texture, true)] {
            let result = pixels(mask: isMask, bottomUp: true).withUnsafeBytes { bytes in
                rune_gl_pass_update_texture(fx.device, texture, RuneGLPassRGBA8, 64, 64, bytes.baseAddress, &error, 512)
            }
            try #require(result != 0)
        }
        try compare(enableFire: {
            fx.setFireSimSyncWarmup(true)
            fx.setFireSim(true)
        }) { layer in
            let graph = fx.prepare(viewport: size, layers: [layer], hasBackdrop: true)
            rune_gl_pass_clear(fx.device, target, 0, 0, 0, 0)
            try fx.encode(graph: graph, viewport: size, framebuffer: target.framebuffer,
                          backdrop: backdrop.texture, sources: [source.texture])
            var result = [UInt8](repeating: 0, count: 64 * 64 * 4)
            let status = result.withUnsafeMutableBufferPointer { bytes in
                rune_gl_pass_read(fx.device, target, bytes.baseAddress, bytes.count, &error, 512)
            }
            try #require(status != 0)
            var topDown: [UInt8] = []
            topDown.reserveCapacity(byteCount)
            for y in (0..<64).reversed() {
                topDown.append(contentsOf: result[(rowBytes * y)..<(rowBytes * (y + 1))])
            }
            return topDown
        }
    }
    #endif

    #if canImport(Metal)
    @Test func allFamiliesAndFireMatchPinnedWgpuOnMetal() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = try #require(device.makeCommandQueue())
        let fx = try FxRenderer(device: device, pixelFormat: .rgba8Unorm)
        let region = MTLRegionMake2D(0, 0, 64, 64)
        func texture() throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false)
            descriptor.usage = [.shaderRead, .renderTarget]
            descriptor.storageMode = .shared
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let target = try texture()
        let backdrop = try texture()
        let source = try texture()
        for (image, isMask) in [(backdrop, false), (source, true)] {
            pixels(mask: isMask, bottomUp: false).withUnsafeBytes { bytes in
                image.replace(region: region, mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: rowBytes)
            }
        }
        try compare(enableFire: {
            fx.setFireSimSyncWarmup(true)
            fx.setFireSim(true)
        }) { layer in
            let frame = FxFrame(viewport: size, scale: 1, layers: [layer], backdrop: backdrop, sources: [source])
            _ = fx.prepare(frame: frame)
            let command = try #require(queue.makeCommandBuffer())
            _ = try fx.blurBackdrop(commandBuffer: command, backdrop: backdrop, layer: 0)
            _ = try fx.simulate(commandBuffer: command)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
            try fx.drawLayer(encoder: encoder, layer: 0)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
            var bytes = [UInt8](repeating: 0, count: byteCount)
            target.getBytes(&bytes, bytesPerRow: rowBytes, from: region, mipmapLevel: 0)
            return bytes
        }
    }
    #endif
}
