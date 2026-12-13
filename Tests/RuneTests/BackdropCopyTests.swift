import Testing
@testable import Rune

@Suite("Backdrop copy plans and attachment access")
struct BackdropCopyTests {
    typealias Schedule = BackdropBlurSchedule
    typealias Rect = BackdropBlurSchedule.CopyRect
    typealias Path = BackdropCopyPath

    @Test func sampledBlitsAreExclusiveToEligibleMetalSources() {
        for backend: GpuBackend in [.metal, .vulkan, .dx12, .gl, .webGpu, .software] {
            for ready in [false, true] {
                func path(_ usage: GpuTextureUsage) -> Path? {
                    Path.select(usage: usage, backend: backend, blitReady: ready)
                }
                let blit = backend == .metal && ready
                #expect(path([.copySrc, .textureBinding]) == (blit ? .renderPassBlit : .copyTexture))
                #expect(path(.textureBinding) == (blit ? .renderPassBlit : nil))
                #expect(path(.copySrc) == .copyTexture)
                #expect(path([.renderAttachment, .copyDst]) == nil)
                #expect(path([]) == nil)
            }
        }
        for format: GpuTextureFormat in [.rgba8Unorm, .rgba8UnormSrgb, .bgra8Unorm, .bgra8UnormSrgb,
                                          .rgba16Float, .rgb10a2Unorm, .rgba32Float, .r32Float] {
            #expect(Path.supportsBlit(format))
        }
        for format: GpuTextureFormat in [.rgba8Uint, .rgba8Sint, .depth32Float, .stencil8, .rgb10a2Uint,
                                          .depth24PlusStencil8, .r32Uint] {
            #expect(!Path.supportsBlit(format))
        }
    }

    @Test func textureViewsRequireTheSameColorStorageAndOneSample() {
        let plain = MetalWriteCheck.Target(format: .rgba8UnormSrgb, size: .init(width: 10, height: 12))
        #expect(Path.sampleable(plain, view: .rgba8Unorm))
        #expect(Path.sampleable(plain, view: .rgba8UnormSrgb))
        #expect(!Path.sampleable(plain, view: .bgra8Unorm))
        var texture = plain
        texture.dimension = .d3
        #expect(!Path.sampleable(texture, view: .rgba8Unorm))
        texture = plain
        texture.size.depthOrArrayLayers = 2
        #expect(!Path.sampleable(texture, view: .rgba8Unorm))
        texture = plain
        texture.samples = 4
        #expect(!Path.sampleable(texture, view: .rgba8Unorm))
        texture = plain
        texture.mips = 0
        #expect(!Path.sampleable(texture, view: .rgba8Unorm))
    }

    @Test func packedOffsetsRespectTheInstanceRange() throws {
        let offsets: [SIMD2<Int32>] = [
            [0, 0], [1, 0], [0, 1], [-1, -1], [24, -18], [-15, 25],
            [-16_383, 16_383], [16_383, -16_383], [-32_768, -32_768],
            [-32_768, 32_767], [32_767, -32_768], [32_767, 32_766], [32_766, 32_767]
        ]
        for delta in offsets {
            let packed = try #require(Schedule.packTexelOffset(delta))
            #expect(packed < UInt32.max)
            #expect(Schedule.unpackTexelOffset(packed) == delta)
        }
        let invalid: [SIMD2<Int32>] = [
            [32_767, 32_767], [-32_769, 0], [32_768, 0], [0, -32_769], [0, 32_768], [.min, 0], [0, .max]
        ]
        for delta in invalid { #expect(Schedule.packTexelOffset(delta) == nil) }
        let huge = Rect(source: [.max, 0], destination: .zero, size: [1, 1])
        #expect(huge.texelOffset == nil)
        #expect(huge.packedOffset == nil)
        #expect(!Schedule.CopyPlan.single(huge).allOffsetsPackable)
    }

    @Test func fullCopiesClampAndPartialPlansPreserveOutsidePixels() throws {
        typealias Size = SIMD2<UInt32>
        func plan(_ rects: [SIMD4<Float>]? = nil, origin: SIMD2<Float> = .zero,
                  source: Size = [128, 128], offset: Size = .zero,
                  size: Size = [128, 128]) -> Schedule.CopyPlan {
            Schedule.planCopy(rects, origin: origin, source: source, copyOrigin: offset, copySize: size)
        }
        let full = plan(origin: [-10, -20], source: [100, 100], size: [80, 80])
        #expect(full == .single(Rect(source: [10, 20], destination: .zero, size: [80, 80])))
        #expect(full.clearsDestination(inLayer: false, size: [80, 80]))
        #expect(full.clearsDestination(inLayer: true, size: [80, 80]))
        let shifted = plan(origin: [15, 25], source: [40, 30])
        #expect(shifted == .single(Rect(source: .zero, destination: [15, 25], size: [40, 30])))
        #expect(!shifted.clearsDestination(inLayer: false, size: [128, 128]))
        #expect(shifted.clearsDestination(inLayer: true, size: [128, 128]))
        #expect(plan(origin: [200, 0], source: [40, 30]) == .empty)
        #expect(plan(origin: [.nan, 0]) == .empty)
        #expect(plan([]) == .empty)
        #expect(plan([[0, 0, 0, 8], [2, 3, -4, 9]]) == .empty)
        #expect(plan([[10, 10, 30, 30], [30, 10, 50, 30]]) ==
                .single(Rect(source: [10, 10], destination: [10, 10], size: [40, 20])))
        // At exactly twice the sum of the source areas a single copy wins.
        #expect(plan([[0, 0, 4, 4], [12, 0, 16, 4]]) ==
                .single(Rect(source: .zero, destination: .zero, size: [16, 4])))
        let far = plan([[0, 0, 8, 8], [120, 120, 128, 128]])
        #expect(far == .many([Rect(source: .zero, destination: .zero, size: [8, 8]),
                              Rect(source: [120, 120], destination: [120, 120], size: [8, 8])]))
        let fractional = plan([[30, 32, 50, 50], [115, 123, 127, 127]],
                              origin: [5.3, 28], offset: [30, 10])
        var rectangles = [Rect]()
        fractional.forEach { rectangles.append($0) }
        try #require(rectangles.count == 2)
        for rect in rectangles + [rectangles[0].union(rectangles[1])] {
            #expect(rect.texelOffset == [24, -18])
        }
        #expect(fractional.allOffsetsPackable)
        let extreme = plan(origin: [-45_000, 0], source: [60_000, 128])
        #expect(!extreme.allOffsetsPackable)
        let overflow = plan([[0, 0, 5e9, 5e9], [0, 0, 5e9, 5e9]], source: [.max, .max], size: [.max, .max])
        #expect(overflow == .single(Rect(source: .zero, destination: .zero, size: [.max, .max])))
    }
}
