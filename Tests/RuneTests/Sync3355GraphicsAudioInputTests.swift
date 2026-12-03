import Foundation
import XCTest
@testable import Rune

/// Port of upstream `crates/rune-media/src/audio/input/tests.rs` (54288d903) plus the
/// `recorder/tests.rs` `device_id` fix (24ba794a4). Headless: only the silent/synthetic paths and
/// device enumeration run, so no microphone permission prompt is ever triggered.
final class Sync3355GraphicsAudioInputTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add(_ n: Int) { lock.withLock { value += n } }
        var count: Int { lock.withLock { value } }
    }

    func testDeviceNormalizationCleansDedupesAndSortsDefaultFirst() {
        let raw = [
            AudioInputDevice(rawID: "  ", name: "Empty ID", isDefault: true, channels: 1, sampleRate: 48_000),
            AudioInputDevice(rawID: "usb-mic\0 ", name: "  USB Studio Mic ", isDefault: false, channels: 0, sampleRate: 0),
            AudioInputDevice(rawID: "builtin", name: "", isDefault: true, channels: 16, sampleRate: 999_999),
            // Duplicate of usb-mic with isDefault=true; builtin was already default so only one
            // default remains, and the duplicate does not create a second entry.
            AudioInputDevice(rawID: "usb-mic", name: "USB Studio Mic", isDefault: true, channels: 2, sampleRate: 44_100),
            AudioInputDevice(rawID: "aux-in", name: "Aux Line In", isDefault: false, channels: 2, sampleRate: 1_000),
        ]

        let devices = audioInputNormalizeDevices(raw)
        XCTAssertEqual(devices.count, 3)
        // Exactly one default, sorted first.
        XCTAssertEqual(devices.filter(\.isDefault).count, 1)
        XCTAssertTrue(devices[0].isDefault)
        XCTAssertEqual(devices[0].id, "usb-mic")
        XCTAssertEqual(devices[0].name, "USB Studio Mic")
        XCTAssertEqual(devices[0].channels, AUDIO_INPUT_DEFAULT_CHANNELS)
        XCTAssertEqual(devices[0].sampleRate, AUDIO_INPUT_DEFAULT_SAMPLE_RATE)

        // Remaining devices sorted alphabetically by display name.
        XCTAssertEqual(devices[1].id, "aux-in")
        XCTAssertEqual(devices[1].sampleRate, AUDIO_MIN_SAMPLE_RATE)
        XCTAssertEqual(devices[2].id, "builtin")
        XCTAssertEqual(devices[2].name, "builtin")
        XCTAssertEqual(devices[2].channels, AUDIO_MAX_CHANNELS)
        XCTAssertEqual(devices[2].sampleRate, AUDIO_MAX_SAMPLE_RATE)
    }

    func testPublicDeviceInitNormalizes() {
        let dev = AudioInputDevice("mic-1", "USB Microphone", isDefault: true, channels: 1, sampleRate: 48_000)
        XCTAssertEqual(dev.id, "mic-1")
        XCTAssertEqual(dev.name, "USB Microphone")
        XCTAssertTrue(dev.isDefault)
        XCTAssertEqual(dev.channels, 1)
        XCTAssertEqual(dev.sampleRate, 48_000)

        let blank = AudioInputDevice(" x\0", "  ", isDefault: false, channels: 0, sampleRate: 0)
        XCTAssertEqual(blank.id, "x")
        XCTAssertEqual(blank.name, "x")
        XCTAssertEqual(blank.channels, AUDIO_INPUT_DEFAULT_CHANNELS)
        XCTAssertEqual(blank.sampleRate, AUDIO_INPUT_DEFAULT_SAMPLE_RATE)
    }

    private func assertInvalidConfig(_ config: AudioInputConfig, file: StaticString = #filePath, line: UInt = #line) {
        do {
            _ = try AudioInputStream.openSilent(config)
            XCTFail("expected invalidConfig", file: file, line: line)
        } catch {
            if case .invalidConfig = error {} else {
                XCTFail("expected invalidConfig, got \(error)", file: file, line: line)
            }
        }
    }

    func testConfigValidationRejectsOutOfRangeParameters() throws {
        assertInvalidConfig(.new(0, 1))
        assertInvalidConfig(.new(48_000, 0))
        assertInvalidConfig(.new(48_000, 9))
        assertInvalidConfig(AudioInputConfig.default.bufferCapacitySamples(0))

        // Blank device IDs normalize to nil (default device).
        let stream = try AudioInputStream.openSilent(AudioInputConfig.default.deviceId("  \0 "))
        XCTAssertNil(stream.deviceId())
    }

    func testErrorDisplayMatchesUpstream() {
        XCTAssertEqual(AudioInputError.unsupported.description, "live audio input isn't supported on this platform yet")
        XCTAssertEqual(AudioInputError.deviceNotFound("x").description, "audio input device not found: x")
        XCTAssertEqual(AudioInputError.permissionDenied("y").description, "microphone permission denied: y")
    }

    func testSilentStreamLifecycleAndIdempotentStop() throws {
        let cfg = AudioInputConfig.new(44_100, 2)
            .deviceId("virtual-mic")
            .bufferDuration(0.1)
        XCTAssertEqual(cfg.bufferCapacitySamples, 8_820)
        let stream = try AudioInputStream.openSilent(cfg)
        XCTAssertEqual(stream.sampleRate(), 44_100)
        XCTAssertEqual(stream.channels(), 2)
        XCTAssertEqual(stream.deviceId(), "virtual-mic")
        XCTAssertTrue(stream.isRunning())
        XCTAssertEqual(stream.state(), .running)
        XCTAssertEqual(stream.availableSamples(), 0)
        XCTAssertEqual(stream.rmsLevel(), 0)
        XCTAssertEqual(stream.peakLevel(), 0)
        XCTAssertEqual(stream.level(), .silent)

        var buf = [Float](repeating: 1, count: 16)
        XCTAssertEqual(stream.tryReadSamples(into: &buf), 0)

        stream.stop()
        XCTAssertFalse(stream.isRunning())
        XCTAssertEqual(stream.state(), .stopped)
        // Repeated stop is a safe no-op.
        stream.stop()
        XCTAssertEqual(stream.state(), .stopped)
    }

    func testSyntheticStreamDeliversSamplesBackpressureAndMeters() throws {
        let wakes = Counter()
        let cfg = AudioInputConfig.new(48_000, 1)
            .bufferCapacitySamples(64)
            .waker(Waker { wakes.add(1) })
        let (stream, feeder) = try AudioInputStream.openSynthetic(cfg)
        XCTAssertTrue(feeder.isActive())
        XCTAssertEqual(stream.capacitySamples(), 64)

        // Push 480 frames of a 1 kHz sine at amplitude 0.5 -> overflows the 64-sample ring.
        let pushed = feeder.pushSine(freqHz: 1_000, amplitude: 0.5, frames: 480)
        XCTAssertEqual(pushed, 480)
        XCTAssertEqual(stream.availableSamples(), 64)
        XCTAssertEqual(stream.droppedSamples(), 480 - 64)
        XCTAssertGreaterThanOrEqual(wakes.count, 1)

        // RMS of a full-cycle sine at amplitude 0.5 is 0.5 / sqrt(2) ~= 0.3536.
        XCTAssertEqual(stream.rmsLevel(), 0.3536, accuracy: 0.02)
        XCTAssertEqual(stream.peakLevel(), 0.5, accuracy: 0.02)
        XCTAssertGreaterThan(stream.level().meter(), 0.5, "meter=\(stream.level().meter())")

        // Drain the ring buffer cleanly.
        var readBuf = [Float](repeating: 0, count: 64)
        XCTAssertEqual(stream.tryReadSamples(into: &readBuf), 64)
        XCTAssertEqual(stream.availableSamples(), 0)
        XCTAssertTrue(readBuf.contains { abs($0) > 0.4 })

        // Stopping resets meters to silent and rejects further synthetic pushes.
        stream.stop()
        XCTAssertFalse(feeder.isActive())
        XCTAssertEqual(stream.rmsLevel(), 0)
        XCTAssertEqual(stream.peakLevel(), 0)
        XCTAssertEqual(stream.level(), .silent)
        XCTAssertEqual(feeder.pushSamples([0.5, 0.5]), 0)
    }

    func testStereoSyntheticPushIgnoresTrailingHalfFrameAndClearDiscards() throws {
        let (stream, feeder) = try AudioInputStream.openSynthetic(.new(48_000, 2))
        XCTAssertEqual(feeder.pushSamples([0.1, 0.2, 0.3]), 2)
        XCTAssertEqual(stream.availableSamples(), 2)
        stream.clear()
        XCTAssertEqual(stream.availableSamples(), 0)
        XCTAssertTrue(stream.isRunning())
    }

    func testCallbackRunsOutsideLocksAndCanStopWithoutDeadlock() throws {
        let received = Counter()
        let (stream, feeder) = try AudioInputStream.openSynthetic(.new(48_000, 1))
        let streamInCallback = stream
        stream.setCallback { samples in
            received.add(samples.count)
            XCTAssertGreaterThan(streamInCallback.rmsLevel(), 0)
            var scratch = [Float](repeating: 0, count: 8)
            _ = streamInCallback.tryReadSamples(into: &scratch)
            streamInCallback.stop()
        }

        XCTAssertEqual(feeder.pushSamples([0.25, -0.25, 0.25, -0.25]), 4)
        XCTAssertEqual(received.count, 4)
        XCTAssertEqual(stream.state(), .stopped)
        // Subsequent pushes are ignored once stopped.
        XCTAssertEqual(feeder.pushSamples([0.5, 0.5]), 0)
        XCTAssertEqual(received.count, 4)
    }

    func testConfigOnSamplesCallbackAndStateWake() throws {
        let received = Counter()
        let wakes = Counter()
        let cfg = AudioInputConfig.default
            .onSamples { received.add($0.count) }
            .waker { wakes.add(1) }
        let (stream, feeder) = try AudioInputStream.openSynthetic(cfg)
        XCTAssertEqual(feeder.pushSamples([0.1, 0.2]), 2)
        XCTAssertEqual(received.count, 2)
        XCTAssertEqual(wakes.count, 1)
        stream.setCallback(nil)
        XCTAssertEqual(feeder.pushSamples([0.1, 0.2]), 2)
        XCTAssertEqual(received.count, 2)
        // Stop is a state change and wakes once; repeated stop does not.
        stream.stop()
        stream.stop()
        XCTAssertEqual(wakes.count, 3)
    }

    func testSyntheticDisconnectAndDropTeardown() throws {
        let (stream, feeder) = try AudioInputStream.openSynthetic(.default)
        feeder.pushSamples([Float](repeating: 0.5, count: 16))
        XCTAssertGreaterThan(stream.rmsLevel(), 0.4)

        feeder.disconnect("microphone unplugged")
        XCTAssertEqual(stream.state(), .deviceLost("microphone unplugged"))
        XCTAssertFalse(stream.isRunning())
        XCTAssertEqual(stream.rmsLevel(), 0)
        XCTAssertEqual(feeder.pushSamples([Float](repeating: 0.5, count: 16)), 0)
        // Stopping after device loss keeps the terminal DeviceLost state.
        stream.stop()
        XCTAssertEqual(stream.state(), .deviceLost("microphone unplugged"))

        // Releasing the last copy -> feeder becomes inactive.
        var stream2: AudioInputStream?
        let feeder2: AudioInputFeeder
        do {
            let pair = try AudioInputStream.openSynthetic(.default)
            stream2 = pair.stream
            feeder2 = pair.feeder
        }
        XCTAssertTrue(feeder2.isActive())
        XCTAssertNotNil(stream2)
        stream2 = nil
        XCTAssertFalse(feeder2.isActive())
        XCTAssertEqual(feeder2.pushSamples([Float](repeating: 0.5, count: 4)), 0)
    }

    func testRecorderDeviceIdBuilderPreservesExistingApi() {
        let rec = Recorder.toFile("voice-note.wav").deviceId("  usb-mic-1\0 ")
        XCTAssertEqual(rec.selectedDeviceId(), "usb-mic-1")

        let recDefault = rec.deviceId("   ")
        XCTAssertNil(recDefault.selectedDeviceId())
    }

    func testRecorderOptionsCarryDeviceId() {
        // 24ba794a4: the options literal names `device_id` explicitly.
        let opts = RecorderOptions(format: .wav, sampleRate: 44_100, channels: 1, fake: nil, deviceId: nil)
        XCTAssertNil(opts.deviceId)
        #if os(macOS) && canImport(AVFoundation) && canImport(CoreAudio)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-audioin-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, format) in [("a.m4a", RecordFormat.aac), ("b.wav", RecordFormat.wav)] {
            let options = RecorderOptions(format: format, sampleRate: 44_100, channels: 1, fake: nil, deviceId: nil)
            switch RecorderBackend.makeRecorder(url: dir.appendingPathComponent(name), options: options) {
            case .success(let recorder):
                // Built without capturing.
                XCTAssertFalse(recorder.isRecording, name)
            case .failure(let err):
                XCTFail("\(name): \(err.message)")
            }
        }
        #endif
    }

    func testListAudioInputDevicesIsSafeAndNormalized() {
        let devices = listAudioInputDevices()
        XCTAssertLessThanOrEqual(devices.filter(\.isDefault).count, 1)
        for dev in devices {
            XCTAssertFalse(dev.id.isEmpty)
            XCTAssertFalse(dev.name.isEmpty)
            XCTAssertTrue((AUDIO_MIN_CHANNELS...AUDIO_MAX_CHANNELS).contains(dev.channels))
            XCTAssertTrue((AUDIO_MIN_SAMPLE_RATE...AUDIO_MAX_SAMPLE_RATE).contains(dev.sampleRate))
        }
    }

    func testOpenUnknownDeviceFailsWithoutCapturing() {
        // Never touches hardware: an unknown UID is rejected before any capture queue opens.
        do {
            let stream = try AudioInputStream.open(AudioInputConfig.default.deviceId("rune-no-such-mic-\(UUID().uuidString)"))
            stream.stop()
            XCTFail("expected an error for an unknown device")
        } catch {
            switch error {
            case .deviceNotFound, .unsupported: break
            default: XCTFail("unexpected error \(error)")
            }
        }
        // Invalid configs are rejected before the platform backend is consulted.
        do {
            _ = try AudioInputStream.open(.new(1, 1))
            XCTFail("expected invalidConfig")
        } catch {
            if case .invalidConfig = error {} else { XCTFail("unexpected error \(error)") }
        }
    }
}
