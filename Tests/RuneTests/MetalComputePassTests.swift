import Testing
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("Compute dispatch validation and pass ownership")
struct MetalComputePassTests {
    @Test func storageUsesIndependentSixteenByteAllocations() throws {
        var limits = GpuDeviceLimits.defaults
        limits.maxComputeWorkgroupStorageSize = 80
        let group = try MetalComputeWorkgroup(threads: [8, 4, 2], memory: [1, 16, 17],
                                              staticMemory: 16, limits: limits)
        #expect(group.invocationCount == 64)
        #expect(group.memoryLengths == [16, 16, 32])
        #expect(throws: GpuValidationError.self) {
            _ = try MetalComputeWorkgroup(threads: [8, 4, 2], memory: [1, 16, 17],
                                         staticMemory: 17, limits: limits)
        }
        #expect(throws: GpuValidationError.self) {
            _ = try MetalComputeWorkgroup(threads: [1, 1, 1], memory: [.max], limits: limits)
        }
        #expect(throws: GpuValidationError.self) {
            _ = try MetalComputeWorkgroup(threads: [1, 1, 1], staticMemory: .max, limits: limits)
        }
    }

    @Test func largeProductsDoNotWrapAndZeroDispatchesDoNoWork() throws {
        var limits = GpuDeviceLimits.defaults
        limits.maxComputeWorkgroupSizeX = .max
        limits.maxComputeWorkgroupSizeY = .max
        limits.maxComputeWorkgroupSizeZ = .max
        limits.maxComputeInvocationsPerWorkgroup = 512
        limits.maxComputeWorkgroupsPerDimension = 400
        for threads: SIMD3<UInt32> in [[0, 1, 1], [1, 1, 0], [1, 513, 1], [8, 8, 9], [.max, .max, .max]] {
            #expect(throws: GpuValidationError.self) {
                _ = try MetalComputeWorkgroup(threads: threads, limits: limits)
            }
        }
        let group = try MetalComputeWorkgroup(threads: [8, 8, 8], limits: limits)
        #expect(try group.shouldDispatch([400, 1, 400]))
        for groups: SIMD3<UInt32> in [[0, 1, 1], [1, 0, .max], [1, 2, 0]] {
            #expect(try !group.shouldDispatch(groups))
        }
        #expect(throws: GpuValidationError.self) { _ = try group.shouldDispatch([400, 401, 1]) }
    }

    #if canImport(Metal)
    @Test func directIndirectAndImmediateChangesReachTheSameComputeEncoder() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let queue = try #require(device.makeCommandQueue())
        let uploads = MetalUploadQueue(queue)
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .compute, type: .buffer(type: .storage(readOnly: false)))
        ]], features: [], immediateSize: 4)
        let lib = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        kernel void add(constant uint& step [[buffer(0)]],
                        device uint* result [[buffer(1)]],
                        threadgroup uint* scratch [[threadgroup(0)]],
                        uint index [[thread_position_in_grid]],
                        uint thread [[thread_index_in_threadgroup]]) {
            scratch[thread] = step + index;
            threadgroup_barrier(mem_flags::mem_threadgroup);
            result[index] += scratch[1u - thread];
        }
        """, on: device)
        let function = try #require(lib.makeFunction(name: "add"))
        let pipeline = try MetalComputePipeline(function: function, layout: layout,
                                                threads: [2, 1, 1], memory: [8])
        let output = try #require(device.makeBuffer(length: 16, options: .storageModeShared))
        let values = output.contents().bindMemory(to: UInt32.self, capacity: 4)
        values.initialize(repeating: 0, count: 4)
        let group = try MetalBindGroup(device: device, layout: layout, group: 0,
                                       resources: [0: .buffer(.init(output, usage: .storage))])
        let indirect = try MetalBufferStore(device: device, size: 16, usage: [.indirect, .copyDst])
        _ = try uploads.writeBuffer(indirect, data: [0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0])
        let recording = try uploads.makeRecording()
        var closed: MetalComputePass?
        let supportsIndirect = MetalCapabilities(device: device, includeCounters: false).supportsIndirectFirstInstance
        try recording.withComputePass { pass in
            closed = pass
            try pass.setBindGroup(group, index: 0)
            try pass.setPipeline(pipeline)
            try pass.setImmediates(bytes: [7, 0, 0, 0])
            try pass.dispatchWorkgroups(x: 2)
            try pass.dispatchWorkgroups(x: 0)
            try pass.setImmediates(bytes: [11, 0, 0, 0])
            if supportsIndirect { try pass.dispatchWorkgroupsIndirect(indirect, offset: 4) }
            else { try pass.dispatchWorkgroups(x: 2) }
        }
        let handle = try #require(closed)
        #expect(throws: GpuValidationError.self) { try handle.dispatchWorkgroups(x: 1) }
        try uploads.submit([recording])
        recording.commandBuffer.waitUntilCompleted()
        #expect(recording.commandBuffer.status == .completed)
        #expect(Array(UnsafeBufferPointer(start: values, count: 4)) == [20, 18, 24, 22])
    }

    @Test func failedDynamicOffsetClearsThePreviousBindingUntilReplaced() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let uploads = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .compute, type: .buffer(
                type: .storage(readOnly: false), hasDynamicOffset: true))
        ]], features: [])
        let library = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        kernel void bump(device uint* words [[buffer(0)]]) { words[0] += 1; }
        """, on: device)
        let function = try #require(library.makeFunction(name: "bump"))
        let pipeline = try MetalComputePipeline(function: function, layout: layout, threads: [1, 1, 1])
        let output = try #require(device.makeBuffer(length: 512, options: .storageModeShared))
        let words = output.contents().bindMemory(to: UInt32.self, capacity: 128)
        words.initialize(repeating: 0, count: 128)
        let group = try MetalBindGroup(device: device, layout: layout, group: 0,
                                       resources: [0: .buffer(.init(output, usage: .storage, size: 4))])
        let recording = try uploads.makeRecording()
        try recording.withComputePass { pass in
            try pass.setPipeline(pipeline)
            try pass.setBindGroup(group, index: 0, offsets: [0])
            try pass.dispatchWorkgroups(x: 1)
            #expect(throws: GpuValidationError.self) { try pass.setBindGroup(group, index: 0) }
            for _ in 0..<2 {
                #expect(throws: GpuValidationError.self) { try pass.dispatchWorkgroups(x: 1) }
            }
            try pass.setBindGroup(group, index: 0, offsets: [256])
            try pass.dispatchWorkgroups(x: 1)
        }
        try uploads.submit([recording])
        recording.commandBuffer.waitUntilCompleted()
        #expect(words[0] == 1)
        #expect(words[64] == 1)
    }

    @Test func recordingCannotBeSubmittedDuringAnOpenPass() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = try #require(device.makeCommandQueue())
        let uploads = MetalUploadQueue(queue)
        let recording = try uploads.makeRecording()
        #expect(throws: GpuValidationError.self) {
            try recording.withComputePass { _ in _ = try uploads.submit([recording]) }
        }
        #expect(!recording.submitted)
        #expect(throws: GpuValidationError.self) {
            try recording.withComputePass { _ in try recording.withComputePass { _ in } }
        }
        try recording.withComputePass { _ in }
        try uploads.submit([recording])
        recording.commandBuffer.waitUntilCompleted()
        #expect(recording.commandBuffer.status == .completed)
    }
    #endif
}
