import Foundation
import Testing
@testable import Rune

@Suite("Exact media clocks and decoded frames")
struct MediaFrameTests {
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func rationalBoundaries() throws {
        #expect(FrameRate(0) == nil)
        #expect(FrameRate(24_000, 1_000) == .fps24)
        #expect(RationalTime(1, 0) == nil)
        #expect(RationalTime(Int128.min, UInt128(1) << 127) == RationalTime(-1, 1))
        let almostHalf = try #require(RationalTime(.max, .max))
        #expect(almostHalf < RationalTime(1, 2)!)
        #expect(FrameRate.fps60.frameAtTime(almostHalf) == 29)
        #expect(FrameRate.fps60.frameAtTime(RationalTime(-1, .max)!) == -1)
        #expect(FrameRate.fps60.frameAtTime(RationalTime(.max, 1)!) == FrameIndex(.max))
        #expect(FrameRate.fps60.frameAtTime(RationalTime(.min, 1)!) == FrameIndex(.min))
        #expect(RationalTime(.max, 1)!.checkedAdd(RationalTime(1, 1)!) == nil)
        #expect(almostHalf.toDurationRound() == .milliseconds(500))
        #expect(almostHalf.toDurationFloor() == .nanoseconds(499_999_999))
        let rate = FrameRate.ntsc23_976
        for index: FrameIndex in [FrameIndex(.min), -59, 0, 1, 457_021, FrameIndex(.max)] {
            let pts = rate.frameTime(index)
            #expect(rate.frameAtTime(pts) == index)
            if index >= 0 {
                let firstNanosecond = try #require(pts.toDurationCeil())
                #expect(rate.frameAtDuration(firstNanosecond) == index)
            }
        }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func audioClockDropsAndReanchors() throws {
        var clock = MediaFrameClock.realtime(.ntsc29_97, originFrame: -1)
        #expect(try clock.syncAudio(.zero).frame == -1)
        #expect(try !clock.syncAudioSamples(1, sampleRate: 48_000).frameChanged)
        let jump = try clock.syncAudioPosition(AudioPosition(heardFrames: 48_000, sampleRate: 48_000))
        #expect(jump.frame == 28)
        #expect(jump.droppedFrames == 28)
        #expect(jump.avOffset == RationalTime(971, 30_000))
        #expect(try clock.syncAudio(.zero).droppedFrames == 0)
        #expect(clock.totalDroppedFrames == 28)
        clock.setRate(.fps24)
        #expect(try clock.syncAudioDuration(.seconds(1)).frame == 23)
        #expect(throws: ClockError.zeroSampleRate) { try clock.syncAudioSamples(0, sampleRate: 0) }
        #expect(throws: ClockError.wrongMode(expected: .stepped, actual: .realtime)) { try clock.stepNext() }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func steppedSeekRejectsStaleAndDuplicateReplies() throws {
        var clock = MediaFrameClock.stepped(.fps30, at: -1)
        let old = try clock.registerReadiness(.image)
        let receipt = try clock.stepNext()
        #expect(receipt.frame == 0)
        #expect(clock.isSteppedFrameReady)
        let tokens = try clock.registerReadinessMany([.videoDecoder, .image, .font])
        #expect(try clock.markReady(old) == .stale)
        #expect(try clock.markReady(tokens[0]) == .applied(.pending(remaining: 2)))
        #expect(try clock.markReady(tokens[0]) == .duplicate(.pending(remaining: 2)))
        #expect(try clock.markFailed(tokens[1], reason: "bad image") == .applied(.failed(failed: 1, remaining: 1)))
        #expect(clock.barrier?.pendingByKind(.font) == 1)
        try clock.markReady(tokens[2])
        #expect(clock.barrierStatus?.isFinished == true)
        #expect(!clock.isSteppedFrameReady)
        #expect(clock.barrier?.failures.first?.reason == "bad image")
        clock.setRate(.fps25)
        #expect(clock.receipt?.generation == receipt.generation + 1)
        #expect(try clock.markReady(tokens[2]) == .stale)
        try clock.seekFrame(FrameIndex(.max))
        #expect(try clock.stepNext().frame == FrameIndex(.max))
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func normalizeApertureAndOrientation() throws {
        let size: (UInt32, UInt32) = (720, 480)
        let aperture = try CropRect(codedSize: size, left: 8, top: 0, right: 8, bottom: 0)
        let geom = try DisplayGeometry(codedSize: size, crop: aperture, sampleAspect: SampleAspect(20, 22)!,
                                       orient: .rotate90CW)
        #expect(geom.displaySize == (480, 640))
        #expect(geom.displayAspect == 0.75)
        #expect(SampleAspect(0, 1) == nil)
        #expect(Rotation(degreesCW: -90) == .deg270)
        for tag in UInt8(1)...8 {
            let orient = try #require(Orient.fromExif(tag))
            #expect(orient.then(orient.inverse) == .up)
            let (rotation, flip) = orient.decompose()
            #expect(rotation.withFlip(flip ? .horizontal : .none) == orient)
        }
        #expect(throws: FrameError.invalidCrop) {
            try CropRect(codedSize: size, left: 1, top: 0, right: .max, bottom: 0)
        }
        #expect(throws: FrameError.invalidOrient) {
            try DisplayGeometry(codedSize: size, orient: Orient(m00: 0.5, m01: 0, m10: 0, m11: 1))
        }
    }

    private final class Releases: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private func picture(_ id: UInt64, onRelease: (@Sendable () -> Void)? = nil) throws -> VideoFrame {
        let bytes = try ByteFrame(width: 3, height: 1, format: .rgba, color: .srgb, planes: [
            Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255])
        ])
        let display = try DisplayGeometry(codedSize: (3, 1), crop: CropRect(x: 1, width: 1, height: 1))
        return try VideoFrame(bytes: bytes, frameId: id, display: display, onRelease: onRelease)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func surfaceRetainsFrameAndCropsBeforeFiltering() throws {
        let surface = NativeSurface()
        let releases = Releases()
        var frame: VideoFrame? = try picture(1) { releases.increment() }
        weak let weakFrame = frame
        surface.pushVideoFrame(frame!)
        #expect(surface.latestVideoFrame() === frame)
        frame = nil
        #expect(weakFrame != nil)
        let rect = SIMD4<Float>(0, 0, 4, 4)
        let draw = SurfaceDraw(surface: surface, fit: .fit, beforeInstance: 0, rect: rect, clip: rect)
        var capture = try NativeSurfaceReference.capture([draw], srgbBlend: true)
        surface.clear()
        #expect(releases.count == 0)
        for x: Float in [0.5, 1.5, 2.5, 3.5] {
            #expect(capture[0].shade(SIMD2(x, 1.5)) == SIMD4<Float>(0, 1, 0, 1))
        }
        capture.removeAll()
        #expect(weakFrame == nil)
        #expect(releases.count == 1)
        #if canImport(Metal)
        #expect(MemoryLayout<SurfaceRenderer.Uniforms>.stride == 192)
        #endif
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func croppedGLUniformsRetainTheWebAndDesktopLaneOrder() throws {
        let surface = NativeSurface().filtered(.nearest)
        surface.pushVideoFrame(try picture(2))
        let frame = try #require(surface.currentFrame())
        let draw = SurfaceDraw(surface: surface, fit: .stretch, rect: [7, 8, 13, 15],
                               radii: [2, 3, 4, 5], clip: [1, 5, 11, 19], fade: [13, 12, 11, 10],
                               fadeOrigin: [8, 9], clipFade: [0x4000_3C00, 0x4400_4200, 0x7F00_0000, Float(6).bitPattern],
                               opacity: 0.75)
        let packed = draw.glUniforms(frame: frame, mirrored: true, srgbBlend: true, width: 31, height: 29)
        let expected: [SIMD4<Float>] = [
            [31, 29, 0, 0], draw.rect, draw.rect, draw.radii, draw.clip, draw.fade, [8, 9, 1, 0],
            [3, Float(frame.color.flags), 2, 0.75], [0, -1, -1, 1], [1, 0, 0, 1],
            [1, 2, 3, 4], [0, 0, 0, 1], SIMD4(repeating: 6),
        ]
        #expect(packed == expected)
        #expect(packed.withUnsafeBytes { $0.count } == 13 * 16)
    }

    #if canImport(Metal)
    @Test func nativeAndExtendedMetalUniformOffsetsMatchTheCompiledShaderFields() throws {
        typealias Base = SurfaceRenderer.Uniforms
        typealias Extended = SurfaceRenderer.ExtendedUniforms
        let fields: [(String, PartialKeyPath<Base>)] = [
            ("float4 viewport", \.viewport), ("float4 node", \.node),
            ("float4 image", \.image), ("float4 radii", \.radii),
            ("float4 clip", \.clip), ("float4 fade", \.fade),
            ("float4 fadeOrigin", \.fadeOrigin), ("float4 color", \.color),
            ("float4 sampling", \.sampling), ("float4 orient", \.orient),
            ("uint4 clipFade", \.clipFade), ("float4 crop", \.crop),
        ]
        for (index, field) in fields.enumerated() {
            #expect(MemoryLayout<Base>.offset(of: field.1) == index * 16)
        }
        #expect(MemoryLayout<Base>.stride == 192)
        #expect(MemoryLayout<Extended>.offset(of: \.base) == 0)
        #expect(MemoryLayout<Extended>.offset(of: \.hdr) == 192)
        #expect(MemoryLayout<Extended>.stride == 208)

        func declarations(_ source: String) throws -> [String] {
            let start = try #require(source.range(of: "struct VideoUniforms {"))
            let tail = source[start.upperBound...]
            let end = try #require(tail.range(of: "};"))
            return tail[..<end.lowerBound].split(separator: "\n").compactMap { line in
                guard let semi = line.firstIndex(of: ";") else { return nil }
                return line[..<semi].trimmingCharacters(in: .whitespaces)
            }
        }
        // Existing full-frame pipelines consume the prefix ending at clipFade.
        let base = try declarations(SurfaceRenderer.mslSource)
        let extended = try declarations(SurfaceRenderer.makeMSLSource(cropped: true))
        #expect(base == fields.dropLast().map(\.0))
        #expect(extended == fields.map(\.0) + ["float4 hdr"])
    }
    #endif

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func evictionProtectsPlayheadAndReleasesOutsideLock() throws {
        let cache = FrameRingCache(budget: FrameBudget(maxFrames: 3, maxBytes: 24))
        let keys = (0..<3).map { FrameKey(streamId: 1, frame: FrameIndex(Int64($0))) }
        let releases = Releases()
        cache.insert(keys[0], frame: try picture(0))
        cache.insert(keys[1], frame: try picture(1) { [weak cache] in
            _ = cache?.stats
            releases.increment()
        })
        cache.setScrubFocus(playhead: keys[0], desiredWindow: [])
        let outcome = cache.insert(keys[2], frame: try picture(2))
        #expect(outcome == .cached(evicted: 1))
        #expect(cache.contains(keys[0]))
        #expect(!cache.contains(keys[1]))
        #expect(cache.stats.residentMemory == .cpu(24))
        #expect(releases.count == 1)
        #expect(cache.setBudget(FrameBudget(maxCPUBytes: 8)) == 2)
        #expect(cache.insert(keys[0], frame: try picture(0)) == .rejectedOverBudget)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func cancellationKeepsReservationUntilWorkerReturns() throws {
        let cache = FrameRingCache(budget: FrameBudget(maxInFlight: 1))
        let a = FrameKey(streamId: 1, frame: 12)
        let b = FrameKey(streamId: 2, frame: 0)
        guard case .admitted(let ticket) = cache.acquireDecode(a, priority: .neighbor, estimated: .cpu(12))
        else { Issue.record("Expected a decode reservation"); return }
        guard case .backpressured(.inFlightFull) = cache.acquireDecode(b, priority: .playhead, estimated: .cpu(12))
        else { Issue.record("Expected a full queue"); return }
        #expect(ticket.isCancelled)
        #expect(cache.stats.activeInFlight == 0)
        #expect(cache.stats.reservedMemory == .cpu(12))
        #expect(cache.completeDecode(ticket, frame: try picture(1)) == .discardedCancelled)
        #expect(!cache.contains(a))
        #expect(cache.stats.reservedMemory == .zero)
        do {
            guard case .admitted(let next) = cache.acquireDecode(b, priority: .playhead, estimated: .cpu(12))
            else { Issue.record("Expected a new reservation"); return }
            withExtendedLifetime(next) { #expect(cache.stats.inFlight == 1) }
        }
        #expect(cache.stats.inFlight == 0)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func warmupCrossesCutsAndCancelsStaleDecodes() throws {
        let clips = [
            MediaTimelineClip(streamId: 10, timeline: 0..<30, sourceStart: 100)!,
            MediaTimelineClip(streamId: 20, timeline: 30..<60, sourceStart: 7)!
        ]
        let cache = FrameRingCache()
        let plan = cache.planWarmup(playhead: 28, direction: .forward, clips: clips)
        #expect(plan.playhead?.key == FrameKey(streamId: 10, frame: 128))
        #expect(plan.warmStreams == [10, 20])
        #expect(plan.desiredFrames.map(\.timelineFrame).prefix(4) == [28, 29, 27, 30])
        #expect(plan.desiredFrames[3].priority == .cutNeighbor)
        let target = try #require(plan.playhead?.key)
        guard case .admitted(let ticket) = cache.acquireDecode(target, priority: .playhead, estimated: .cpu(12))
        else { Issue.record("Expected a reservation"); return }
        let next = cache.planWarmup(playhead: 55, direction: .backward, clips: clips)
        #expect(next.cancelledTickets == 1)
        #expect(next.coldStreams.isEmpty)
        #expect(ticket.isCancelled)
        #expect(next.desiredFrames.map(\.timelineFrame).prefix(3) == [55, 54, 56])
    }
}
