import Foundation

#if os(macOS) && canImport(CoreAudio) && canImport(AudioToolbox)
import AudioToolbox
import CoreAudio
import Dispatch

/// macOS CoreAudio input device enumeration (`AudioObjectGetPropertyData`) and live
/// AudioToolbox `AudioQueue` `Float` PCM capture (`rune_media::audio::input::macos`).
///
/// Enumeration never opens a device, so it never triggers a microphone permission prompt.
internal enum AudioInputMacOS {
    private static let numAudioQueueBuffers = 3

    private static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func readStringProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func readInputChannels(_ device: AudioObjectID) -> UInt16 {
        var addr = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr,
              Int(size) >= MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers) ?? 8
        else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        let header = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers) ?? 8
        let maxBuffers = max(0, (Int(size) - header) / MemoryLayout<AudioBuffer>.stride)
        var total: UInt32 = 0
        for (i, buffer) in list.enumerated() where i < maxBuffers {
            total &+= buffer.mNumberChannels
        }
        return UInt16(min(total, UInt32(UInt16.max)))
    }

    private static func readNominalSampleRate(_ device: AudioObjectID) -> UInt32 {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &rate)
        guard status == noErr, rate.isFinite, rate > 0 else { return 0 }
        return UInt32(min(rate.rounded(), Double(UInt32.max)))
    }

    /// The system default input `AudioDeviceID` (`default_input_device_id`).
    static func defaultInputDeviceID() -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var device: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device)
        return (status == noErr && device != 0) ? device : nil
    }

    private static func enumerateAudioDeviceIDs() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = ids.withUnsafeMutableBufferPointer { buf in
            AudioObjectGetPropertyData(system, &addr, 0, nil, &size, buf.baseAddress!)
        }
        guard status == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Resolves a CoreAudio `AudioDeviceID` for an input device UID, if present and active
    /// (`find_input_device_id`).
    static func findInputDeviceID(_ uid: String) -> AudioObjectID? {
        for device in enumerateAudioDeviceIDs() where readInputChannels(device) > 0 {
            if readStringProperty(device, kAudioDevicePropertyDeviceUID) == uid {
                return device
            }
        }
        return nil
    }

    static func listDevices() -> [AudioInputDevice] {
        let defaultID = defaultInputDeviceID()
        var out: [AudioInputDevice] = []
        for device in enumerateAudioDeviceIDs() {
            let channels = readInputChannels(device)
            if channels == 0 { continue }
            guard let uid = readStringProperty(device, kAudioDevicePropertyDeviceUID) else { continue }
            let name = readStringProperty(device, kAudioObjectPropertyName) ?? uid
            out.append(AudioInputDevice(
                uid, name,
                isDefault: defaultID == device,
                channels: channels,
                sampleRate: readNominalSampleRate(device)
            ))
        }
        return out
    }

    /// Live AudioQueue capture handle (`PlatformHandle`). The capture context holds the shared
    /// stream weakly so releasing the last `AudioInputStream` stops capture.
    final class Handle: AudioInputPlatformHandle, @unchecked Sendable {
        private let lock = NSLock()
        private var queue: AudioQueueRef?
        private var stopping = false
        weak var shared: AudioInputShared?
        let callbackQueue: DispatchQueue
        private static let callbackKey = DispatchSpecificKey<Bool>()

        init(shared: AudioInputShared) {
            self.shared = shared
            self.callbackQueue = DispatchQueue(label: "rune.audio-input.capture", qos: .userInitiated)
            callbackQueue.setSpecific(key: Self.callbackKey, value: true)
        }

        deinit {
            stop()
        }

        var isStopping: Bool { lock.withLock { stopping } }

        func attach(_ queue: AudioQueueRef) {
            lock.withLock { self.queue = queue }
        }

        func stop() {
            let q: AudioQueueRef? = lock.withLock {
                stopping = true
                let q = queue
                queue = nil
                return q
            }
            guard let q else { return }
            if DispatchQueue.getSpecific(key: Self.callbackKey) == true {
                // Avoid a synchronous dispose deadlock when invoked from inside the capture callback.
                let box = QueueBox(q)
                Thread.detachNewThread {
                    Self.dispose(box.queue)
                }
            } else {
                Self.dispose(q)
            }
        }

        static func dispose(_ queue: AudioQueueRef) {
            AudioQueueStop(queue, true)
            AudioQueueDispose(queue, true)
        }

        func handleBuffer(_ aq: AudioQueueRef, _ buffer: AudioQueueBufferRef, scratch: inout [Float]) {
            guard !isStopping, let shared, !shared.isStopped else { return }
            let byteLen = Int(buffer.pointee.mAudioDataByteSize)
            if byteLen >= 4 {
                let bytes = UnsafeRawBufferPointer(start: buffer.pointee.mAudioData, count: byteLen)
                audioInputDecodeF32LE(bytes, into: &scratch)
                shared.pushCaptured(scratch)
            }
            if !isStopping && !shared.isStopped {
                AudioQueueEnqueueBuffer(aq, buffer, 0, nil)
            }
        }
    }

    private struct QueueBox: @unchecked Sendable {
        let queue: AudioQueueRef
        init(_ queue: AudioQueueRef) { self.queue = queue }
    }

    private final class Scratch: @unchecked Sendable {
        var samples: [Float] = []
    }

    static func openStream(
        shared: AudioInputShared,
        deviceId: String?,
        sampleRate: UInt32,
        channels: UInt16
    ) throws(AudioInputError) -> AudioInputPlatformHandle {
        if let uid = deviceId {
            guard findInputDeviceID(uid) != nil else { throw .deviceNotFound(uid) }
        } else if defaultInputDeviceID() == nil {
            throw .deviceNotFound("no default audio input device")
        }
        let resolvedUID: String? = deviceId ?? defaultInputDeviceID().flatMap {
            readStringProperty($0, kAudioDevicePropertyDeviceUID)
        }

        let bytesPerFrame = UInt32(4) * UInt32(channels)
        var format = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )

        let handle = Handle(shared: shared)
        let scratch = Scratch()
        var queueRef: AudioQueueRef?
        let status = AudioQueueNewInputWithDispatchQueue(&queueRef, &format, 0, handle.callbackQueue) {
            [weak handle] aq, buffer, _, _, _ in
            handle?.handleBuffer(aq, buffer, scratch: &scratch.samples)
        }
        guard status == noErr, let queue = queueRef else {
            throw .openFailed("AudioQueueNewInput failed (OSStatus \(status))")
        }

        func fail(_ error: AudioInputError) -> AudioInputError {
            Handle.dispose(queue)
            return error
        }

        if let uid = deviceId {
            var cfUID: CFString = uid as CFString
            let propStatus = withUnsafePointer(to: &cfUID) { ptr in
                AudioQueueSetProperty(
                    queue, kAudioQueueProperty_CurrentDevice, ptr, UInt32(MemoryLayout<CFString>.size)
                )
            }
            if propStatus != noErr {
                throw fail(.deviceNotFound("couldn't bind audio queue to device '\(uid)' (OSStatus \(propStatus))"))
            }
        }

        let framesPerBuffer = min(max(sampleRate / 50, 256), 4_096)
        let bufferBytes = framesPerBuffer.multipliedReportingOverflow(by: bytesPerFrame).partialValue
        for _ in 0..<numAudioQueueBuffers {
            var buffer: AudioQueueBufferRef?
            let allocStatus = AudioQueueAllocateBuffer(queue, bufferBytes, &buffer)
            guard allocStatus == noErr, let buffer else {
                throw fail(.openFailed("AudioQueueAllocateBuffer failed (OSStatus \(allocStatus))"))
            }
            let enqueueStatus = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
            if enqueueStatus != noErr {
                throw fail(.openFailed("AudioQueueEnqueueBuffer failed (OSStatus \(enqueueStatus))"))
            }
        }

        let startStatus = AudioQueueStart(queue, nil)
        if startStatus != noErr {
            let error: AudioInputError = startStatus == kAudioQueueErr_Permissions
                ? .permissionDenied("AudioQueueStart failed (OSStatus \(startStatus))")
                : .openFailed("AudioQueueStart failed (OSStatus \(startStatus))")
            throw fail(error)
        }

        handle.attach(queue)
        shared.setResolvedDeviceID(resolvedUID)
        return handle
    }
}

internal typealias AudioInputPlatform = AudioInputMacOS

#endif
