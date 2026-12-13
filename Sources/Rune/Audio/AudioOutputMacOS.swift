#if os(macOS) && canImport(CoreAudio) && canImport(AudioToolbox)
import AudioToolbox
import CoreAudio
import Dispatch

/// The audio worker owns the queue. AudioToolbox returns completed buffers on a serial
/// dispatcher, while CoreAudio reports default-device changes on that same dispatcher.
internal final class CoreAudioSink: AudioSinkDevice, @unchecked Sendable {
    private let queue: AudioQueueRef
    private let pool: AudioQueuePool<AudioQueueBufferRef>
    private let callbacks = DispatchQueue(label: "rune.audio-output.queue", qos: .userInitiated)
    private let listener: AudioObjectPropertyListenerBlock?
    private let stride: Int
    private let framesPerBuffer: Int
    private var started = false
    let backend = AudioBackend.coreAudio
    let deviceFormat: (sampleRate: UInt32, channels: UInt16)?

    init(_ spec: ValidatedAudioSpec) throws(AudioOutputError) {
        guard let device = CoreAudioHardware.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else {
            throw .openFailed("No default audio output device")
        }
        var rate = spec.sampleRate
        var channels = spec.channels
        if spec.negotiatesFormat {
            let nativeRate = CoreAudioHardware.nominalRate(device)
            if (AUDIO_MIN_SAMPLE_RATE...AUDIO_MAX_SAMPLE_RATE).contains(nativeRate) { rate = nativeRate }
            let count = CoreAudioHardware.channels(device, scope: kAudioObjectPropertyScopeOutput)
            if count > 0 { channels = min(count, AUDIO_MAX_CHANNELS) }
        }
        deviceFormat = (rate, channels)
        stride = spec.format.frameBytes(channels: channels)
        let sampleFlags = spec.format == .f32 ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: sampleFlags | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(stride), mFramesPerPacket: 1, mBytesPerFrame: UInt32(stride),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(spec.format.bytesPerSample * 8),
            mReserved: 0
        )
        let count = 3
        let ms = Int((spec.targetLatencySeconds ?? 0.036) * 1_000)
        framesPerBuffer = min(2_048, max(64, Int(rate) * ms / 1_000 / count))
        let slots = AudioQueuePool<AudioQueueBufferRef>(capacity: count)
        pool = slots
        var opened: AudioQueueRef?
        let status = AudioQueueNewOutputWithDispatchQueue(&opened, &format, 0, callbacks) { _, buffer in
            slots.release(buffer)
        }
        guard status == noErr, let opened else {
            throw .openFailed("AudioQueueNewOutput failed (OSStatus \(status))")
        }
        queue = opened
        for _ in 0..<count {
            var buffer: AudioQueueBufferRef?
            let status = AudioQueueAllocateBuffer(opened, UInt32(framesPerBuffer * stride), &buffer)
            guard status == noErr, let buffer, slots.register(buffer) else {
                AudioQueueDispose(opened, true)
                throw .openFailed("AudioQueueAllocateBuffer failed (OSStatus \(status))")
            }
        }
        var property = CoreAudioHardware.address(kAudioHardwarePropertyDefaultOutputDevice)
        let changed: AudioObjectPropertyListenerBlock = { _, _ in slots.invalidate() }
        let added = AudioObjectAddPropertyListenerBlock(CoreAudioHardware.system, &property, callbacks, changed)
        listener = added == noErr ? changed : nil
    }

    deinit {
        if let listener {
            var property = CoreAudioHardware.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(CoreAudioHardware.system, &property, callbacks, listener)
        }
        AudioQueueStop(queue, true)
        AudioQueueDispose(queue, true)
    }

    private static func error(_ status: OSStatus, _ operation: String) -> AudioSinkError {
        let detail = "\(operation) failed (OSStatus \(status))"
        if status == OSStatus(kAudioHardwareBadDeviceError) || status == OSStatus(kAudioHardwareBadObjectError)
            || status == kAudioQueueErr_InvalidDevice { return .rebind(detail) }
        return .lost(detail)
    }

    private static let changed = AudioSinkError.rebind("Default audio output device changed")

    var paceSeconds: Double { pool.isFull ? 0.001 : 0 }

    func availableFrames() -> Result<Int?, AudioSinkError> {
        let count = pool.next() == nil ? 0 : framesPerBuffer
        return pool.defaultChanged ? .failure(Self.changed) : .success(count)
    }

    func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
        let frames = min(pcm.count / stride, framesPerBuffer)
        guard frames > 0, let source = pcm.baseAddress, let buffer = pool.next(reserving: frames) else {
            return pool.defaultChanged ? .failure(Self.changed) : .success(0)
        }
        if pool.defaultChanged {
            pool.release(buffer)
            return .failure(Self.changed)
        }
        let destination: UnsafeMutableRawPointer? = buffer.pointee.mAudioData
        guard let destination, let count = AudioHardwareBuffers.byteCount(
            frames: frames, stride: stride, capacity: Int(buffer.pointee.mAudioDataBytesCapacity)
        ) else {
            pool.release(buffer)
            return .failure(.lost("AudioQueue reported an undersized output buffer"))
        }
        destination.copyMemory(from: source, byteCount: count)
        buffer.pointee.mAudioDataByteSize = UInt32(count)
        let status = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        guard status == noErr else {
            pool.release(buffer)
            return .failure(Self.error(status, "AudioQueueEnqueueBuffer"))
        }
        if !started {
            let status = AudioQueueStart(queue, nil)
            guard status == noErr else { return .failure(Self.error(status, "AudioQueueStart")) }
            started = true
        }
        return .success(frames)
    }

    func latencyFrames() -> Result<UInt64, AudioSinkError> {
        pool.defaultChanged ? .failure(Self.changed) : .success(pool.latency)
    }

    func flush() -> Result<Void, AudioSinkError> {
        guard !pool.defaultChanged else { return .failure(Self.changed) }
        let reset = AudioQueueReset(queue)
        guard reset == noErr else { return .failure(Self.error(reset, "AudioQueueReset")) }
        if started {
            let stop = AudioQueueStop(queue, true)
            guard stop == noErr else { return .failure(Self.error(stop, "AudioQueueStop")) }
            started = false
        }
        // Drain callbacks from the retired queue generation before reusing buffer identities.
        callbacks.sync { pool.didReset() }
        return .success(())
    }
}
#endif
