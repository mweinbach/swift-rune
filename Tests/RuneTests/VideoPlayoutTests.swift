import Testing
@testable import Rune

@Suite("Video PCM playout")
struct VideoPlayoutTests {
    private final class Stream {
        let render: VideoPlayout.Render
        let feed = VideoPlayout.Feed()
        var lastDrift: Double?
        var rate: Double { render.rate }
        var channels: Int { render.channels }

        init(_ channels: Int = 1, _ rate: Double = 1_000) {
            render = VideoPlayout.Render(channels: channels, rate: rate)
        }

        @discardableResult
        func push(_ time: Double, _ values: [Float], skipBefore: Double = 0) -> Double? {
            feed.pushPCM(pts: time, samples: values, channels: channels, rate: rate, skipBefore: skipBefore)
        }

        func ramp(_ chunks: Int, frames: Int) {
            for i in 0..<chunks {
                let start = i * frames
                push(Double(start) / rate, (start..<(start + frames)).map(Float.init))
            }
        }

        func start() {
            feed.cursor = nil
            render.resetForStart()
        }

        @discardableResult
        func read(_ frames: Int, at time: Double, heard: Double? = nil) -> [Float] {
            var output = [Float](repeating: .nan, count: frames * channels)
            lastDrift = output.withUnsafeMutableBufferPointer { ptr in
                feed.fill(ptr, render: render, want: time, heard: heard ?? time)
            }
            return output
        }

        func maxStep(_ samples: [Float], after prior: [Float]) -> Float {
            var step: Float = 0
            for i in samples.indices {
                let previous = i < channels ? prior[prior.count - channels + i] : samples[i - channels]
                if !samples[i].isFinite { return .infinity }
                step = max(step, abs(samples[i] - previous))
            }
            return step
        }
    }

    @Test func pauseAndResumeReplaysExactlyUnheardAudio() throws {
        let stream = Stream()
        stream.ramp(30, frames: 50)
        stream.read(100, at: 0)
        #expect(stream.lastDrift == nil)
        let first = try #require(stream.feed.cursor)
        #expect(abs(first - 0.1) < 1e-9)
        for step in 0..<38 {
            let want = 0.1 + Double(step) * 0.01
            stream.read(10, at: want, heard: max(0, want - 0.08))
            #expect(stream.lastDrift != nil)
        }
        let last = try #require(stream.feed.cursor)
        #expect(abs(last - 0.48) < 1e-9)
        for (start, count) in [(380, 100), (410, 50)] {
            stream.start()
            let resumed = stream.read(count, at: Double(start) / 1_000)
            #expect(stream.lastDrift == nil)
            #expect(resumed[0] > 0 && resumed[0] < Float(start))
            for i in VideoPlayout.rampFrames(stream.rate)..<count {
                #expect(abs(resumed[i] - Float(start + i)) < 1e-4)
            }
        }
    }

    @Test func gainChangesAndReversalsStayWithinStepBound() {
        let stream = Stream(2, 48_000)
        let n = VideoPlayout.rampFrames(stream.rate)
        #expect(n == 384)
        stream.push(0, (0..<96_000).map { $0.isMultiple(of: 2) ? 1 : -1 })
        let one = stream.read(1_024, at: 0)
        #expect(stream.maxStep(one, after: [0, 0]) < 0.01)
        #expect(abs(one[0]) < 0.001 && one[n * 2] == 1 && one[n * 2 + 1] == -1)
        stream.feed.setGain(0.25)
        let quarter = stream.read(1_024, at: 1_024 / stream.rate)
        #expect(stream.maxStep(quarter, after: one) < 0.01)
        #expect(quarter[n * 2] == 0.25)
        stream.feed.setGain(1)
        let mid = stream.read(100, at: 2_048 / stream.rate)
        stream.feed.setGain(0)
        let zero = stream.read(1_024, at: 2_148 / stream.rate)
        #expect(stream.maxStep(mid, after: quarter) < 0.01)
        #expect(stream.maxStep(zero, after: mid) < 0.01)
        #expect(zero.suffix(2) == [0, 0])
        stream.start()
        stream.feed.setGain(0.8)
        let resumed = stream.read(1_024, at: 2_048 / stream.rate)
        #expect(stream.maxStep(resumed, after: [0, 0]) < 0.01)
        #expect(resumed[n * 2] == 0.8)
    }

    @Test func underrunAndDiscontinuityCrossfade() {
        let stream = Stream(1, 48_000)
        let n = VideoPlayout.rampFrames(stream.rate)
        stream.push(0, Array(repeating: 1, count: 1_024))
        stream.push(1, Array(repeating: -1, count: 1_024))
        let a = stream.read(1_024, at: 0)
        let b = stream.read(1_024, at: 1)
        #expect(stream.lastDrift == nil)
        #expect(a.last == 1 && b[n] == -1)
        #expect(stream.maxStep(b, after: a) < 0.02)
        let tail = stream.read(1_024, at: 1 + 1_024 / stream.rate)
        #expect(stream.maxStep(tail, after: b) < 0.01)
        #expect(tail[n] == 0)
    }

    @Test func seekFlushRemovesPriorGenerationsAndResetsGain() {
        let stream = Stream()
        stream.push(0, Array(repeating: 0.9, count: 1_000))
        stream.read(100, at: 0)
        #expect(stream.feed.flushGeneration == 0)
        stream.feed.flush()
        stream.render.resetForStart()
        #expect(stream.feed.flushGeneration == 1 && stream.feed.cursor == nil)
        #expect(stream.feed.chunkCount == 0 && stream.feed.samples == 0)
        #expect(stream.read(32, at: 10).allSatisfy { $0 == 0 })
        #expect(stream.push(9, [1, 2, 3], skipBefore: 10) == nil)
        stream.push(10, Array(repeating: -0.5, count: 200), skipBefore: 10)
        stream.feed.cursor = nil
        let after = stream.read(64, at: 10)
        #expect(abs(after[0]) < 0.05 && after[VideoPlayout.rampFrames(stream.rate)] == -0.5)
    }

    @Test func deviceChangeKeepsUnplayedSamplesAndFadesIn() {
        let stream = Stream()
        var drift = VideoPlayout.Drift()
        stream.ramp(20, frames: 100)
        stream.read(100, at: 0.5)
        #expect(stream.lastDrift == nil)
        #expect(drift.observe(0.002, sinceStart: 0.1) == nil)
        drift.reset()
        stream.start()
        let resumed = stream.read(100, at: 0.52)
        #expect(stream.lastDrift == nil && drift.average == 0)
        #expect(resumed[0] > 0 && resumed[0] < 520)
        for i in VideoPlayout.rampFrames(stream.rate)..<100 { #expect(resumed[i] == Float(520 + i)) }
    }

    @Test func retainedTailDoesNotBlockTheDecoder() throws {
        let stream = Stream()
        stream.ramp(20, frames: 100)
        #expect(stream.feed.isFull(channels: 1, rate: 1_000))
        stream.read(100, at: 1.1, heard: 1)
        let first = try #require(stream.feed.firstPTS)
        #expect(first >= 0.6 - 1e-9 && first <= 0.7 + 1e-9)
        #expect(stream.feed.samples > 1_000)
        #expect(stream.feed.aheadSamples(channels: 1, rate: 1_000) == 800)
        #expect(!stream.feed.isFull(channels: 1, rate: 1_000))
    }

    @Test func invalidSamplesAndGainLimits() {
        #expect(VideoPlayout.sanitizeGain(0.5) == 0.5)
        #expect(VideoPlayout.sanitizeGain(3) == 1)
        for gain in [Float.nan, .infinity, -.infinity, -2] { #expect(VideoPlayout.sanitizeGain(gain) == 0) }
        let bad = Stream(1, .nan)
        #expect(bad.push(0, [0.5, 0.5]) == nil)
        #expect(bad.read(8, at: 0).allSatisfy { $0 == 0 })
        let s = Stream()
        #expect(s.push(.infinity, [1, 2]) == nil)
        #expect(s.read(8, at: .nan).allSatisfy { $0 == 0 })
    }

    @Test func cosineRampHasAnExactMidpoint() {
        var ramp = VideoPlayout.GainRamp()
        ramp.setTarget(1, frames: 2)
        #expect(ramp.nextFrame() == 0.5)
        #expect(ramp.nextFrame() == 1)
    }

    @Test func clockAgeRetainsTicksAboveDoublePrecision() {
        let now = Int64.max - 1
        let timestamp = UInt64(now) * 2
        for delta in [-1, 1] {
            let reading = delta < 0 ? timestamp + 1 : timestamp - 1
            let wait = VideoPlayout.heardWait(latency: 0.01, padding: 3_840, rate: 48_000,
                                             bias: 0, written: 48_000,
                                             reading: (905, 1000, reading), qpc: (now, 5_000_000))
            #expect(abs(wait - (0.095 - Double(delta) / 10_000_000)) < 1e-12)
        }
    }

    @Test func clockAgeAndBufferedFallback() {
        func wait(_ position: UInt64?, _ now: Int64 = 100_020_000, _ frequency: Int64 = 10_000_000,
                  bias: Double = 0) -> Double {
            VideoPlayout.heardWait(latency: 0.01, padding: 3_840, rate: 48_000, bias: bias, written: 48_000,
                                    reading: position.map { ($0, 1_000, 100_000_000) }, qpc: (now, frequency))
        }
        #expect(abs(wait(nil, bias: 0.015) - 0.105) < 1e-9)
        #expect(abs(wait(905) - 0.093) < 1e-9)
        #expect(abs(wait(905, 30_006_000, 3_000_000) - 0.093) < 1e-9)
        #expect(abs(wait(999, 105_020_000) - 0.09) < 1e-9)
        #expect(abs(wait(0) - 0.09) < 1e-9)
        #expect(wait(nil, bias: -0.5) == 0)
        #expect(abs(wait(0, .max, 1) - 0.09) < 1e-9)
    }

    @Test func driftLearnsStartBiasOnlyBeforeSettling() throws {
        var drift = VideoPlayout.Drift()
        for _ in 0..<50 { #expect(drift.observe(0.002, sinceStart: 0.2) == nil) }
        #expect(drift.observe(nil, sinceStart: 0.2) == nil)
        #expect(drift.average == 0)
        func firstCorrection(_ offset: Double, _ age: Double) -> Double? {
            for _ in 0..<20 {
                if let correction = drift.observe(offset, sinceStart: age) { return correction }
            }
            return nil
        }
        let early = try #require(firstCorrection(-0.01, 0.3))
        #expect(early < -VideoPlayout.nudge && early > -0.01)
        #expect(abs(drift.bias + early) < 1e-9 && drift.average == 0)
        let settled = drift.bias
        let late = try #require(firstCorrection(0.01, 2))
        #expect(late > VideoPlayout.nudge && drift.bias == settled)
    }
}
