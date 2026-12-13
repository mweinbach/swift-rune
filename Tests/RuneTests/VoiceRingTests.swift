import Foundation
import Testing
#if canImport(Dispatch)
import Dispatch
#endif
@testable import Rune

@Suite("Duplex voice rings")
struct VoiceRingTests {
    private let spec = VoiceSpec(sampleRate: 8_000, channels: 2, micBufferSeconds: 0.05, speakerBufferSeconds: 0.05)

    @Test func speakerFrameAlignmentWrapAndClear() throws {
        let fake = FakeVoice()
        let (voice, _, speaker) = try Voice.openFake(spec, fake: fake)
        defer { withExtendedLifetime(voice) {} }
        #expect(speaker.capacityFrames == 512)
        #expect(speaker.push([]) == .success(0))
        #expect(speaker.push([0, 1, 2]) == .failure(.unaligned))
        let samples = (1...1_200).map(Float.init)
        #expect(speaker.push(samples) == .success(512))
        #expect(speaker.push([1, 2]) == .failure(.full))
        var output = [Float](repeating: -1, count: 1_001)
        #expect(fake.drainSpeaker(&output) == 500)
        #expect(output.prefix(1_000).elementsEqual(samples.prefix(1_000)))
        #expect(output.last == 0)
        #expect(speaker.push(Array(samples.dropFirst(1_024))) == .success(88))
        #expect(fake.drainSpeaker(&output) == 100)
        #expect(output.prefix(200).elementsEqual(samples.dropFirst(1_000)))
        #expect(output.dropFirst(200).allSatisfy { $0 == 0 })
        #expect(speaker.playedFrames == 600)
        #expect(speaker.push(samples) == .success(512))
        speaker.clear()
        #expect(speaker.freeFrames == 512 && speaker.queuedFrames == 0)
        #expect(speaker.push([1, -1]) == .success(1))
        #expect(fake.drainSpeaker(&output) == 1)
        #expect(output.prefix(2) == [1, -1])
        #expect(speaker.playedFrames == 601)
    }

    @Test func micKeepsNewestCompleteFrames() throws {
        let fake = FakeVoice()
        let (voice, mic, _) = try Voice.openFake(spec, fake: fake)
        defer { withExtendedLifetime(voice) {} }
        let samples = (1...1_200).map(Float.init)
        #expect(fake.pushMic([-1, 1, -2, 2]) == 2)
        #expect(fake.pushMic(samples + [999]) == mic.capacityFrames)
        #expect(mic.droppedFrames == 90 && mic.availableFrames == 512)
        var output = [Float](repeating: 0, count: 1_024)
        #expect(mic.read(&output) == 512)
        #expect(output.elementsEqual(samples.suffix(1_024)))
        #expect(fake.pushMic([1, 2, 3]) == 1)
        #expect(mic.clear() == 1)
        #expect(mic.read(&output) == 0)
        #expect(mic.droppedFrames == 90)
    }

    #if canImport(Dispatch) && !os(WASI)
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var tags: [Int] = []
        private var invalid = false

        func record(_ samples: [Float], frames: Int, muted: Bool = false) {
            lock.withLock {
                for i in 0..<frames {
                    let tag = samples[2 * i]
                    if samples[2 * i + 1] != -tag || (muted ? tag != 0 : tag <= 0) { invalid = true }
                    if !tag.isFinite || tag < 0 || tag > 20_000_000 { invalid = true; continue }
                    tags.append(Int(tag))
                }
            }
        }

        var valid: Bool { lock.withLock { !invalid } }
        var frames: [Int] { lock.withLock { tags } }
    }

    @Test func simultaneousCaptureAndRenderPreservePairsWithoutDuplicatingFrames() throws {
        let fake = FakeVoice()
        let (voice, mic, speaker) = try Voice.openFake(.init(channels: 2), fake: fake)
        defer { withExtendedLifetime(voice) {} }
        let producers = 4, frames = 2_048
        let expected = Array(1...producers * frames)
        let speakerPCM = expected.flatMap { [Float($0), -Float($0)] }
        #expect(speaker.push(speakerPCM) == .success(expected.count))
        let played = Results(), captured = Results()
        DispatchQueue.concurrentPerform(iterations: producers * 2) { index in
            if index < producers {
                let start = index * frames * 2
                for i in stride(from: start, to: start + frames * 2, by: 64) {
                    fake.pushMic(Array(speakerPCM[i..<(i + 64)]))
                }
            } else {
                var buffer = [Float](repeating: 0, count: 64)
                for _ in 0..<frames / 32 {
                    let count = fake.drainSpeaker(&buffer)
                    played.record(buffer, frames: count)
                }
            }
        }
        var input = [Float](repeating: 0, count: expected.count * 2)
        let count = mic.read(&input)
        captured.record(input, frames: count)
        #expect(played.valid && captured.valid)
        #expect(played.frames.sorted() == expected)
        #expect(captured.frames.sorted() == expected)
        #expect(speaker.playedFrames == UInt64(expected.count))
        #expect(mic.droppedFrames == 0)
    }

    @Test func micOverrunAccountingWhileReadingAndMuted() throws {
        let fake = FakeVoice()
        let (voice, mic, _) = try Voice.openFake(spec, fake: fake)
        let tasks = 4, batches = 200, batchFrames = 24
        for muted in [false, true] {
            let result = Results(), initial = mic.droppedFrames
            voice.setMuted(muted)
            let group = DispatchGroup()
            for i in 0..<tasks {
                DispatchQueue.global().async(group: group) {
                    for j in 0..<batches {
                        let tag = Float(i * batches + j + 1)
                        var samples = [Float](repeating: tag, count: batchFrames * 2)
                        for f in 0..<batchFrames { samples[2 * f + 1] = -tag }
                        fake.pushMic(samples)
                    }
                }
            }
            var chunk = [Float](repeating: 0, count: 64)
            let deadline = Date(timeIntervalSinceNow: 5)
            while Date() < deadline {
                let complete = group.wait(timeout: .now()) == .success
                let n = mic.read(&chunk)
                result.record(chunk, frames: n, muted: muted)
                if complete && n == 0 { break }
            }
            try #require(group.wait(timeout: .now()) == .success)
            #expect(result.valid)
            #expect(mic.availableFrames == 0)
            #expect(result.frames.count + Int(mic.droppedFrames - initial) == tasks * batches * batchFrames)
        }
    }

    @Test func concurrentProducerClearCannotDuplicateSpeakerData() throws {
        let fake = FakeVoice()
        let (voice, _, speaker) = try Voice.openFake(spec, fake: fake)
        defer { withExtendedLifetime(voice) {} }
        let result = Results()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            for i in 1...16_000 {
                if i.isMultiple(of: 23) { speaker.clear() }
                _ = speaker.push([Float(i), -Float(i)])
            }
        }
        var chunk = [Float](repeating: 0, count: 42)
        let deadline = Date(timeIntervalSinceNow: 5)
        while Date() < deadline {
            let complete = group.wait(timeout: .now()) == .success
            let n = fake.drainSpeaker(&chunk)
            result.record(chunk, frames: n)
            if complete && n == 0 { break }
        }
        try #require(group.wait(timeout: .now()) == .success)
        let tags = result.frames
        #expect(result.valid && !tags.isEmpty)
        #expect(zip(tags, tags.dropFirst()).allSatisfy { $0 < $1 })
        #expect(speaker.queuedFrames == 0)
        #expect(speaker.playedFrames == UInt64(tags.count))
    }
    #endif
}
