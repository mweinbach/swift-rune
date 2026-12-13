import Foundation
import Testing
@testable import Rune

@Suite("Windows graphics driver binary storage")
struct WindowsProgramCacheTests {
    @Test func diskCacheRejectsRelativeNetworkAndDeviceRoots() {
        for value: String? in [
            nil, "", "\\relative", "relative", "D:", "D:cache", "D:\\", "/var/cache",
            "\\\\host\\share", "\\\\?\\D:\\tmp", "\\\\.\\pipe\\input",
            "D:\\cache:x", "D:\\cache\\..\\x", "D:\\cache\\.", "D:\\cache ",
            "C:\\cache\0binary", "1:\\root", "Å:\\root",
        ] {
            #expect(PipelineCache.windowsCacheRoot(value) == nil)
        }
        #expect(PipelineCache.windowsCacheRoot("z:/Users/José/AppData/Local/") == "z:\\Users\\José\\AppData\\Local")
        #expect(PipelineCache.windowsCacheRoot("C:\\缓存\\Local") == "C:\\缓存\\Local")
    }

    #if os(Windows) && canImport(CRuneGL)
    @Test func archiveReplacesOnlyCompleteDriverPayloads() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("Rune-缓存-" + UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let key = [UInt8](repeating: 42, count: 32)
        let other = [UInt8](repeating: 43, count: 32)
        let first = try PipelineCache.write(directory: directory, key: key, payload: [1], policy: .shared(maxBins: 8))
        #expect(PipelineCache.read(first, expectedKey: key)?.bytes == [1])
        #expect(PipelineCache.read(first, expectedKey: other) == nil)
        let replaced = try PipelineCache.write(directory: directory, key: key, payload: [2, 3],
                                               policy: .shared(maxBins: 8))
        #expect(first == replaced)
        #expect(PipelineCache.read(first, expectedKey: key)?.bytes == [2, 3])
        var corrupt = try Data(contentsOf: first)
        corrupt[corrupt.endIndex - 1] ^= 42
        try corrupt.write(to: first)
        #expect(PipelineCache.read(first, expectedKey: key) == nil)
        #expect(PipelineCache.read(directory, expectedKey: key) == nil)
        #expect(try manager.contentsOfDirectory(atPath: directory.path) == [first.lastPathComponent])
    }
    #endif
}
