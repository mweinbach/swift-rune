import Foundation
import Testing
@testable import Rune

@Suite("Video grade target and pipeline caches")
struct GradePoolTests {
    @Test func pingPongAvoidsAllocationChurn() throws {
        let bytes = targetByteSize(width: 1920, height: 1080, format: .rgba16Float)
        #expect(bytes == 1920 * 1080 * 8)
        let pool = TargetPool<Int>(budgetBytes: 2 * bytes)
        var next = 0
        for _ in 0..<120 {
            let pair = try pool.acquirePair(width: 1920, height: 1080, format: .rgba16Float) {
                next += 1
                return next
            }
            #expect(pair[0] != pair[1])
            #expect(pool.texture(pair[0]) != pool.texture(pair[1]))
            #expect(pool.stats.inUseBytes == bytes * 2 && pool.stats.idleBytes == 0)
            pool.releaseAll()
        }
        #expect(next == 2)
        #expect(pool.stats.allocations == 2 && pool.stats.evictions == 0)
        #expect(pool.stats.acquisitions == 240 && pool.stats.cacheHits == 238)
        #expect(pool.stats.allocatedBytes == bytes * 2 && pool.stats.inUseBytes == 0)
        #expect(pool.stats.idleBytes == bytes * 2)
        pool.clear()
        #expect(pool.stats.totalTextures == 0 && pool.stats.evictions == 2)
    }

    @Test func evictionKeepsLiveSlotNumbersAndPairFailuresRelease() throws {
        let small = targetByteSize(width: 64, height: 64, format: .rgba16Float)
        let large = targetByteSize(width: 128, height: 64, format: .rgba16Float)
        let pool = TargetPool<Int>(budgetBytes: 2 * large)
        var next = 0
        func acquire(_ width: UInt32) throws -> Int {
            try pool.acquireOne(width: width, height: 64, format: .rgba16Float) {
                next += 1
                return next
            }
        }
        let oldA = try acquire(64), oldB = try acquire(64)
        #expect(pool.view(oldA) == 1 && pool.view(oldB) == 2)
        pool.releaseAll()
        let a = try acquire(128)
        let stable = pool.texture(a)
        let b = try acquire(128)
        #expect(a != b && pool.texture(a) == stable)
        #expect(pool.stats.evictions == 2 && pool.stats.allocatedBytes == large * 2)
        #expect(throws: GradeError.poolBudgetExceeded(required: large * 3, budget: large * 2)) {
            try acquire(128)
        }
        pool.setBudgetBytes(small)
        #expect(pool.texture(a) == stable && pool.texture(b) != nil)
        pool.releaseAll()
        #expect(pool.stats.allocatedBytes == 0 && pool.stats.totalTextures == 0)
        #expect(throws: GradeError.poolBudgetExceeded(required: small * 2, budget: small)) {
            try pool.acquirePair(width: 64, height: 64, format: .rgba16Float) { 1 }
        }
        #expect(pool.stats.inUseBytes == 0)
        #expect(throws: GradeError.zeroDimensions) { try acquire(0) }
        #expect(targetByteSize(width: .max, height: .max, format: .rgba32Float) == .max)
    }

    @Test func idleExpirationAndFormatFallback() throws {
        let pool = TargetPool<Int>()
        pool.setMaxIdleFrames(3)
        let slot = try pool.acquireOne(width: 32, height: 32, format: .rgba8Unorm) { 44 }
        for _ in 0..<3 { pool.releaseAll() }
        #expect(pool.texture(slot) == 44)
        pool.releaseAll()
        #expect(pool.texture(slot) == nil && pool.stats.evictions == 1)
        for render in [true, false] {
            for sample in [true, false] {
                for filter in [true, false] {
                    let config = GradeConfig.forAdapter(canRenderRGBA16F: render, canSampleRGBA16F: sample,
                                                        canFilterRGBA16F: filter)
                    let wanted: GpuTextureFormat = render && sample && filter ? .rgba16Float : .rgba8Unorm
                    #expect(config.intermediateFormat == wanted && config.lutFormat == wanted)
                }
            }
        }
    }

    @Test func boundedCacheEvictsLeastRecentlyUsedAfterSuccessfulCompile() {
        let cache = GradeResourceCache<String, Int>(limit: 2)
        #expect(cache.get("first") { 1 } == 1)
        #expect(cache.get("second") { 2 } == 2)
        #expect(cache.get("first") { 9 } == 1)
        #expect(throws: GradeError.gpu("failure")) {
            try cache.get("third") { throw GradeError.gpu("failure") }
        }
        #expect(cache.stats.evictions == 0)
        #expect(cache.get("third") { 3 } == 3)
        #expect(cache.get("first") { 8 } == 1)
        #expect(cache.get("second") { 4 } == 4)
        #expect(cache.stats.cachedPipelines == 2 && cache.stats.compiles == 4)
        #expect(cache.stats.hits == 2 && cache.stats.evictions == 2)
    }

    @Test func keysCanonicalizeDefinesAndIgnoreUniforms() throws {
        let src = "fn grade_custom(a: vec4f, b: vec4f, uv: vec2f, p: array<vec4f,4>) -> vec4f { return a; }"
        let a = CustomPass(src).withDefine("A", "1.0").withDefine("B", "2.0")
        let b = CustomPass(src).withDefine("B", "2.0").withDefine("A", "1.0").withParams([.one])
        let key = PipelineKey.forCustom(a, format: .rgba16Float)
        #expect(key == .forCustom(b, format: .rgba16Float))
        #expect(key != .forCustom(b.withDefine("C", "3.0"), format: .rgba16Float))
        #expect(key != .forCustom(a, format: .rgba8Unorm))
        let tri = PipelineKey.forBuiltin(.lutTrilinear, format: .rgba16Float)
        let tetra = PipelineKey.forBuiltin(.lutTetrahedral, format: .rgba16Float)
        #expect(tri.shaderHash == tetra.shaderHash && tri.variantHash != tetra.variantHash)
        #expect(try a.composeWGSL() == b.composeWGSL())
        #expect(try b.composeWGSL().hasPrefix("const A = 1.0;\nconst B = 2.0;\n"))
        for (name, value) in [("", "0"), ("1BAD", "1.0"), ("NAME!", "1.0"), ("OK", "1.0; hack()"),
                              ("OK", "1.0\nfn evil() {}"), ("OK", "0 //"), ("OK", "/* comment */"),
                              ("OK", String(repeating: "1", count: 65)), (String(repeating: "a", count: 65), "1")] {
            #expect(throws: GradeError.self) { try a.withDefine(name, value).composeWGSL() }
        }
    }
}
