import Testing
@testable import Rune

@Suite("GPU allocator policy and system library lifetime")
struct GpuAllocatorPolicyTests {
    @Test func authoredDefaultAndEquivalentManualRangeShareAnEffectivePolicy() {
        let store = GpuMemoryPolicyStore()
        let expected: Range<UInt64> = 4_194_304..<8_388_608
        let authored = GpuMemoryPolicy.manual(blockSize: expected)
        #expect(store.current() == .memoryUsage)
        #expect(store.current().normalized == authored)
        #expect(store.hints() == .manual(suballocatedDeviceMemoryBlockSize: expected))
        #expect(!store.choose(authored))
        #expect(store.current() == authored)
        #expect(!store.choose(.memoryUsage))
        #expect(store.current() == .memoryUsage)
        #expect(store.choose(.performance))
        #expect(store.hints() == .performance)
        #expect(store.choose(.manual(blockSize: 0..<0)))
        #expect(!store.choose(.manual(blockSize: 1..<1)))
        #expect(store.hints() == .manual(suballocatedDeviceMemoryBlockSize: 1..<1))
    }

    @Test func rawAllocatorBoundsDoNotWrapOrConstructNegativeLengthRanges() {
        #expect(GpuMemoryPolicy.normalizeBlockSize(start: 0, end: 0) == 1..<1)
        #expect(GpuMemoryPolicy.normalizeBlockSize(start: 0, end: 75) == 1..<75)
        #expect(GpuMemoryPolicy.normalizeBlockSize(start: 800, end: 50) == 800..<800)
        #expect(GpuMemoryPolicy.normalizeBlockSize(start: .max, end: 0) == UInt64.max..<UInt64.max)
        #expect(GpuMemoryPolicy.normalizeBlockSize(start: 1, end: .max) == 1..<UInt64.max)
    }

    @Test func systemModuleCacheDoesNotHoldItsLockAcrossLoaderCallbacks() {
        let cache = SystemDllCache()
        var released: [UInt] = []
        let module = cache.getOrLoad("D3D11.DLL", load: { name in
            #expect(name == "D3D11.DLL")
            let nested = cache.getOrLoad("d3d11.dll", load: { _ in 41 }, free: { _ in Issue.record("Duplicate inner handle") })
            #expect(nested == 41)
            return 42
        }, free: { duplicate in
            released.append(duplicate)
            let existing = cache.getOrLoad("d3d11.DLL", load: { _ in nil }, free: { _ in Issue.record("Unexpected duplicate") })
            #expect(existing == 41)
        })
        #expect(module == 41 && released == [42])
        #expect(D3d11InteropPolicy.systemDllCacheKey("ÄBC.dll") == "Äbc.dll")
        for name in ["", "path/file.dll", "x:module", "a\\b", "a\0b"] {
            let absent = cache.getOrLoad(name, load: { _ in Issue.record("Invalid path reached the loader"); return 0 },
                                         free: { _ in Issue.record("Unexpected release") })
            #expect(absent == nil)
        }
    }
}
