#if os(Linux) && canImport(CRuneLinux)
import Foundation
import Dispatch
import Testing
@testable import Rune

@Suite("Linux capture source discovery")
struct LinuxAudioInputTests {
    @Test func pulseWinsAndFiltersPlaybackMonitors() throws {
        let pulse: [PulseInputSource] = [
            .init(name: "display.monitor", description: nil, rate: 48_000, channels: 2, monitorOf: 8),
            .init(name: "sink", description: nil, rate: 48_000, channels: 2, monitorName: " output "),
            .init(name: "  usb.1\0", description: "  USB array ", rate: 96_000, channels: 4),
            .init(name: "built.in", description: "  ", rate: 0, channels: 0, monitorName: " \0"),
            .init(name: "   ", description: "invalid", rate: 0, channels: 0),
        ]
        let devices = LinuxAudioInput.select(pulse: pulse, defaultSource: "usb.1") {
            Issue.record("An active PulseAudio namespace must not be mixed with ALSA aliases")
            return []
        }
        #expect(devices == [
            AudioInputDevice("usb.1", "USB array", isDefault: true, channels: 4, sampleRate: 96_000),
            AudioInputDevice("built.in", "built.in", isDefault: false, channels: 1, sampleRate: 48_000)
        ])
        let monitors = LinuxAudioInput.select(pulse: Array(pulse.prefix(2)), defaultSource: nil) {
            Issue.record("Playback monitor-only lists must stay empty")
            return []
        }
        #expect(monitors.isEmpty)
    }

    @Test func alsaHintsFallbackAndDeduplication() throws {
        for sources: [PulseInputSource]? in [nil, []] {
            let devices = LinuxAudioInput.select(pulse: sources, defaultSource: nil) {
                [
                    .init(name: "null", description: nil, io: nil),
                    .init(name: "default", description: "  Default mic \nSecondary line", io: nil),
                    .init(name: "speaker", description: nil, io: "Output"),
                    .init(name: "hw:1", description: nil, io: "Input"),
                    .init(name: " hw:1 ", description: "Array", io: "Input")
                ]
            }
            #expect(audioInputNormalizeDevices(devices) == [
                AudioInputDevice("default", "Default mic", isDefault: true, channels: 1, sampleRate: 48_000),
                AudioInputDevice("hw:1", "Array", isDefault: false, channels: 1, sampleRate: 48_000)
            ])
        }
    }

    @Test func defaultResolutionAndErrorClassification() {
        for id: String? in [nil, "", "  ", "default", " @DEFAULT_SOURCE@\0"] {
            #expect(LinuxAudioInput.pulseDevice(id) == nil)
            #expect(LinuxAudioInput.resolvedID(requested: id, defaultSource: " mic-0 ") == "mic-0")
            #expect(LinuxAudioInput.resolvedID(requested: id, defaultSource: nil) == "default")
            #expect(LinuxAudioInput.failure(id: id, pulseCode: 5, alsaCode: -2, detail: "offline") == .openFailed("offline"))
        }
        #expect(LinuxAudioInput.resolvedID(requested: " usb ", defaultSource: "mic-0") == "usb")
        #expect(LinuxAudioInput.failure(id: "usb", pulseCode: 5, alsaCode: -1, detail: "") == .deviceNotFound("usb"))
        #expect(LinuxAudioInput.failure(id: "usb", pulseCode: 6, alsaCode: -2, detail: "") == .deviceNotFound("usb"))
        #expect(LinuxAudioInput.failure(id: "usb", pulseCode: 6, alsaCode: -1, detail: "lost") == .openFailed("lost"))
    }

    @Test func discoveryDoesNotOpenCapture() {
        let devices = listAudioInputDevices()
        #expect(devices.filter(\.isDefault).count <= 1)
        #expect(devices.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty && $0.id != "null" })
    }

    @Test func stopWaitsForCaptureCloseExceptFromTheWorkerItself() throws {
        let worker = AudioInputWorker()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let closed = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        worker.start {
            started.signal()
            _ = release.wait(timeout: .now() + 5)
            closed.signal()
        }
        defer { release.signal() }
        try #require(started.wait(timeout: .now() + 3) == .success)
        Thread.detachNewThread {
            worker.stop()
            stopped.signal()
        }
        let deadline = ContinuousClock().now.advanced(by: .seconds(3))
        while !worker.isStopping {
            try #require(ContinuousClock().now < deadline)
            Thread.sleep(forTimeInterval: 0.001)
        }
        #expect(stopped.wait(timeout: .now() + 0.02) == .timedOut)
        release.signal()
        try #require(stopped.wait(timeout: .now() + 3) == .success)
        #expect(closed.wait(timeout: .now()) == .success)

        let reentrant = AudioInputWorker()
        reentrant.start {
            reentrant.stop()
            closed.signal()
        }
        try #require(closed.wait(timeout: .now() + 3) == .success)
        reentrant.stop()
        #expect(reentrant.isStopping)
    }

    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var samples = 0
        private var silent = true
        private var wakes = 0
        func record(_ values: [Float]) {
            lock.withLock {
                samples += values.count
                silent = silent && values.count.isMultiple(of: 2) && values.allSatisfy { $0 == 0 }
            }
        }
        func wake() { lock.withLock { wakes += 1 } }
        var observed: (count: Int, silent: Bool, wakes: Int) { lock.withLock { (samples, silent, wakes) } }
    }

    /// The fixture supplies a private Pulse server and ALSA configuration.
    /// Request only the named synthetic source, never the system microphone.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_AUDIO_INPUT_FIXTURE"] != nil))
    func privateNullCaptureAndDeviceLoss() throws {
        let env = ProcessInfo.processInfo.environment
        let root = try #require(env["RUNE_AUDIO_INPUT_FIXTURE"])
        let pulse = env["PULSE_SERVER"] == "unix:\(root)/server"
        try #require(pulse || env["PULSE_SERVER"] == "unix:\(root)/unavailable")
        try #require(env["PULSE_CLIENTCONFIG"] == "\(root)/client.conf")
        try #require(env["ALSA_CONFIG_PATH"] == "\(root)/\(pulse ? "empty" : "null").conf")
        let name = "rune_silence"
        if pulse {
            let devices = listAudioInputDevices()
            let source = try #require(devices.first { $0.id == name })
            #expect(source.sampleRate == 48_000 && source.channels == 2)
            #expect(!devices.contains { $0.id.hasSuffix(".monitor") })
        }
        let probe = Probe()
        let config = AudioInputConfig.new(48_000, 2).deviceId(name)
            .bufferDuration(.milliseconds(100))
            .onSamples { probe.record($0) }
            .waker { probe.wake() }
        let stream = try AudioInputStream.open(config)
        defer { stream.stop() }
        let clock = ContinuousClock()
        func wait(_ ready: () -> Bool) throws {
            let end = clock.now.advanced(by: .seconds(8))
            while !ready() {
                try #require(clock.now < end, "Timed out waiting on \(name), state \(stream.state())")
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        try wait { probe.observed.count >= 3_200 && probe.observed.wakes >= 2 }
        try #require(stream.isRunning() && stream.deviceId() == name)
        #expect(probe.observed.silent)
        #expect(stream.rmsLevel() == 0 && stream.peakLevel() == 0)
        var readback = [Float](repeating: .nan, count: 128)
        #expect(stream.tryReadSamples(into: &readback) == readback.count)
        #expect(readback.allSatisfy { $0 == 0 })

        if pulse {
            let wakes = probe.observed.wakes
            try Data().write(to: URL(fileURLWithPath: "\(root)/drop"))
            try wait { !stream.isRunning() && probe.observed.wakes > wakes }
            guard case .deviceLost(let reason) = stream.state() else {
                Issue.record("Lost private PulseAudio server should signal device loss")
                return
            }
            #expect(!reason.isEmpty)
            stream.stop()
            #expect(stream.state() == .deviceLost(reason))
        } else {
            stream.stop()
            #expect(stream.state() == .stopped && !stream.isRunning())
        }
        stream.clear()
        #expect(stream.availableSamples() == 0)
    }

    @Test func fakeSessionKeepsControlEventsCompact() {
        #expect(MemoryLayout<FakeSession>.size == MemoryLayout<UnsafeRawPointer>.size)
        #expect(MemoryLayout<RecorderEvent>.stride <= 48)
    }
}
#endif
