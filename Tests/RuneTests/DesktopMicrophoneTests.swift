#if canImport(CRuneMedia) && (os(Windows) || os(Linux))
import Foundation
import Testing
@testable import Rune

@Suite("Desktop recorder capture")
struct DesktopMicrophoneTests {
    private func beginGeneratedInput(_ url: URL, format: RecordFormat = .wav) -> RecorderShared {
        let options = RecorderOptions(format: format, sampleRate: 16_000, channels: 2, fake: nil)
        let shared = RecorderShared(url: url, options: options)
        shared.unsafeControlMutate { ctl in
            let attempt = ctl.seq.next()
            let session = RecorderBackend.startCapture(shared: shared, attempt: attempt, url: url,
                                                        options: options, synthetic: true)
            ctl.phase = .opening(attempt: attempt, session: session)
        }
        return shared
    }

    private func waitFor(_ condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while ProcessInfo.processInfo.systemUptime < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return condition()
    }

    @Test func opusRecordingUses48kHzEvenWhenConfiguredFor16kHz() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".webm")
        defer { try? FileManager.default.removeItem(at: url) }
        let shared = beginGeneratedInput(url, format: .opusWebM)
        defer { shared.cancel() }
        try #require(waitFor { shared.status() != .starting })
        if case .failed(let reason) = shared.status(),
           reason.contains("Opus/WebM recording requires") {
            #expect(reason.contains("opus") && reason.contains("encoder"))
            #expect(!FileManager.default.fileExists(atPath: url.path))
            return
        }
        try #require(shared.status() == .recording)
        try #require(waitFor { shared.level().peakDB() > -50 })
        let saved = try shared.stop().get()
        #expect(saved.duration > 0)
        #expect(saved.url == url)
        let bytes = try Data(contentsOf: url)
        let head = try #require(bytes.range(of: Data("OpusHead".utf8)))
        let reference = WebMRecording.opusHead(channels: 2, rate: 48_000, preSkip: 312)
        #expect(bytes[head.lowerBound...].starts(with: reference))
    }

    @Test("Native source meters and saves interleaved stereo PCM; cancelling a retake keeps the file")
    func captureAndCancel() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("take.wav")
        let first = beginGeneratedInput(url)
        defer { first.cancel() }
        try #require(waitFor { first.status() == .recording && first.level().peakDB() > -50 })
        first.pause()
        #expect(first.status() == .paused)
        #expect(first.level() == .silent)
        first.resume()
        try #require(waitFor { first.level().peakDB() > -50 })
        let recording = try first.stop().get()
        #expect(recording.duration > 0)
        #expect(recording.url == url)
        let wav = try Data(contentsOf: url)
        #expect(Array(wav[22..<24]) == [2, 0])
        let (rate, samples) = try FakeMicrophone.parseWAV(wav).get()
        #expect(rate == 16_000)
        #expect(recording.duration == Double(samples.count) / Double(rate))
        #expect(samples.contains { abs($0) > 0.01 })

        let second = beginGeneratedInput(url)
        try #require(waitFor { second.status() == .recording && second.level().peakDB() > -50 })
        second.cancel()
        #expect(second.status() == .idle)
        #expect(try Data(contentsOf: url) == wav)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["take.wav"])
    }

    @Test func captureErrorsNameMissingDevicesAndPermissions() {
        func message(_ error: AudioInputError, _ device: String? = nil) -> String {
            RecorderBackend.inputError(error, deviceId: device).message
        }
        #expect(message(.deviceNotFound("no default input")) == "no microphone is connected")
        #expect(message(.deviceNotFound("none"), "usb") == "input device 'usb' was not found")
        #expect(message(.deviceNotFound("disconnected")) == "no microphone is connected: disconnected")
        #expect(message(.permissionDenied("")) == "microphone access is denied")
        #expect(message(.permissionDenied("  privacy  ")) == "microphone access is denied: privacy")
        #expect(message(.invalidConfig("rate")) == "invalid recording settings: rate")
        #expect(message(.unsupported) == "recording isn't supported on this platform")
        #expect(message(.openFailed("busy")) == "couldn't start recording from the microphone: busy")
    }

    private func capture(
        file: URL, format: RecordFormat = .wav, sampleRate: UInt32 = 16_000
    ) throws -> (RecorderShared, RecorderBackendSession, AudioInputStream, AudioInputFeeder) {
        let config = AudioInputConfig(sampleRate: sampleRate, channels: 1).bufferDuration(.milliseconds(500))
        let (stream, feeder) = try AudioInputStream.openSynthetic(config)
        let options = RecorderOptions(format: format, sampleRate: sampleRate, channels: 1)
        let shared = RecorderShared(url: file, options: options)
        var session: RecorderBackendSession!
        shared.unsafeControlMutate { control in
            let attempt = control.seq.next()
            session = RecorderBackend.startCapture(shared: shared, attempt: attempt, url: file,
                                                    options: options, synthetic: false, input: stream)
            control.phase = .opening(attempt: attempt, session: session)
        }
        try #require(waitFor { shared.status() != .starting })
        return (shared, session, stream, feeder)
    }

    private func synchronize(_ session: RecorderBackendSession) throws {
        let reply = RecorderBackendSession.CheckedReply<Void>()
        session.send(.synchronize(reply))
        try #require(reply.wait(timeout: 5) != nil)
    }

    @Test func streamDrainsPauseResumeAndStopAtExactFrameBoundaries() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let (shared, session, stream, feeder) = try capture(file: file)
        defer { shared.cancel() }
        try #require(shared.status() == .recording)
        #expect(feeder.pushSamples(Array(repeating: 0.5, count: 1_600)) == 1_600)
        // Pause must include any pending samples from the running part of this take.
        shared.pause()
        try synchronize(session)
        #expect(stream.availableSamples() == 0)
        #expect(shared.level() == .silent)
        #expect(feeder.pushSamples(Array(repeating: 0.25, count: 1_600)) == 1_600)
        try #require(waitFor { stream.availableSamples() == 0 })
        shared.resume()
        try synchronize(session)
        #expect(feeder.pushSamples(Array(repeating: -0.5, count: 800)) == 800)
        let saved = try shared.stop().get()
        #expect(saved.duration == 0.15)
        #expect(shared.recording() == saved)
        #expect(stream.state() == .stopped)
        let (rate, samples) = try FakeMicrophone.readWAV(at: file).get()
        #expect(rate == 16_000)
        #expect(samples == Array(repeating: Float(0.5), count: 1_600) + Array(repeating: -0.5, count: 800))
    }

    @Test func disconnectedStreamKeepsItsPartialRecording() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let (shared, _, stream, feeder) = try capture(file: file)
        try #require(shared.status() == .recording)
        #expect(feeder.pushSamples(Array(repeating: 0.5, count: 6_400)) == 6_400)
        feeder.disconnect("cable removed")
        try #require(waitFor { shared.status() == .interrupted("recording stopped: cable removed") })
        #expect(stream.state() == .deviceLost("cable removed"))
        let saved = try shared.stop().get()
        #expect(saved.duration == 0.4)
        #expect(try FakeMicrophone.readWAV(at: file).get().1.count == 6_400)
    }

    @Test func finalizationAndCancellationCloseTheInput() throws {
        for save in [false, true] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: file) }
            let (shared, session, stream, feeder) = try capture(file: file)
            try #require(shared.status() == .recording)
            #expect(feeder.pushSamples(Array(repeating: 0.25, count: 800)) == 800)
            if save {
                RecorderBackend.finish(session)
                #expect(try FakeMicrophone.readWAV(at: file).get().1.count == 800)
            } else {
                shared.cancel()
                #expect(!FileManager.default.fileExists(atPath: file.path))
            }
            #expect(stream.state() == .stopped)
            #expect(!feeder.isActive())
        }
    }
}
#endif
