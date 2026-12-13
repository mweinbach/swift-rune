#if os(macOS) && canImport(CoreAudio) && canImport(AudioToolbox)
import AudioToolbox
import CoreAudio

/// Both input and output negotiate using the same CoreAudio hardware records. Stream
/// configuration is a variable-sized AudioBufferList and may change between property calls.
internal enum CoreAudioHardware {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var property = address(selector)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &property, 0, nil, &size, &device)
        guard status == noErr, Int(size) == MemoryLayout<AudioObjectID>.size, device != 0 else { return nil }
        return device
    }

    static func nominalRate(_ device: AudioObjectID) -> UInt32 {
        var property = address(kAudioDevicePropertyNominalSampleRate)
        var value = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value)
        guard status == noErr, Int(size) == MemoryLayout<Float64>.size,
              value.isFinite, value > 0 else { return 0 }
        return UInt32(min(value.rounded(), Double(UInt32.max)))
    }

    static func channels(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> UInt16 {
        var property = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size) == noErr,
              let offset = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers),
              Int(size) >= offset else { return 0 }
        let bytes = UnsafeMutableRawBufferPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { bytes.deallocate() }
        guard let pointer = bytes.baseAddress,
              AudioObjectGetPropertyData(device, &property, 0, nil, &size, pointer) == noErr,
              Int(size) <= bytes.count else { return 0 }
        return AudioHardwareBuffers.channelCount(
            .init(start: pointer, count: Int(size)), offset: offset, stride: MemoryLayout<AudioBuffer>.stride
        ) ?? 0
    }
}
#endif
