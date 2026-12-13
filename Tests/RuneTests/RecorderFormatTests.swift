import Foundation
import Testing
@testable import Rune

@Suite("Recorder formats, configuration and finalization")
struct RecorderFormatTests {
    private typealias Reply = Result<Recording, RecorderError>

    private final class Replies: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Reply] = []
        func put(_ value: Reply) { lock.withLock { values.append(value) } }
        var all: [Reply] { lock.withLock { values } }
    }

    @Test func extensionsMIMEsAndInference() {
        for (format, ext, mime) in [(RecordFormat.aac, "m4a", "audio/mp4"),
                                  (.wav, "wav", "audio/wav"), (.opusWebM, "webm", "audio/webm;codecs=opus")] {
            #expect(format.fileExtension == ext)
            #expect(format.mimeType == mime)
            #expect(Recorder.toFile("voice").format(format).path().lastPathComponent == "voice." + ext)
        }
        for name in ["voice.webm", "Voice.WeBa", "voice.WEBM"] {
            let rec = Recorder.toFile(name)
            #expect(rec.config().format == .opusWebM)
            #expect(rec.path().lastPathComponent == name)
        }
        #expect(Recorder.toFile("voice.WAV").config().format == .wav)
        #expect(Recorder.toFile("voice.MP4").path().lastPathComponent == "voice.MP4")
        #expect(Recorder.toFile("voice.mp3").path().lastPathComponent == "voice.m4a")
        #expect(Recorder.toFile("voice.wav").format(.opusWebM).path().lastPathComponent == "voice.webm")
        #expect(RecordFormat.opusWebM.webMimeCandidates == ["audio/webm;codecs=opus", "audio/webm", "audio/mp4"])
        #expect(RecordFormat.aac.webMimeCandidates == ["audio/mp4;codecs=mp4a.40.2", "audio/mp4", "audio/webm;codecs=opus", "audio/webm"])
        #expect(RecordFormat.wav.webMimeCandidates == ["audio/wav", "audio/webm;codecs=opus", "audio/webm", "audio/mp4"])
    }

    @Test func validatedAndFluentConfiguration() throws {
        let defaults = RecorderConfig()
        #expect(defaults == RecorderConfig(format: .aac, sampleRate: 44_100, channels: 1))
        try defaults.validate()
        let stereo = RecorderConfig(.opusWebM).sampleRate(48_000).channels(2).deviceId(" usb-mic-01\0  ")
        #expect(stereo.deviceId == "usb-mic-01")
        #expect(stereo.deviceId("\n\0   ").deviceId == nil)
        try defaults.sampleRate(MIN_RECORD_SAMPLE_RATE).validate()
        try defaults.sampleRate(MAX_RECORD_SAMPLE_RATE).channels(MAX_RECORD_CHANNELS).validate()
        for bad in [defaults.sampleRate(7_999), defaults.sampleRate(192_001), defaults.channels(0),
                    defaults.channels(3), RecorderConfig(deviceId: "bad\0id"), RecorderConfig(deviceId: " \t")] {
            #expect(throws: RecorderError.self) { try bad.validate() }
            #expect(throws: RecorderError.self) { try Recorder.withConfig("x", bad) }
        }
        let recorder = try Recorder.withConfig("recording.wav", stereo)
        #expect(recorder.config() == stereo)
        #expect(recorder.path().lastPathComponent == "recording.webm")
        let clone = recorder
        _ = recorder.format(.wav).sampleRate(1).channels(8).deviceId("")
        #expect(clone.config() == RecorderConfig(format: .wav, sampleRate: 8_000, channels: 2))
        _ = clone.sampleRate(.max).channels(0)
        #expect(recorder.config() == RecorderConfig(format: .wav, sampleRate: 192_000, channels: 1))
    }

    @Test func immediateDeliveryCanReadStateAndStartAgain() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let recorder = Recorder.toFile(file).fake(.silence())
        let replies = Replies()
        #expect(recorder.recording() == nil)
        recorder.start()
        recorder.stopAsync { result in
            replies.put(result)
            #expect(recorder.state() == .stopped)
            #expect(recorder.recording() == (try? result.get()))
        }
        let result = try #require(replies.all.first).get()
        #expect(recorder.recording() == result)
        #expect(FileManager.default.fileExists(atPath: result.path))
        #expect(recorder.stop() == .failure("not recording"))
        recorder.start()
        #expect(recorder.recording() == nil)
        recorder.cancel()
        recorder.stopAsync { replies.put($0) }
        #expect(replies.all == [.success(result), .failure("not recording")])
    }

    #if !os(WASI)
    @Test func lateStopTracksTheMatchingAttemptAndDeliversOnce() throws {
        let rec = Recorder.toFile("note.webm")
        let replies = Replies()
        rec.shared.unsafeControlMutate { $0.phase = .stopping(attempt: 42, paused: false) }
        let session = RecorderBackend.idleSession()
        #expect(!rec.shared.retainUntilStopped(session, attempt: 41))
        #expect(rec.shared.retainUntilStopped(session, attempt: 42))
        rec.shared.whenStopped { result in
            #expect(rec.recording() == (try? result.get()))
            replies.put(result)
        }
        rec.shared.whenStopped { replies.put($0) }
        rec.shared.stopped(attempt: 40, result: .failure("unrelated"))
        #expect(replies.all.isEmpty)
        #expect(rec.state() == .recording)
        let file = try #require(URL(string: "blob:https://example.test/finalized-onstop"))
        rec.shared.stopped(attempt: 42, result: .success(0.42), url: file)
        rec.shared.stopped(attempt: 42, result: .failure("duplicate"))
        let expected = Recording(url: file, duration: 0.42)
        #expect(rec.state() == .stopped)
        #expect(rec.recording() == expected)
        #expect(expected.path == "blob:https://example.test/finalized-onstop")
        #expect(replies.all == [.success(expected), .success(expected)])
    }

    @Test func interruptedTakeCarriesFinalizedBlob() throws {
        let rec = Recorder.toFile("interrupted.webm")
        rec.shared.unsafeControlMutate { $0.phase = .stopping(attempt: 7, paused: false) }
        let blob = try #require(URL(string: "blob:https://example.test/interrupted-onstop"))
        rec.shared.interrupted(attempt: 7, reason: "device lost", duration: 0.75, url: blob)
        #expect(rec.state() == .interrupted("device lost"))
        let result = try rec.stop().get()
        #expect(result == Recording(url: blob, duration: 0.75))
        #expect(rec.recording() == result)
    }
    #endif
}

#if canImport(CRuneMedia) && (os(Windows) || os(Linux))
@Suite("Streaming PCM, Opus and WebM")
struct DesktopRecordingFormatTests {
    private func temporary(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    @Test func ebmlAndOpusHeadMatchTheTwoClusterReference() throws {
        #expect(WebMRecording.vint(0) == Data([0x80]))
        #expect(WebMRecording.vint(126) == Data([0xfe]))
        #expect(WebMRecording.vint(127) == Data([0x40, 0x7f]))
        #expect(WebMRecording.vint(256, fixed: true) == Data([1, 0, 0, 0, 0, 0, 1, 0]))
        #expect(WebMRecording.vint(.max) == WebMRecording.unknownSize)
        #expect(WebMRecording.opusHead(channels: 2, rate: 48_000, preSkip: 312) ==
                Data("OpusHead".utf8) + Data([1, 2, 56, 1, 128, 187, 0, 0, 0, 0, 0]))
        let file = temporary("webm")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try WebMRecording(url: file, channels: 1)
        try writer.append(timestampMS: 0, packet: [0xfc, 0xff, 0xfe])
        try writer.append(timestampMS: 20, packet: [0xfc, 0xaa, 0xbb, 0xcc])
        try writer.append(timestampMS: 5_020, packet: [0xfc, 0x11, 0x22])
        try writer.finish(durationMS: 5_040)
        // The pinned rune-media WebmFileWriter with the packets above. The complete bytes
        // include both back-patched cluster sizes, the segment size and big-endian duration.
        let reference = try #require(Data(base64Encoded: "GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQRChYECGFOAZwEAAAAAAAC3FUmpZqwq17GDD0JATYCKcnVuZS1tZWRpYVdBinJ1bmUtbWVkaWFEiYhAs7AAAAAAABZUrmvGrsTXgQFzxYEBg4EChoZBX09QVVNjopNPcHVzSGVhZAEBOAGAuwAAAAAAVqqDYy6gVruEBMS0AOGNtYhA53AAAAAAAJ+BAR9DtnUBAAAAAAAAFueBAKOHgQAAgPz//qOIgQAUgPyqu8wfQ7Z1AQAAAAAAAA3nghOco4eBAACA/BEi"))
        #expect(try Data(contentsOf: file) == reference)
    }

    @Test func wavSinkSanitizesSamplesAndPatchesStereoSize() throws {
        let file = temporary("wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try DesktopRecordingFile(url: file, options: .init(format: .wav, sampleRate: 48_000, channels: 2))
        try writer.append([.nan, .infinity, 2, -2], frames: 2)
        #expect(try writer.finish() == Double(2) / 48_000)
        let bytes = try Data(contentsOf: file)
        #expect(bytes.count == 52)
        #expect(bytes[22] == 2 && bytes[32] == 4 && bytes[40] == 8)
        #expect(Array(bytes[44...]) == [0, 0, 0, 0, 0xff, 0x7f, 0x01, 0x80])
    }

    @Test func opusStreamingAcrossCaptureBoundaries() throws {
        #expect(Recorder.supported())
        for channels: UInt16 in [1, 2] {
            let file = temporary("webm")
            defer { try? FileManager.default.removeItem(at: file) }
            let sink: DesktopRecordingFile
            do {
                sink = try DesktopRecordingFile(url: file, options: .init(format: .opusWebM, sampleRate: 48_000,
                                                                          channels: channels))
            } catch let error as RecorderError where error.message.contains("requires") {
                // libopus is deliberately optional. The other sinks stay usable without it.
                #expect(error.message.contains("opus") && error.message.contains("encoder"))
                continue
            }
            let input = (0..<(2057 * Int(channels))).map { Float(sin(Double($0) * 0.03) * 0.25) }
            try sink.append(input, frames: 317)
            try sink.append(Array(input.dropFirst(317 * Int(channels))), frames: 1740)
            #expect(try sink.finish() == 2057.0 / 48_000)
            let bytes = try Data(contentsOf: file)
            let head = try #require(bytes.range(of: Data("OpusHead".utf8)))
            #expect(bytes[head.upperBound + 1] == channels)
            #expect(bytes.range(of: Data("A_OPUS".utf8)) != nil)
            #expect(bytes.range(of: Data([0x81, 0, 40, 0x80])) != nil)
        }
    }
}
#endif
