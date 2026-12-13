import Testing
@testable import Rune

@Suite("Virtual video forward decode, keyframe costs and drawn-size bounds")
struct VirtualVideoPlanTests {
    private typealias Size = SIMD2<UInt32>
    private typealias Decoder = VirtualVideoDecoder<Track>
    private static let natural = Size(1920, 1080)
    private static let step = 1.0 / 30

    private struct Track: VirtualVideoStream {
        typealias Frame = Int
        let clip: Clip
        var index: Int

        mutating func nextSample() throws -> TimedVideoSample<Int>? {
            guard clip.samples.indices.contains(index) else { return nil }
            clip.reads += 1
            defer { index += 1 }
            return clip.samples[index]
        }
    }

    private final class Clip {
        var samples: [TimedVideoSample<Int>]
        var opens: [(Double, Size)] = []
        var reads = 0
        var keyframeDecodeCost = 0

        init(durations: Bool = true) {
            let step = VirtualVideoPlanTests.step
            samples = (0..<150).map { index in
                let pts = Double(index) * step
                return TimedVideoSample(pts: pts, end: durations ? pts + step : nil, frame: index)
            }
        }

        func open(at start: Double, size: Size) -> Track {
            opens.append((start, size))
            let index = samples.firstIndex(where: { $0.pts + 1e-6 >= start }) ?? samples.count
            keyframeDecodeCost += index % 60 + 1
            return Track(clip: self, index: index)
        }
    }

    private func pull(_ decoder: inout Decoder, clip: Clip, index: Int, drawn: Size? = nil) throws -> Int {
        try decoder.decode(natural: Self.natural, at: (Double(index) + 0.5) * Self.step,
                           frameStep: Self.step, drawnPixels: drawn, open: clip.open).frame
    }

    @Test func fiveSecondsOfPlaybackOpenOnceAndDecodeOnlyOneSamplePerFrame() throws {
        let clip = Clip()
        var decoder = Decoder()
        for index in 0..<150 {
            let result = try pull(&decoder, clip: clip, index: index)
            let repeated = try pull(&decoder, clip: clip, index: index)
            #expect(result == index && repeated == index)
            #expect(clip.reads == index + 1)
        }
        #expect(clip.opens.count == 1)
        #expect(clip.keyframeDecodeCost == 1)
    }

    @Test func onlyLargerRequestsReconfigureAndPortraitUsesTheLongEdge() throws {
        let clip = Clip()
        var decoder = Decoder()
        let cases: [(Size, Size, Int)] = [
            (Size(480, 270), Size(480, 270), 1), (Size(320, 180), Size(480, 270), 1),
            (Size(1440, 800), Size(1440, 810), 2), (Size(1440, 800), Size(1440, 810), 2),
            (Size(2880, 1600), Self.natural, 3), (Size(3840, 2160), Self.natural, 3)
        ]
        for (index, element) in cases.enumerated() {
            let frame = try pull(&decoder, clip: clip, index: index, drawn: element.0)
            #expect(frame == index)
            #expect(clip.opens.last?.1 == element.1)
            #expect(clip.opens.count == element.2)
        }
        #expect(VideoDrawnCap.requestedMaxSide(natural: Size(1080, 1920), drawnPixels: Size(270, 480)) == 480)
        #expect(VideoDrawnCap.requestedMaxSide(natural: Self.natural, drawnPixels: nil) == 1920)
        #expect(VideoDrawnCap.requestedMaxSide(natural: Self.natural, drawnPixels: Size(720, 0)) == 1920)
        #expect(VideoDrawnCap.requestedMaxSide(natural: .zero, drawnPixels: .zero) == 1)
    }

    @Test func loopWrapReopensOnceAndKeyframeJumpsDontDecodeThePreviousGroup() throws {
        let clip = Clip()
        var decoder = Decoder()
        for tick in 0..<90 {
            let index = (tick * 2) % 150
            let frame = try pull(&decoder, clip: clip, index: index)
            #expect(index == frame)
        }
        #expect(clip.opens.count == 2)
        let reads = clip.reads
        let cost = clip.keyframeDecodeCost
        let frame = try pull(&decoder, clip: clip, index: 120)
        #expect(frame == 120)
        #expect(clip.opens.count == 3 && clip.reads == reads + 1)
        #expect(clip.keyframeDecodeCost == cost + 1)
    }

    @Test func streamWithoutDurationsUsesOneLookaheadAndSeeksIntoLongHolds() throws {
        let clip = Clip(durations: false)
        var decoder = Decoder()
        for index in 0..<10 {
            let frame = try pull(&decoder, clip: clip, index: index)
            #expect(frame == index)
        }
        #expect(clip.opens.count == 1 && clip.reads == 11)

        let vfr = Clip()
        vfr.samples = [.init(pts: 0, end: 1, frame: 0), .init(pts: 1, end: 2, frame: 1)]
        decoder.resetStream()
        let held = try decoder.decode(natural: Self.natural, at: 0.5, frameStep: Self.step,
                                      drawnPixels: nil, open: vfr.open)
        #expect(vfr.opens.count == 3 && vfr.opens.last?.0 == 0)
        #expect(held.frame == 0 && held.pts == 0)
        let boundary = try decoder.decode(natural: Self.natural, at: 1, frameStep: Self.step,
                                          drawnPixels: nil, open: vfr.open)
        #expect(boundary.frame == 1 && boundary.pts == 1)
        decoder.resetStream()
        let tail = try decoder.decode(natural: Self.natural, at: 1.9, frameStep: Self.step,
                                      drawnPixels: nil, open: vfr.open)
        #expect(tail.frame == 1 && tail.pts == 1)
        let seek = try decoder.decode(natural: Self.natural, at: .nan, frameStep: .nan,
                                      drawnPixels: nil, open: vfr.open)
        #expect(seek.frame == 0)
        decoder.resetStream()
        vfr.samples.removeAll()
        #expect(throws: VirtualVideoError.noFrames) {
            try decoder.decode(natural: Self.natural, at: 0, frameStep: Self.step, drawnPixels: nil, open: vfr.open)
        }
    }
}
