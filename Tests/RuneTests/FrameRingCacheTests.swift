import Foundation
import Testing
@testable import Rune

@Suite("Frame ring budgets and multi-shot scrubbing")
struct FrameRingCacheTests {
    private static let mib: UInt64 = 1024 * 1024

    private final class ReleaseCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var total = 0
        var count: Int { lock.withLock { total } }
        func increment() { lock.withLock { total += 1 } }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private func frame(_ id: UInt64, _ key: FrameKey, _ memory: FrameMemory,
                       _ releases: ReleaseCounter) throws -> VideoFrame {
        let bytes = try ByteFrame(width: 1, height: 1, format: .bgra, color: .srgb,
                                  planes: [Data([0, 0, 0, 255])])
        return try VideoFrame.builderFromBytes(bytes, frameId: id)
            .streamId(key.streamId).frameIndex(key.frame)
            .residentMemory(memory).onRelease { releases.increment() }.build()
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func cpuAndGPUCapsRecencyAndRejections() throws {
        let budget = FrameBudget.hd1080p.withMaxFrames(3).withMaxBytes(48)
            .withMaxGPUBytes(24).withMaxCPUBytes(32)
        let cache = FrameRingCache(budget: budget)
        let releases = ReleaseCounter()
        let keys = (0..<5).map { FrameKey(streamId: 1, rawFrame: Int64($0)) }
        cache.insert(keys[0], frame: try frame(0, keys[0], .cpu(16), releases))
        cache.insert(keys[1], frame: try frame(1, keys[1], .gpu(24), releases))
        #expect(cache.get(keys[0])?.id == 0)
        #expect(cache.peek(keys[1])?.id == 1)
        cache.insert(keys[2], frame: try frame(2, keys[2], .gpu(24), releases))
        #expect(cache.get(keys[1]) == nil)
        #expect(cache.stats.residentMemory == FrameMemory(cpuBytes: 16, gpuBytes: 24))
        #expect(cache.stats.evictions == 1)
        #expect(cache.stats.hits == 1 && cache.stats.misses == 1)
        let rejected = cache.insert(keys[0], frame: try frame(3, keys[0], .gpu(25), releases))
        #expect(rejected == .rejectedOverBudget)
        #expect(cache.peek(keys[0])?.id == 0)
        #expect(cache.setBudget(budget.withMaxCPUBytes(8)) == 1)
        #expect(cache.contains(keys[2]))
        #expect(cache.setBudget(budget.withMaxFrames(0)) == 1)
        guard case .backpressured(.budgetDisabled) = cache.acquireDecode(keys[0], priority: .playhead,
                                                                         estimated: .cpu(1)) else {
            Issue.record("A disabled budget must reject all tickets")
            return
        }
        #expect(releases.count == 4)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func ticketLifetimeForeignCacheAndPreemption() throws {
        let budget = FrameBudget.uhd4K.withMaxInFlight(3).withMaxGPUBytes(16)
        let cache = FrameRingCache(budget: budget)
        let other = FrameRingCache(budget: budget)
        let keys = (0..<3).map { FrameKey(streamId: 2, rawFrame: Int64($0)) }
        let releases = ReleaseCounter()
        guard case .admitted(let a) = cache.acquireDecode(keys[0], priority: .neighbor, estimated: .gpu(8)),
              case .admitted(let b) = cache.acquireDecode(keys[1], priority: .cutNeighbor, estimated: .gpu(8)),
              case .admitted(let c) = other.acquireDecode(keys[2], priority: .playhead, estimated: .gpu(16)),
              case .alreadyInFlight = cache.acquireDecode(keys[0], priority: .playhead, estimated: .gpu(8)),
              case .backpressured(.memoryBudgetFull) = cache.acquireDecode(keys[2], priority: .playhead,
                                                                            estimated: .gpu(16)) else {
            Issue.record("Unexpected decode admission sequence")
            return
        }
        #expect(!a.isCancelled)
        #expect(b.cancelToken.isCancelled)
        #expect(cache.stats.reservedMemory == .gpu(16))
        #expect(cache.stats.activeInFlight == 1)
        #expect(cache.cancelKey(keys[1]) == 0)
        #expect(other.completeDecode(a, frame: try frame(0, a.key, .gpu(8), releases)) == .discardedCancelled)
        #expect(other.stats.inFlight == 1)
        #expect(cache.completeDecode(b, frame: try frame(1, b.key, .gpu(8), releases)) == .discardedCancelled)
        #expect(cache.completeDecode(a, frame: try frame(2, a.key, .gpu(8), releases)) == .cached(evicted: 0))
        #expect(cache.completeDecode(a, frame: try frame(3, a.key, .gpu(8), releases)) == .discardedCancelled)
        #expect(other.completeDecode(c, frame: try frame(4, c.key, .gpu(16), releases)) == .cached(evicted: 0))
        #expect(cache.stats.reservedMemory == .zero)
        #expect(cache.stats.discardedStale == 2)
        #expect(cache.clear() == 1)
        #expect(other.clear() == 1)
        #expect(releases.count == 5)
    }

    @Test func warmupPreservesClipOrderWhenCutDistancesSaturate() throws {
        let first = try #require(TimelineClip(streamId: 1, timeline: 100..<120))
        let second = try #require(TimelineClip(streamId: 2, timeline: 50..<70))
        let last = try #require(TimelineClip(streamId: 3, timeline: -120 ..< -100))
        let previous = try #require(TimelineClip(streamId: 4, timeline: -70 ..< -50))
        let window = NeighborWindow(behind: 0, ahead: 0, maxWarmStreams: 1)
        let ahead = buildWarmupPlan(playhead: FrameIndex(.min), direction: .forward,
                                    clips: [first, second], window: window)
        let behind = buildWarmupPlan(playhead: FrameIndex(.max), direction: .backward,
                                     clips: [last, previous], window: window)
        #expect(ahead.warmStreams == [1])
        #expect(behind.warmStreams == [3])
        #expect(buildWarmupPlan(playhead: 0, direction: .forward, clips: [first, second],
                               window: window).warmStreams == [2])
        #expect(buildWarmupPlan(playhead: 0, direction: .backward, clips: [last, previous],
                               window: window).warmStreams == [4])
    }

    @Test func clipBoundsAndColdGaps() throws {
        #expect(TimelineClip(streamId: 9, timelineStart: 15, timelineEnd: 10) == nil)
        let clip = try #require(TimelineClip(streamId: 1, timelineStart: -20, timelineEnd: 5, sourceStart: 100))
        #expect(clip.length == 25)
        #expect(clip.contains(-20) && !clip.contains(5))
        #expect(clip.sourceFrame(4) == 124)
        let next = try #require(TimelineClip(streamId: 2, timeline: 30..<50))
        let gap = buildWarmupPlan(playhead: 15, direction: .backward, clips: [clip, next])
        #expect(gap.playhead == nil)
        #expect(gap.warmStreams == [1, 2])
        #expect(gap.desiredFrames.isEmpty)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func multiShotScrubbingBoundsMemoryAndWarmsAdjacentClips() throws {
        var clips = [TimelineClip]()
        for i: Int64 in 0..<5 {
            let clip = TimelineClip(streamId: UInt64(i + 1) * 10, timelineStart: FrameIndex(i * 30),
                                    timelineEnd: FrameIndex((i + 1) * 30), sourceStart: FrameIndex((i + 1) * 100))
            clips.append(try #require(clip))
        }
        let budget = FrameBudget(maxFrames: 8, maxBytes: 192 * Self.mib, maxInFlight: 3)
        let cache = FrameRingCache(budget: budget)
        let window = NeighborWindow(behind: 2, ahead: 4, maxWarmStreams: 3)
        let memory: FrameMemory = .gpu(24 * Self.mib)
        let releases = ReleaseCounter()
        var produced: UInt64 = 0
        var tickets: [DecodeTicket] = []
        var position: Int64 = 0, step: Int64 = 3
        let first = cache.planWarmup(playhead: 28, direction: .forward, clips: clips, window: window)
        #expect(first.warmStreams == [10, 20])
        #expect(first.playhead?.key == FrameKey(streamId: 10, frame: 128))
        #expect(first.desiredFrames.contains { $0.key == FrameKey(streamId: 20, frame: 200)
                                               && $0.priority == .cutNeighbor })

        func complete(_ ticket: DecodeTicket) throws -> CompleteOutcome {
            produced += 1
            return cache.completeDecode(ticket, frame: try frame(produced, ticket.key, memory, releases))
        }
        for _ in 0..<240 {
            let plan = cache.planWarmup(playhead: FrameIndex(position), direction: ScrubDirection(delta: step),
                                        clips: clips, window: window)
            #expect(plan.warmStreams.count <= window.maxWarmStreams)
            for ticket in tickets where ticket.isCancelled {
                #expect(try complete(ticket) == .discardedCancelled)
            }
            tickets.removeAll { $0.isCancelled }
            for cold in plan.coldStreams { #expect(cache.evictStream(cold) <= budget.maxFrames) }
            if let ticket = tickets.popLast() {
                guard case .cached = try complete(ticket) else {
                    Issue.record("A warm reservation failed to commit")
                    return
                }
            }
            acquire: for request in plan.missingFrames {
                switch cache.acquireDecode(request.key, priority: request.priority, estimated: memory) {
                case .admitted(let ticket): tickets.append(ticket)
                case .backpressured: break acquire
                case .alreadyCached, .alreadyInFlight: continue
                }
            }
            let stats = cache.stats
            #expect(stats.residentFrames <= budget.maxFrames)
            #expect(stats.residentMemory.totalBytes <= budget.maxBytes)
            #expect(stats.inFlight <= budget.maxInFlight)
            position += step
            if position >= 145 { step = -4 } else if position <= 4 { step = 3 }
        }
        cache.cancelAllInFlight()
        tickets.removeAll()
        cache.clear()
        #expect(cache.stats.reservedMemory.isEmpty)
        #expect(cache.stats.residentMemory.isEmpty)
        #expect(cache.stats.discardedStale > 0)
        #expect(releases.count == Int(produced))
    }
}
