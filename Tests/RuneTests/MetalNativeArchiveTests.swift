#if canImport(Metal)
import Foundation
@preconcurrency import Metal
import Testing
@testable import Rune

@Suite("Metal binary archive execution")
struct MetalNativeArchiveTests {
    private func run(_ device: MTLDevice, cache: MetalPipelineCache?) throws {
        let probe = try MetalDrawProbe(device)
        let shader = try probe.library("""
        \(MetalDrawProbe.vs)
        fragment float4 fs() { return float4(.25f,.5f,.75f,1); }
        kernel void bump(device uint *v [[buffer(0)]], uint i [[thread_position_in_grid]]) {
            v[i] = v[i] * 3u + 1u;
        }
        """)
        let color = try probe.draw(shader, [.rgba8Unorm], cache: cache)[0]
        #expect(color == [64, 128, 191, 255])
        let descriptor = MTLComputePipelineDescriptor()
        let function = try #require(shader.makeFunction(name: "bump"))
        descriptor.computeFunction = function
        let state = try cache?.makeComputePipelineState(descriptor: descriptor)
            ?? device.makeComputePipelineState(function: function)
        let values = try MetalBufferStore(device: device, size: 16, usage: [.storage, .copySrc, .copyDst])
        try probe.queue.writeBuffer(values, data: MetalDrawProbe.bytes([UInt32(0), 1, 2, 3]))
        let rec = try probe.queue.makeRecording()
        let encoder = try #require(rec.commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(state)
        encoder.setBuffer(values.metalBuffer, offset: 0, index: 0)
        encoder.dispatchThreadgroups(.init(width: 1, height: 1, depth: 1),
                                     threadsPerThreadgroup: .init(width: 4, height: 1, depth: 1))
        encoder.endEncoding()
        let serial = try probe.queue.submit([rec])
        #expect(probe.queue.poll(wait: true) == serial)
        try #require(rec.commandBuffer.status == .completed)
        #expect(values.snapshot().bytes == MetalDrawProbe.bytes([UInt32(1), 4, 7, 10]))
    }

    @Test func savedBinaryArchiveReusesRenderAndComputeCodeAndForeignDataFallsBack() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        try run(device, cache: nil)
        let fresh = try MetalPipelineCache(device: device)
        try run(device, cache: fresh)
        guard fresh.available else { return }
        #expect(fresh.missCount == 2)
        let bytes = try #require(fresh.getData())
        let restored = try MetalPipelineCache(device: device, data: bytes, fallback: false)
        try run(device, cache: restored)
        #expect(restored.missCount == 0)
        #expect(restored.getData() == bytes)
        var other = bytes
        other[8] ^= 0xff
        let stale = try MetalPipelineCache(device: device, data: other)
        try run(device, cache: stale)
        #expect(stale.missCount == 2)
        #expect(stale.getData()?.prefix(40) == bytes.prefix(40))
    }
}
#endif
