#if canImport(Metal) && canImport(QuartzCore)
import Foundation
import Testing
@preconcurrency import Metal
@testable import Rune

@MainActor
@Suite("Exact Metal backdrop copies")
struct MetalBackdropCopyTests {
    private struct Case {
        var origin: SIMD2<Float> = .zero
        var copyOrigin: SIMD2<UInt32> = .zero
        var size: SIMD2<Int> = [64, 64]
        var layer = false
        var areas: [SIMD4<Float>]?
    }

    private func exercise(device: MTLDevice, queue: MTLCommandQueue, sourceFormat: MTLPixelFormat,
                          destinationFormat: MTLPixelFormat, test: Case,
                          preferBlit: Bool, sampleable: Bool = true) throws -> [UInt8] {
        let copier = MetalBackdropCopy()
        copier.preferBlit = preferBlit
        let bytes = sourceFormat == .rgba16Float ? 8 : 4
        let row = (test.size.x * bytes + 255) & ~255
        let src = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: sourceFormat, width: 64, height: 64,
                                                            mipmapped: false)
        src.usage = [.renderTarget]
        if sampleable { src.usage.insert(.shaderRead) }
        if sourceFormat != destinationFormat { src.usage.insert(.pixelFormatView) }
        src.storageMode = .private
        let dst = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: destinationFormat, width: test.size.x,
                                                            height: test.size.y, mipmapped: false)
        dst.usage = [.renderTarget, .shaderRead]
        dst.storageMode = .private
        let source = try #require(device.makeTexture(descriptor: src))
        let target = try #require(device.makeTexture(descriptor: dst))
        let command = try #require(queue.makeCommandBuffer())
        let input = try #require(device.makeBuffer(length: 64 * 64 * bytes, options: .storageModeShared))
        let output = try #require(device.makeBuffer(length: test.size.y * row, options: .storageModeShared))
        if bytes == 4 {
            let data = input.contents().bindMemory(to: UInt8.self, capacity: input.length)
            for i in 0..<input.length { data[i] = UInt8(truncatingIfNeeded: i * 37 + i / 64) }
        } else {
            let data = input.contents().bindMemory(to: UInt16.self, capacity: input.length / 2)
            // Finite half values on both sides of the SDR interval, plus exact zero.
            let values: [UInt16] = [0, 0x3800, 0x3c00, 0xbc00, 0x3d00, 0x4000, 0xb000, 0x3400, 0x2000]
            for i in 0..<(input.length / 2) { data[i] = values[i % values.count] }
        }
        let upload = try #require(command.makeBlitCommandEncoder())
        upload.copy(from: input, sourceOffset: 0, sourceBytesPerRow: 64 * bytes,
                    sourceBytesPerImage: 64 * 64 * bytes, sourceSize: MTLSize(width: 64, height: 64, depth: 1),
                    to: source, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        upload.endEncoding()
        let clear = MTLRenderPassDescriptor()
        clear.colorAttachments[0].texture = target
        clear.colorAttachments[0].loadAction = .clear
        clear.colorAttachments[0].storeAction = .store
        clear.colorAttachments[0].clearColor = MTLClearColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.8)
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: clear))
        encoder.endEncoding()
        let encoded = copier.encode(command, source: source, into: target, origin: test.origin,
                                    copyOrigin: test.copyOrigin, inLayer: test.layer, areas: test.areas)
        try #require(encoded)
        #expect(copier.lastPath == (preferBlit && sampleable ? .renderPassBlit : .copyTexture))
        let read = try #require(command.makeBlitCommandEncoder())
        read.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: test.size.x, height: test.size.y, depth: 1),
                  to: output, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: output.length)
        read.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed)
        var result = [UInt8]()
        for y in 0..<test.size.y {
            let pixels = UnsafeRawBufferPointer(start: output.contents() + y * row, count: test.size.x * bytes)
            result.append(contentsOf: pixels)
        }
        return result
    }

    @Test func renderPassMatchesCopyForAllAttachments() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let disjoint: [SIMD4<Float>] = [[4, 6, 14, 16], [50, 44, 62, 58]]
        let cases: [Case] = [
            Case(), Case(origin: [-11, -17], size: [48, 40]),
            Case(origin: [13, 7], size: [80, 72], layer: true),
            Case(areas: [[8, 12, 36, 34]]), Case(areas: disjoint), Case(layer: true, areas: disjoint),
            Case(origin: [56, 44], copyOrigin: [64, 32], layer: true,
                 areas: [[70, 60, 96, 82], [100, 62, 118, 86]]),
            Case(origin: [200, 200], size: [32, 32], layer: true)
        ]
        for format: MTLPixelFormat in [.rgba8Unorm, .bgra8Unorm, .rgba8Unorm_srgb, .bgra8Unorm_srgb, .rgba16Float] {
            let pipeline = try MetalBackdropCopy.pipeline(device: device, format: format)
            let reused = try MetalBackdropCopy.pipeline(device: device, format: format)
            #expect(pipeline === reused)
            for (index, scenario) in cases.enumerated() {
                let a = try exercise(device: device, queue: queue, sourceFormat: format,
                                     destinationFormat: format, test: scenario, preferBlit: true)
                let b = try exercise(device: device, queue: queue, sourceFormat: format,
                                     destinationFormat: format, test: scenario, preferBlit: false)
                let identical = a == b
                #expect(identical, "format \(format.rawValue), case \(index)")
            }
        }
    }

    @Test func linearViewAndAttachmentOnlyFallback() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let test = Case(origin: [-5, -3], areas: [[6, 4, 50, 38]])
        func run(_ format: MTLPixelFormat, _ prefer: Bool, _ sample: Bool) throws -> [UInt8] {
            try exercise(device: device, queue: queue, sourceFormat: format,
                         destinationFormat: .rgba8Unorm, test: test, preferBlit: prefer, sampleable: sample)
        }
        let mixed = try run(.rgba8Unorm_srgb, true, true)
        let native = try run(.rgba8Unorm, false, true)
        let attachment = try run(.rgba8Unorm, true, false)
        let equal = mixed == native && native == attachment
        #expect(equal)
    }

    @Test func pipelineIsSharedAcrossDistinctCopyRegions() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let first = try MetalBackdropCopy.pipeline(device: device, format: .rgba8Unorm)
        for size: SIMD2<Int> in [[32, 32], [64, 64], [128, 128]] {
            _ = try exercise(device: device, queue: queue, sourceFormat: .rgba8Unorm,
                             destinationFormat: .rgba8Unorm, test: Case(size: size, layer: true),
                             preferBlit: true)
            let next = try MetalBackdropCopy.pipeline(device: device, format: .rgba8Unorm)
            #expect(next === first)
        }
    }
}
#endif
