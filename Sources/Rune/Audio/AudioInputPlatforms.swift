import Foundation

#if !(os(macOS) && canImport(CoreAudio) && canImport(AudioToolbox))
#if canImport(CRuneMedia) && (os(Linux) || os(Windows))
import CRuneMedia

/// Linux/Windows live capture through the existing `CRuneMedia` microphone shim
/// (`rune_mic_open`/`rune_mic_read`: GStreamer on Linux, WASAPI/Media Foundation on Windows).
///
/// Partial port of `rune_media::audio::input::{linux,windows}`: upstream enumerates ALSA hints /
/// WASAPI endpoints and captures from a chosen device. Here only the system default input is
/// captured (1–2 channels), and device enumeration returns an empty list.
// TODO(upstream 54288d903): per-device enumeration + selection (ALSA `snd_device_name_hint` +
// PulseAudio `PA_STREAM_RECORD`, WASAPI `IMMDeviceEnumerator`) once the C shim grows a device API.
internal enum AudioInputDesktop {
    static func listDevices() -> [AudioInputDevice] { [] }

    final class Handle: AudioInputPlatformHandle, @unchecked Sendable {
        private let lock = NSLock()
        private var stopping = false

        var isStopping: Bool { lock.withLock { stopping } }

        func stop() {
            lock.withLock { stopping = true }
        }
    }

    private struct MicBox: @unchecked Sendable {
        let mic: OpaquePointer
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
        if let deviceId {
            throw .deviceNotFound(deviceId)
        }
        guard channels <= 2 else {
            throw .openFailed("the default microphone captures at most 2 channels here, not \(channels)")
        }
        var error = [CChar](repeating: 0, count: 512)
        let size = error.count
        guard let mic = rune_mic_open(sampleRate, channels, 0, &error, size) else {
            throw .openFailed(message(error))
        }
        let handle = Handle()
        // `RuneMic` is an incomplete C struct, so Swift imports it as `OpaquePointer`.
        let box = MicBox(mic: mic)
        let frameCapacity = Int(min(max(sampleRate / 50, 256), 4_096))
        let thread = Thread { [weak shared] in
            let mic = box.mic
            defer { rune_mic_close(mic) }
            var samples = [Float](repeating: 0, count: frameCapacity * Int(channels))
            var err = [CChar](repeating: 0, count: 512)
            let errSize = err.count
            while !handle.isStopping {
                guard let owner = shared, !owner.isStopped else { return }
                let frames = Int(rune_mic_read(mic, &samples, UInt32(frameCapacity), 20, &err, errSize))
                if frames < 0 {
                    owner.markDeviceLost(message(err))
                    return
                }
                if frames == 0 || handle.isStopping { continue }
                let count = min(frames, frameCapacity) * Int(channels)
                samples.withUnsafeBufferPointer { buf in
                    _ = owner.pushCaptured(UnsafeBufferPointer(rebasing: buf[0..<count]))
                }
            }
        }
        thread.name = "rune-audio-input"
        thread.start()
        return handle
    }
}

internal typealias AudioInputPlatform = AudioInputDesktop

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
