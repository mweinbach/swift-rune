import Foundation
import RuneRef
import Testing

@Suite("Deferred glyph coverage")
struct DeferredR8AtlasTests {
    private final class Source: R8AtlasSource, @unchecked Sendable {
        private let lock = NSLock()
        private var reads = 0
        let byteCount = 8
        var count: Int { lock.withLock { reads } }

        func makeTexels() -> [UInt8] {
            lock.withLock { reads += 1 }
            return [1, 3, 5, 7, 2, 4, 6, 8]
        }
    }

    @Test func metadataAndEqualityOfSnapshotsPreserveLaziness() {
        let source = Source()
        let page = R8Atlas(width: 4, height: 2, source: source)
        let copy = page
        #expect(copy == page)
        #expect(copy.deferredSource === source)
        #expect(copy.texelCount == 8)
        #expect(copy.materializedByteCount == nil)
        #expect(copy != R8Atlas(width: 2, height: 4))
        #expect(source.count == 0)
        let dense = page.materialized()
        #expect(dense.deferredSource == nil)
        #expect(dense == copy)
        #expect(copy.materializedByteCount == 8)
        #expect(source.count == 1)
    }

    @Test func validationSkipsReadbackAndCPUSamplingMatchesAnEagerPage() throws {
        let source = Source()
        let page = R8Atlas(width: 4, height: 2, source: source)
        let primitive = Primitive.glyph(rect: SIMD4(0, 0, 40, 20), uv: SIMD4(0, 0, 1, 1),
                                        color: SIMD4(repeating: 1), clip: SIMD4(0, 0, 40, 20))
        let scene = RefScene(width: 40, height: 20, glyphPages: [page], primitives: [primitive])
        try scene.validate()
        #expect(scene.glyphAtlas(forPage: 0).deferredSource === source)
        #expect(source.count == 0)
        let actual = try RuneRef.render(scene)
        #expect(source.count == 1)
        var reference = scene
        reference.glyphPages[0] = R8Atlas(width: 4, height: 2, texels: [1, 3, 5, 7, 2, 4, 6, 8])
        let expected = try RuneRef.render(reference)
        #expect(actual == expected)
    }

    @Test func concurrentCPUReadsShareOneMaterialization() async {
        let source = Source()
        let page = R8Atlas(width: 4, height: 2, source: source)
        let total = await withTaskGroup(of: Int.self) { group in
            for i in 0..<64 {
                group.addTask { Int(page.texels[i % 8]) }
            }
            var total = 0
            for await value in group { total += value }
            return total
        }
        #expect(total == 36 * 8)
        #expect(source.count == 1)
    }

    @Test func subscriptMutationAndWholePageReplacementDetachOnlyTheWriter() {
        let source = Source()
        let page = R8Atlas(width: 4, height: 2, source: source)
        var assigned = page
        assigned.texels = [UInt8](repeating: 0, count: 8)
        #expect(assigned.deferredSource == nil)
        #expect(source.count == 0)
        var changed = page
        changed.texels[0] = 9
        changed.texels.withUnsafeMutableBufferPointer { $0[7] = 42 }
        #expect(changed.deferredSource == nil)
        #expect(page.deferredSource === source)
        #expect(changed.texels == [9, 3, 5, 7, 2, 4, 6, 42])
        #expect(page.texels == [1, 3, 5, 7, 2, 4, 6, 8])
        #expect(source.count == 1)
    }
}
