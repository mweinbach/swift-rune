#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

internal struct PulseInputSource {
    var name: String
    var description: String?
    var rate: UInt32
    var channels: UInt16
    var monitorOf: UInt32 = .max
    var monitorName: String? = nil

    var isMonitor: Bool {
        monitorOf != .max || !audioInputCleanDeviceString(monitorName ?? "").isEmpty
    }
}

internal struct AlsaInputHint {
    var name: String
    var description: String?
    var io: String?
}

/// A working PulseAudio or PipeWire-Pulse server owns the device namespace, including when its
/// only reported sources are playback monitors. ALSA is used for empty or unavailable queries.
internal enum LinuxAudioInput {
    static func select(pulse: [PulseInputSource]?, defaultSource: String?,
                       alsa: () -> [AlsaInputHint]) -> [AudioInputDevice] {
        if let pulse, !pulse.isEmpty {
            let defaultID = audioInputCleanDeviceString(defaultSource ?? "")
            return pulse.compactMap { source in
                let id = audioInputCleanDeviceString(source.name)
                guard !source.isMonitor, !id.isEmpty else { return nil }
                return AudioInputDevice(id, source.description ?? id, isDefault: id == defaultID,
                                        channels: source.channels, sampleRate: source.rate)
            }
        }
        return alsa().compactMap { hint in
            let id = audioInputCleanDeviceString(hint.name)
            guard hint.io != "Output", !id.isEmpty, id != "null" else { return nil }
            let name = hint.description?.prefix(while: { !$0.isNewline })
            return AudioInputDevice(id, name.map(String.init) ?? id, isDefault: id == "default",
                                    channels: AUDIO_INPUT_DEFAULT_CHANNELS, sampleRate: AUDIO_INPUT_DEFAULT_SAMPLE_RATE)
        }
    }

    static func pulseDevice(_ id: String?) -> String? {
        let value = audioInputCleanDeviceString(id ?? "")
        return value.isEmpty || value == "default" || value == "@DEFAULT_SOURCE@" ? nil : value
    }

    static func resolvedID(requested: String?, defaultSource: String?) -> String {
        if let explicit = pulseDevice(requested) { return explicit }
        let actual = audioInputCleanDeviceString(defaultSource ?? "")
        return actual.isEmpty ? "default" : actual
    }

    static func failure(id: String?, pulseCode: Int32, alsaCode: Int32, detail: String) -> AudioInputError {
        if let name = pulseDevice(id), pulseCode == 5 || alsaCode == -ENOENT || alsaCode == -ENODEV {
            return .deviceNotFound(name)
        }
        return .openFailed(detail)
    }

    private final class Devices {
        var pulse: [PulseInputSource] = []
        var alsa: [AlsaInputHint] = []
    }

    private static func cString(_ value: [CChar]) -> String {
        value.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    static func listDevices() -> [AudioInputDevice] { enumerate().devices }

    static func usesAlsa(for id: String) -> Bool {
        let list = enumerate()
        if list.devices.contains(where: { $0.id == id }) { return list.alsa }
        return id.hasPrefix("hw:") || id.hasPrefix("plughw:") || id.hasPrefix("sysdefault:")
    }

    private static func enumerate() -> (devices: [AudioInputDevice], alsa: Bool) {
        let raw = Devices()
        let context = Unmanaged.passUnretained(raw).toOpaque()
        var name = [CChar](repeating: 0, count: 1_024)
        let length = name.count
        let ok = rune_linux_pulse_sources(context, { context, id, label, rate, ch, monitor, monitorName in
            guard let context, let id else { return }
            let raw = Unmanaged<Devices>.fromOpaque(context).takeUnretainedValue()
            raw.pulse.append(.init(name: String(cString: id), description: label.map { String(cString: $0) },
                                   rate: rate, channels: UInt16(ch), monitorOf: monitor,
                                   monitorName: monitorName.map { String(cString: $0) }))
        }, &name, length)
        let result = select(pulse: ok != 0 ? raw.pulse : nil, defaultSource: cString(name)) {
            rune_linux_alsa_hints(context, { context, id, label, io in
                guard let context, let id else { return }
                let raw = Unmanaged<Devices>.fromOpaque(context).takeUnretainedValue()
                raw.alsa.append(.init(name: String(cString: id), description: label.map { String(cString: $0) },
                                      io: io.map { String(cString: $0) }))
            })
            return raw.alsa
        }
        return (result, ok == 0 || raw.pulse.isEmpty)
    }

    private struct Capture: @unchecked Sendable { let input: OpaquePointer }

    static func openStream(shared: AudioInputShared, deviceId: String?, sampleRate: UInt32,
                           channels: UInt16) throws(AudioInputError) -> AudioInputPlatformHandle {
        var message = [CChar](repeating: 0, count: 512)
        let size = message.count
        var pulse: Int32 = 0, alsa: Int32 = 0
        let requested = pulseDevice(deviceId)
        guard let input = rune_linux_capture_open(requested, sampleRate, channels,
                                                  &pulse, &alsa, &message, size) else {
            #if canImport(CRuneMedia)
            // Preserve Swift's default GStreamer source on hosts with neither native route.
            if requested == nil, channels <= 2,
               let fallback = try? AudioInputDesktop.openStream(shared: shared, deviceId: nil,
                                                                sampleRate: sampleRate, channels: channels) {
                return fallback
            }
            #endif
            throw failure(id: requested, pulseCode: pulse, alsaCode: alsa, detail: cString(message))
        }
        var defaultSource: String?
        if requested == nil, rune_linux_capture_is_pulse(input) != 0 {
            var name = [CChar](repeating: 0, count: 1_024)
            let count = name.count
            if rune_linux_pulse_sources(nil, nil, &name, count) != 0 { defaultSource = cString(name) }
        }
        shared.setResolvedDeviceID(resolvedID(requested: requested, defaultSource: defaultSource))
        let handle = AudioInputWorker()
        let capture = Capture(input: input)
        let frames = min(max(sampleRate / 60, 128), 1_024)
        handle.start { [weak shared] in
            defer { rune_linux_capture_close(capture.input) }
            var samples = [Float](repeating: 0, count: Int(frames) * Int(channels))
            var error = [CChar](repeating: 0, count: 512)
            let count = error.count
            while !handle.isStopping && shared?.isStopped == false {
                let received = rune_linux_capture_read(capture.input, &samples, frames, &error, count)
                guard let shared, !handle.isStopping, !shared.isStopped else { return }
                if received < 0 {
                    shared.markDeviceLost(cString(error))
                    return
                }
                if received > 0 {
                    let n = min(Int(received) * Int(channels), samples.count)
                    samples.withUnsafeBufferPointer { pcm in
                        _ = shared.pushCaptured(.init(rebasing: pcm.prefix(n)))
                    }
                }
            }
        }
        return handle
    }
}
#endif
