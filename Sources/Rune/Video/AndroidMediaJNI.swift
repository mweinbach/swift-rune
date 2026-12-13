#if os(Android) && canImport(CRuneAndroid)
import CRuneAndroid
import Foundation

func installAndroidMedia(_ activity: UnsafeMutableRawPointer) {
    let callbacks = RuneAndroidMediaCallbacks(
        wake: { AndroidMediaCallbacks.shared.signal($0) },
        length: { AndroidMediaCallbacks.shared.length($0) },
        read: { key, position, bytes, count in
            guard let bytes, count >= 0 else { return -2 }
            return AndroidMediaCallbacks.shared.read(
                key, position: position, bytes: .init(start: bytes, count: Int(count))
            )
        },
        close: { AndroidMediaCallbacks.shared.remove(stream: $0) }
    )
    if rune_android_media_prepare(activity, callbacks) != 0 {
        installAndroidPlayerFactory(AndroidJNIFactory())
    }
    // Also enable an embedder's factory if it was installed first.
    MediaPlaybackGate.enable()
}

private extension RuneAndroidMediaError {
    func failure(_ fallback: String) -> AndroidMediaError {
        guard length > 0, length <= 512 else { return AndroidMediaError(fallback) }
        return withUnsafeBytes(of: message) { data in
            AndroidMediaError(String(decoding: data.bindMemory(to: UInt16.self).prefix(Int(length)), as: UTF16.self))
        }
    }
}

private extension RuneAndroidMediaStatus {
    func unpack(_ error: RuneAndroidMediaError) -> AndroidSessionStatus {
        AndroidSessionStatus(
            ready: flags & 1 != 0, ended: flags & 2 != 0, seeking: flags & 4 != 0,
            error: flags & 16 != 0 ? error.failure("Android media playback error").description : nil,
            durationUs: duration, positionUs: position,
            width: UInt32(exactly: width) ?? 0, height: UInt32(exactly: height) ?? 0,
            rotationDegrees: Int32(exactly: rotation) ?? 0,
            fps: Float(bitPattern: UInt32(truncatingIfNeeded: fps_bits)), hasAudio: flags & 8 != 0
        )
    }
}

private extension RuneAndroidMediaFrame {
    /// The native adapter validates every stride and extent before copying
    /// the three Java arrays. Take ownership without a second full-frame copy.
    consuming func unpack() -> AndroidDecodedFrame {
        let info = AndroidMedia.colorInfoFromMediaFormat(standard: standard, range: range, transfer: transfer)
        func plane(_ p: RuneAndroidMediaPlane) -> Data {
            Data(bytesNoCopy: p.bytes!, count: Int(p.count), deallocator: .free)
        }
        return AndroidDecodedFrame(
            width: width, height: height, rotationDegrees: rotation, ptsUs: pts,
            color: info.color, fullRange: info.fullRange,
            pixels: .yuv420(y: plane(y), yRowStride: Int(y.row_stride),
                            u: plane(u), uRowStride: Int(u.row_stride), uPixelStride: Int(u.pixel_stride),
                            v: plane(v), vRowStride: Int(v.row_stride), vPixelStride: Int(v.pixel_stride))
        )
    }
}

private struct AndroidJNIFactory: AndroidPlayerFactory {
    private func withSource<Result>(
        _ source: AndroidSourceSpec, headers: [(name: String, value: String)],
        stream: UInt64, _ body: (RuneAndroidMediaSource) throws -> Result
    ) throws -> Result {
        var units: [UInt16] = []
        var lengths: [Int32] = []
        func append(_ string: String) throws {
            let count = string.utf16.count
            guard count <= Int(Int32.max) - units.count else {
                throw AndroidMediaError("Media source name or request headers too long")
            }
            units.append(contentsOf: string.utf16)
            lengths.append(Int32(count))
        }
        let kind: Int32
        switch source {
        case .filePath(let path): kind = 0; try append(path)
        case .uri(let url): kind = 1; try append(url)
        case .stream: kind = 2; try append("")
        }
        guard headers.count <= Int(Int32.max) / 2 else { throw AndroidMediaError("Too many request headers") }
        for item in headers {
            try append(item.name)
            try append(item.value)
        }
        return try units.withUnsafeBufferPointer { chars in
            try lengths.withUnsafeBufferPointer { counts in
                try body(RuneAndroidMediaSource(
                    kind: kind, count: Int32(headers.count), stream: stream,
                    strings: chars.baseAddress, lengths: counts.baseAddress, units: Int32(chars.count)
                ))
            }
        }
    }

    func open(_ spec: AndroidOpenSpec) throws -> any AndroidPlayerSession {
        let callbacks = AndroidMediaCallbacks.shared
        let stream = callbacks.retain(spec.source)
        let wake = callbacks.retain(wake: spec.wake)
        do {
            return try withSource(spec.source, headers: spec.headers, stream: stream) { source in
                var error = RuneAndroidMediaError()
                guard let player = rune_android_media_open(
                    source, spec.videoEnabled ? 1 : 0, spec.muted ? 1 : 0, spec.volume, wake, &error
                ) else { throw error.failure("Unable to open Android media player") }
                return AndroidJNISession(player, stream: stream, wake: wake)
            }
        } catch {
            callbacks.remove(stream: stream, wake: wake)
            throw error
        }
    }

    func probeMetadata(
        _ source: AndroidSourceSpec, headers: [(name: String, value: String)], videoEnabled: Bool
    ) throws -> AndroidSessionStatus {
        let stream = AndroidMediaCallbacks.shared.retain(source)
        defer { AndroidMediaCallbacks.shared.remove(stream: stream) }
        return try withSource(source, headers: headers, stream: stream) { spec in
            var value = RuneAndroidMediaStatus(), error = RuneAndroidMediaError()
            guard rune_android_media_probe(spec, videoEnabled ? 1 : 0, &value, &error) != 0 else {
                throw error.failure("Android media probe failed")
            }
            return value.unpack(error)
        }
    }

    func decodeStill(
        _ source: AndroidSourceSpec, headers: [(name: String, value: String)], atUs: Int64
    ) throws -> AndroidDecodedFrame {
        let stream = AndroidMediaCallbacks.shared.retain(source)
        defer { AndroidMediaCallbacks.shared.remove(stream: stream) }
        return try withSource(source, headers: headers, stream: stream) { spec in
            var frame = RuneAndroidMediaFrame(), error = RuneAndroidMediaError()
            guard rune_android_media_still(spec, max(atUs, 0), &frame, &error) == 1 else {
                throw error.failure("No Android video frame at the requested time")
            }
            return frame.unpack()
        }
    }
}

private final class AndroidJNISession: AndroidPlayerSession, @unchecked Sendable {
    private let lock = NSLock()
    private let stream: UInt64
    private let wake: UInt64
    private var reference: UnsafeMutableRawPointer?

    init(_ reference: UnsafeMutableRawPointer, stream: UInt64, wake: UInt64) {
        self.reference = reference
        self.stream = stream
        self.wake = wake
    }

    func status() -> AndroidSessionStatus {
        var packet = RuneAndroidMediaStatus(), error = RuneAndroidMediaError()
        guard lock.withLock({ rune_android_media_status(reference, &packet, &error) != 0 }) else {
            return .init(error: error.failure("Android media session unavailable").description)
        }
        return packet.unpack(error)
    }

    func setRate(_ rate: Float) { lock.withLock { rune_android_media_rate(reference, rate) } }
    func setVolume(_ volume: Float) { lock.withLock { rune_android_media_volume(reference, volume) } }
    func setMuted(_ muted: Bool) { lock.withLock { rune_android_media_muted(reference, muted ? 1 : 0) } }
    func seek(to positionUs: Int64, exact: Bool) {
        lock.withLock { rune_android_media_seek(reference, positionUs, exact ? 1 : 0) }
    }
    func restart(rate: Float) { lock.withLock { rune_android_media_restart(reference, rate) } }
    func pauseForBackground() { lock.withLock { rune_android_media_pause(reference) } }

    func takeFrame() throws -> AndroidDecodedFrame? {
        var packet = RuneAndroidMediaFrame(), error = RuneAndroidMediaError()
        switch lock.withLock({ rune_android_media_frame(reference, &packet, &error) }) {
        case 1: return packet.unpack()
        case 0: return nil
        default: throw error.failure("Invalid Android video frame")
        }
    }

    func close() {
        let ref = lock.withLock {
            defer { reference = nil }
            return reference
        }
        guard let ref else { return }
        AndroidMediaCallbacks.shared.remove(stream: stream, wake: wake)
        // Java may join its worker here. No lock may be held across close.
        rune_android_media_close(ref)
    }

    deinit { close() }
}
#endif
