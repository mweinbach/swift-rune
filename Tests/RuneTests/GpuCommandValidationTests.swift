import Testing
@testable import Rune

@Suite("GPU command range and texture initialization")
struct GpuCommandValidationTests {
    @Test func indirectRangesAreCheckedBeforeRecordingAnyDraw() throws {
        typealias Check = IndirectDispatchValidator
        #expect(Check.dispatchOffsetAlignment == 4)
        #expect(Check.dispatchArgsSize == 12)
        #expect(IndirectDrawKind.draw.stride == 16)
        #expect(IndirectDrawKind.drawIndexed.stride == 20)
        #expect(try Check.validateDispatch(usage: [.storage, .indirect], offset: 4, bufferSize: 16).get() == 4)
        for kind in [IndirectDrawKind.draw, .drawIndexed] {
            func draw(_ offset: UInt64, _ count: UInt32, _ size: UInt64,
                      usage: GpuBufferUsage = [.indirect, .copyDst]) -> Result<Int, Check.ValidationError> {
                Check.validateDraw(callName: "multi_draw", kind: kind, usage: usage,
                                   offset: offset, count: count, bufferSize: size)
            }
            let end = 8 + 3 * kind.stride
            #expect(try draw(8, 3, end).get() == 8)
            #expect(try draw(end, 0, end).get() == Int(end))
            #expect(throws: Check.ValidationError.self) { try draw(8, 3, end - 1).get() }
            #expect(throws: Check.ValidationError.self) { try draw(8, 3, end, usage: .storage).get() }
            #expect(throws: Check.ValidationError.self) { try draw(6, 0, end).get() }
            #expect(throws: Check.ValidationError.self) { try draw(end + 4, 0, end).get() }
            #expect(throws: Check.ValidationError.self) { try draw(.max - 3, 1, .max).get() }
            #expect(throws: Check.ValidationError.self) { try draw(UInt64(Int.max) - 3, 1, .max).get() }
        }
        #expect(throws: Check.ValidationError.self) {
            try Check.validateDispatch(usage: .indirect, offset: UInt64(Int.max) - 3, bufferSize: .max).get()
        }
    }

    @Test func discardedInitializedSubresourcesStartUninitializedAgain() {
        typealias Init = LazyTextureInit
        for layers: UInt32 in [1, 32, 33, 128] {
            let a = Init.Subresource(mip: 1, layer: layers - 1)
            let b = Init.Subresource(mip: 0, layer: 0)
            let tracker = Init.Tracker.initialized(mips: 2, layers: layers)
            tracker.markDiscarded(.init(mip: 2, layer: 0))
            tracker.markDiscarded(.init(mip: 1, layer: layers))
            #expect(!tracker.hasUninit)
            tracker.markDiscarded(a)
            tracker.markDiscarded(b)
            tracker.markDiscarded(a)
            #expect(tracker.hasUninit && tracker.isUninit(a) && tracker.isUninit(b))
            #expect(tracker.step(.attach(sub: a, load: .load, store: .discard)) == [.promoteLoadToClear])
            #expect(tracker.isUninit(a))
            #expect(tracker.step(.attach(sub: a, load: .load, store: .store)) == [.promoteLoadToClear])
            #expect(!tracker.isUninit(a) && tracker.isUninit(b))
            #expect(tracker.step(.read(.single(mip: 0, layer: 0))) == [.clearSubresource(b)])
            #expect(!tracker.hasUninit)
            tracker.markDiscarded(a)
            let range = Init.SubresourceRange.single(mip: 1, layer: a.layer)
            #expect(tracker.step(.writePartial(range)) == [.clearSubresource(a)])
            tracker.markDiscarded(a)
            #expect(tracker.step(.writeFull(range)).isEmpty)
            #expect(!tracker.hasUninit)
        }
    }

    @Test func discardingOneOfManySlicesDoesNotClearTheOthers() {
        let tracker = LazyTextureInit.Tracker(mips: 5, layers: 37)
        let full = LazyTextureInit.SubresourceRange(baseMip: 0, mips: .max, baseLayer: 0, layers: .max)
        #expect(tracker.step(.writeFull(full)).isEmpty)
        #expect(!tracker.hasUninit)
        let after = LazyTextureInit.Subresource(mip: 2, layer: 27)
        tracker.markDiscarded(after)
        #expect(tracker.step(.read(full)) == [.clearSubresource(after)])
        #expect(tracker.step(.read(full)).isEmpty)
    }
}

@Suite("GPU query slots")
struct GpuQueryCheckTests {
    typealias Check = GpuQueryCheck

    @Test func countTypeAndPassBoundaries() throws {
        #expect(Check.maxQueries == 4096)
        #expect(Check.queryBytes == 8)
        #expect(Check.resolveAlignment == 256)
        #expect(try Check.validateCount(1) == 8)
        #expect(try Check.validateCount(4096) == 32768)
        #expect(throws: GpuValidationError.self) { try Check.validateCount(0) }
        #expect(throws: GpuValidationError.self) { try Check.validateCount(4097) }
        #expect(try Check.validateIndex(actual: .timestamp, expected: .timestamp, count: 4096, index: 4095, call: "write") == 32760)
        #expect(throws: GpuValidationError.self) {
            try Check.validateIndex(actual: .timestamp, expected: .occlusion, count: 4, index: 0, call: "write")
        }
        #expect(throws: GpuValidationError.self) {
            try Check.validateIndex(actual: .timestamp, expected: .timestamp, count: 4, index: 4, call: "write")
        }
        func writes(_ start: UInt32?, _ end: UInt32?, type: GpuQueryKind = .timestamp) throws -> Bool {
            try Check.validateTimestampWrites(actual: type, count: 2, beginning: start, end: end, call: "pass")
        }
        #expect(try !writes(nil, nil))
        #expect(try writes(1, nil))
        #expect(try writes(nil, 0))
        #expect(try writes(1, 0))
        #expect(throws: GpuValidationError.self) { try writes(nil, nil, type: .occlusion) }
        #expect(throws: GpuValidationError.self) { try writes(1, 1) }
        #expect(throws: GpuValidationError.self) { try writes(0, 2) }
        #expect(throws: GpuValidationError.self) { try writes(2, 1) }
    }

    @Test func trackerUsesSlotsOnlyOnceAcrossWordBoundaries() throws {
        var tracker = try GpuOcclusionTracker(queryCount: 130)
        #expect(throws: GpuValidationError.self) { try tracker.end() }
        #expect(throws: GpuValidationError.self) { try tracker.begin(130) }
        for index: UInt32 in [0, 63, 64, 128] {
            #expect(try tracker.begin(index) == Int(index) * 8)
            #expect(throws: GpuValidationError.self) { try tracker.begin(129) }
            #expect(try tracker.end() == Int(index) * 8)
            #expect(throws: GpuValidationError.self) { try tracker.begin(index) }
        }
        #expect(try tracker.begin(129) == 1032)
        let finished = tracker.finish()
        let open = try #require(finished)
        #expect(open.index == 129 && open.offset == 1032)
        #expect(tracker.finish() == nil)
        let span = try #require(Check.occlusionCopySpan(first: 129, count: 1))
        #expect(span.offset == 1032 && span.size == 8)
        #expect(Check.occlusionCopySpan(first: 4096, count: 0)?.size == 0)
    }

    @Test func timeScaleKeepsFullWidthAndSamplingCapabilitiesAreGated() {
        #expect(Check.scaleMachTicksToNS(24_000_000, numer: 125, denom: 3).low == 1_000_000_000)
        #expect(Check.scaleMachTicksToNS(42, numer: 0, denom: 3).low == 42)
        #expect(Check.scaleMachTicksToNS(42, numer: 1, denom: 0).low == 42)
        let large = Check.scaleMachTicksToNS(.max, numer: 125, denom: 3)
        #expect(large.high == 41 && large.low == 12_297_829_382_473_034_369)
        let equal = Check.scaleMachTicksToNS(.max, numer: .max, denom: .max)
        #expect(equal.high == 0 && equal.low == UInt64.max)
        #expect(Check.timestampPeriod(forDevice: "Intel(R) Iris") == 83.333)
        #expect(Check.timestampPeriod(forDevice: "Apple M4") == 1)
        #expect(Check.timestampPeriod(forDevice: "AMD Radeon Pro") == 1)
        for stage in [true, false] {
            let counters = MetalCounterCapabilities(counterSets: ["timestamp", "statistic"], stage: stage,
                                                    blit: true, draw: false, dispatch: true)
            #expect(counters.statisticSet)
            #expect(counters.timestampStage == stage)
            #expect(counters.blitBoundary == stage && counters.dispatchBoundary == stage && !counters.drawBoundary)
        }
        let none = MetalCounterCapabilities(counterSets: ["statistic"], stage: true, blit: true, draw: true, dispatch: false)
        #expect(!none.timestampStage && !none.blitBoundary && !none.drawBoundary && !none.dispatchBoundary)
    }
}
