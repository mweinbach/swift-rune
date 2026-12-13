import Foundation

#if !(os(macOS) && canImport(CoreAudio) && canImport(AudioToolbox))
#if (os(Linux) && canImport(CRuneLinux)) || ((os(Linux) || os(Windows)) && canImport(CRuneMedia))
/// Close hardware handles on their owning thread and wait for that close before
/// returning from stop. A callback running on the worker must not join itself.
internal final class AudioInputWorker: AudioInputPlatformHandle, @unchecked Sendable {
    private let condition = NSCondition()
    private var runningOn: ObjectIdentifier?
    private var stopping = false
    private var finished = false

    var isStopping: Bool { condition.withLock { stopping } }

    func start(_ capture: @escaping @Sendable () -> Void) {
        let thread = Thread { [self] in
            condition.withLock { runningOn = ObjectIdentifier(Thread.current) }
            capture()
            condition.withLock {
                finished = true
                runningOn = nil
                condition.broadcast()
            }
        }
        thread.name = "rune-audio-input"
        thread.start()
    }

    /// A timed-out platform open may still be inside the native device API.
    /// Once open returns, the worker sees this flag and closes without reading.
    func cancelStartup() {
        condition.withLock { stopping = true }
    }

    func stop() {
        condition.withLock {
            stopping = true
            if runningOn == ObjectIdentifier(Thread.current) { return }
            while !finished { condition.wait() }
        }
    }
}
#endif

#if canImport(CRuneMedia) && (os(Linux) || os(Windows))
import CRuneMedia

/// Swift's GStreamer fallback on Linux and WASAPI endpoint capture on Windows.
internal enum AudioInputDesktop {
    static func listDevices() -> [AudioInputDevice] {
        #if os(Windows)
        final class Inputs { var all: [AudioInputDevice] = [] }
        let inputs = Inputs()
        rune_mic_devices(Unmanaged.passUnretained(inputs).toOpaque()) { context, id, name, preferred, rate, channels in
            guard let context, let id else { return }
            let devices = Unmanaged<Inputs>.fromOpaque(context).takeUnretainedValue()
            devices.all.append(.init(String(cString: id), name.map { String(cString: $0) } ?? "",
                                     isDefault: preferred != 0, channels: channels, sampleRate: rate))
        }
        return inputs.all
        #else
        return []
        #endif
    }

    private final class Startup: @unchecked Sendable {
        private let condition = NSCondition()
        private var outcome: Result<Void, AudioInputError>?

        func complete(_ result: Result<Void, AudioInputError>) {
            condition.withLock {
                outcome = result
                condition.signal()
            }
        }

        func wait() -> Result<Void, AudioInputError>? {
            condition.withLock {
                let deadline = Date().addingTimeInterval(2)
                while outcome == nil {
                    if !condition.wait(until: deadline) { break }
                }
                return outcome
            }
        }
    }

    private static func message(_ error: [CChar]) -> String {
        let text = error.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return text.isEmpty ? "unknown microphone error" : text
    }

    static func openStream(
        shared: AudioInputShared,
        deviceId: String?,
        sampleRate: UInt32,
        channels: UInt16
    ) throws(AudioInputError) -> AudioInputPlatformHandle {
        try openStream(shared: shared, deviceId: deviceId, sampleRate: sampleRate, channels: channels, synthetic: false)
    }

    /// Generated platform packets travel through the same worker, conversion and input ring
    /// as hardware packets. The generated source never resolves a default microphone.
    static func generatedStream(_ config: AudioInputConfig) throws(AudioInputError) -> AudioInputStream {
        let config = try config.validate()
        let shared = AudioInputShared(config)
        let handle = try openStream(shared: shared, deviceId: nil, sampleRate: config.sampleRate,
                                    channels: config.channels, synthetic: true)
        shared.setBackend(handle)
        return AudioInputStream(shared: shared)
    }

    private static func openStream(
        shared: AudioInputShared, deviceId: String?, sampleRate: UInt32,
        channels: UInt16, synthetic: Bool
    ) throws(AudioInputError) -> AudioInputPlatformHandle {
        #if os(Windows)
        if let deviceId, !listDevices().contains(where: { $0.id == deviceId }) { throw .deviceNotFound(deviceId) }
        #else
        if let deviceId { throw .deviceNotFound(deviceId) }
        guard channels <= 2 else { throw .openFailed("GStreamer fallback requires one or two channels") }
        #endif
        // Keep COM initialization, packet reads and Release on the same worker. The owner can
        // synchronously observe startup failure and safely stop from its own callback.
        let startup = Startup()
        let handle = AudioInputWorker()
        let frameCapacity = Int(min(max(sampleRate / 50, 256), 4_096))
        handle.start { [weak shared] in
            var err = [CChar](repeating: 0, count: 512)
            let errSize = err.count
            let opened = synthetic
                ? rune_mic_open(sampleRate, channels, 1, &err, errSize)
                : rune_mic_open_device(sampleRate, channels, deviceId, 0, &err, errSize)
            guard let mic = opened else {
                let detail = message(err)
                let failure: AudioInputError = detail.contains("0x80070005") ? .permissionDenied(detail) : .openFailed(detail)
                startup.complete(.failure(failure))
                return
            }
            defer { rune_mic_close(mic) }
            #if os(Windows)
            var id = [CChar](repeating: 0, count: 1_024)
            let capacity = id.count
            rune_mic_resolved_id(mic, &id, capacity)
            if id.first != 0 { shared?.setResolvedDeviceID(message(id)) }
            #endif
            startup.complete(.success(()))
            var samples = [Float](repeating: 0, count: frameCapacity * Int(channels))
            while !handle.isStopping && shared?.isStopped == false {
                let frames = Int(rune_mic_read(mic, &samples, UInt32(frameCapacity), 20, &err, errSize))
                guard let owner = shared, !owner.isStopped, !handle.isStopping else { return }
                if frames < 0 {
                    owner.markDeviceLost(message(err))
                    return
                }
                if frames == 0 { continue }
                let count = min(frames, frameCapacity) * Int(channels)
                samples.withUnsafeBufferPointer { buf in
                    _ = owner.pushCaptured(UnsafeBufferPointer(rebasing: buf[0..<count]))
                }
            }
        }
        switch startup.wait() {
        case .success: return handle
        case .failure(let error):
            handle.stop()
            throw error
        case nil:
            handle.cancelStartup()
            shared.markDeviceLost("Audio input startup timed out")
            throw .openFailed("Audio input startup timed out")
        }
    }
}

#if os(Linux) && canImport(CRuneLinux)
internal typealias AudioInputPlatform = LinuxAudioInput
#else
internal typealias AudioInputPlatform = AudioInputDesktop
#endif

#elseif os(Linux) && canImport(CRuneLinux)
internal typealias AudioInputPlatform = LinuxAudioInput
#else

/// Platforms without a native live capture backend (`rune_media::audio::input::unsupported`):
/// iOS/tvOS/visionOS, Android, WASI, and desktop builds without the `DesktopMedia` trait.
/// `listAudioInputDevices()` is empty and `AudioInputStream.open` throws `.unsupported`.
internal enum AudioInputUnsupported {
    static func listDevices() -> [AudioInputDevice] { [] }

    static func openStream(
        shared: AudioInputShared,
        deviceId: String?,
        sampleRate: UInt32,
        channels: UInt16
    ) throws(AudioInputError) -> AudioInputPlatformHandle {
        throw .unsupported
    }
}

internal typealias AudioInputPlatform = AudioInputUnsupported

#endif
#endif
