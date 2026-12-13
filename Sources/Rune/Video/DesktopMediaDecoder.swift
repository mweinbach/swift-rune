#if canImport(CRuneMedia)
import CRuneMedia
import Foundation

#if os(Windows)
/// Both immutable Data views retain the same allocation until the last consumer releases its plane.
private final class WindowsSoftwarePicture: @unchecked Sendable {
    let handle: OpaquePointer
    init(_ handle: OpaquePointer) { self.handle = handle }
    deinit { rune_media_picture_release(handle) }

    func plane(_ pointer: UnsafePointer<UInt8>, count: Int) -> Data {
        Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: pointer), count: count,
             deallocator: .custom { [self] _, _ in withExtendedLifetime(self) {} })
    }
}
#endif

internal enum DesktopMediaFrame {
    case bytes(ByteFrame)
    #if os(Windows)
    case texture(WindowsDecodedPicture)
    #endif

    /// Returns true once a video plane has independently presented this revision.
    func publish(to surface: NativeSurface, orient: Orient, id: UInt64) throws -> Bool {
        switch self {
        case .bytes(let frame):
            try surface.pushBytesOriented(frame, orient: orient, frameId: id)
            return false
        #if os(Windows)
        case .texture(let picture):
            return surface.pushDecoded(picture, frameId: id)
        #endif
        }
    }
}

/// A native demuxer and decoder. Control calls and frame copies are serialized
/// because both Media Foundation and GStreamer maintain a cursor per source.
internal final class DesktopMediaDecoder: @unchecked Sendable {
    let meta: VideoMeta
    let orient: Orient
    let headless: Bool
    let source: DesktopMediaSource
    private let handle: OpaquePointer
    private let lock = NSLock()
    private let width: UInt32
    private let height: UInt32
    #if os(Windows)
    private var frameBuffer = Data()
    private let nv12: RunePictureInfo
    private var nearestStill = true
    private let audio: WindowsVideoAudio?
    private var playback = WindowsPlaybackClock()
    #elseif os(Linux)
    private var still = LinuxStillReader()
    private var keyframesOnly = false
    #endif

    convenience init(source: DesktopMediaSource, kind: MediaKind, headless: Bool, packedRGB: Bool = false, inferAudio: Bool = false) throws {
        try self.init(source: source, kind: kind, headless: headless,
                      packedRGB: packedRGB, inferAudio: inferAudio, probeOnly: false)
    }

    init(source: DesktopMediaSource, kind: MediaKind, headless: Bool, packedRGB: Bool, inferAudio: Bool, probeOnly: Bool) throws {
        var info = RuneMediaInfo()
        var error = [CChar](repeating: 0, count: 512)
        #if os(Windows)
        var picture = RunePictureInfo()
        let target = try WindowsMediaSource(source.stream.map(MediaSource.stream) ?? .url(source.url))
        #endif
        let handle = error.withUnsafeMutableBufferPointer { diagnostic in
            #if os(Windows)
            return source.withByteSource { stream in
                func open(_ adapter: UnsafePointer<Int64>?, _ output: UnsafeMutablePointer<RunePictureInfo>?) -> OpaquePointer? {
                    rune_mf_open(target.location, target.container, stream, kind == .audio ? 1 : 0,
                                 headless ? 1 : 0, probeOnly ? 1 : 0, adapter, &info, output,
                                 diagnostic.baseAddress, diagnostic.count)
                }
                guard kind == .video && !packedRGB else { return open(nil, nil) }
                if !headless, let luid = SharedTexture.adapterLUID {
                    var adapter = Int64(luid.high) << 32 | Int64(luid.low)
                    return open(&adapter, &picture)
                }
                return open(nil, &picture)
            }
            #elseif os(Linux)
            return source.withByteSource { stream in
                source.streamHeaders.withUnsafeBufferPointer { headers in
                    rune_gst_open(source.url.absoluteString, stream, headers.baseAddress, headers.count,
                                  kind == .audio ? 1 : 0, headless ? 1 : 0, packedRGB ? 1 : 0,
                                  &info, diagnostic.baseAddress, diagnostic.count)
                }
            }
            #else
            return rune_media_open(source.url.absoluteString, kind == .audio ? 1 : 0, headless ? 1 : 0,
                                   &info, diagnostic.baseAddress, diagnostic.count)
            #endif
        }
        guard let handle else { throw Self.failure(error) }
        #if os(Linux)
        let video = info.width > 0 || rune_gst_waiting_for_video(handle) != 0
        #else
        let video = info.width > 0
        #endif
        if kind == .video && !video && !inferAudio {
            rune_media_close(handle)
            throw NativeSurfaceError.importFailed("Media has no playable video track")
        }
        guard info.width <= 16_384, info.height <= 16_384, (info.width == 0) == (info.height == 0) else {
            rune_media_close(handle)
            throw NativeSurfaceError.dimensionsOutOfRange(width: info.width, height: info.height)
        }
        #if os(Windows)
        nv12 = picture
        if !headless { playback.open() }
        audio = !headless && info.has_audio != 0 ? WindowsVideoAudio(source: source, target: target) : nil
        let naturalWidth = picture.natural_width > 0 ? picture.natural_width : info.width
        #else
        let naturalWidth = info.width
        #endif
        self.handle = handle
        self.source = source
        self.headless = headless
        width = info.width
        height = info.height
        switch ((info.rotation_clockwise % 360) + 360) % 360 {
        case 90: orient = Orient(m00: 0, m01: 1, m10: -1, m11: 0)
        case 180: orient = Orient(m00: -1, m01: 0, m10: 0, m11: -1)
        case 270: orient = Orient(m00: 0, m01: -1, m10: 1, m11: 0)
        default: orient = .up
        }
        meta = VideoMeta(kind: video ? .video : .audio,
                         duration: info.duration.isFinite && info.duration >= 0 ? info.duration : nil,
                         size: width > 0 ? orient.upright(width: naturalWidth, height: height) : nil,
                         hasSound: info.has_audio != 0, frameDuration: info.frame_duration,
                         reportedFrameDuration: info.frame_duration)
    }

    static func open(_ request: MediaRequest, existing: DesktopMediaSource?, live: Bool, inferAudio: Bool) throws -> DesktopMediaDecoder {
        let source = try existing ?? DesktopMediaSource(request: request, downloadRemote: false, streamHTTP: live)
        do {
            let decoder = try DesktopMediaDecoder(source: source, kind: request.kind, headless: !live, inferAudio: inferAudio)
            #if os(Windows)
            if !live { decoder.setThumbnailPrecision(.exact) }
            #endif
            return decoder
        } catch {
            #if os(Linux)
            // souphttpsrc automatic redirects are disabled when custom headers
            // are attached. Preserve the authenticated, same-origin download
            // path for redirected URLs and installations without souphttpsrc.
            if !source.streamHeaders.isEmpty {
                let local = try DesktopMediaSource(request: request)
                return try DesktopMediaDecoder(source: local, kind: request.kind, headless: !live, inferAudio: inferAudio)
            }
            #endif
            throw error
        }
    }

    deinit { rune_media_close(handle) }

    func setTransport(_ request: MediaRequest, seek: Double?) throws {
        try lock.withLock {
            var error = [CChar](repeating: 0, count: 512)
            #if os(Linux)
            // A fast seek may choose a keyframe. A later rate change must
            // preserve the exact current position.
            rune_media_set_keyframe_only(handle, seek != nil && !request.seekExact ? 1 : 0)
            #endif
            #if os(Windows)
            // The Swift rate control retains MFPlay for variable-speed URLs.
            // Normal speed uses the sample reader and WASAPI. Provider streams
            // have no URL that can safely be passed through a scheme handler.
            let silentNative = request.muted || source.stream != nil || abs(request.rate - 1) < 1e-6
            if let audio { rune_mf_clock_nudge(handle, audio.status().nudge) }
            #else
            let silentNative = request.muted
            #endif
            let result = error.withUnsafeMutableBufferPointer {
                rune_media_transport(handle, request.playing ? 1 : 0, seek ?? -1,
                                     Double(request.rate), Double(request.volume), silentNative ? 1 : 0,
                                     $0.baseAddress, $0.count)
            }
            guard result != 0 else { throw Self.failure(error) }
            #if os(Windows)
            if !headless {
                var seconds = 0.0
                var ended: Int32 = 0
                let ok = error.withUnsafeMutableBufferPointer {
                    rune_media_status(handle, &seconds, &ended, $0.baseAddress, $0.count)
                }
                guard ok != 0 else { throw Self.failure(error) }
                playback.transport(request, seek: seek, position: max(seconds, 0),
                                   video: meta.kind == .video, now: defaultAudioMonotonicNow())
                rune_media_set_keyframe_only(handle, playback.exact ? 0 : 1)
                audio?.update(time: max(seconds, 0), playing: playback.phase.clock != nil, muted: playback.muted,
                              rate: playback.rate, volume: playback.volume, seek: seek != nil)
            }
            #endif
        }
    }

    func status() throws -> (time: Double, ended: Bool) {
        try lock.withLock {
            var time = 0.0
            var ended: Int32 = 0
            var error = [CChar](repeating: 0, count: 512)
            #if os(Windows)
            let sound = audio?.status()
            if let sound {
                if let failure = sound.failure, meta.kind == .audio { throw NativeSurfaceError.importFailed(failure) }
                rune_mf_clock_nudge(handle, sound.nudge)
            }
            #endif
            let result = error.withUnsafeMutableBufferPointer {
                rune_media_status(handle, &time, &ended, $0.baseAddress, $0.count)
            }
            guard result != 0 else { throw Self.failure(error) }
            #if os(Windows)
            if let sound {
                if sound.draining { ended = 0 }
                if sound.drained && meta.kind == .audio && meta.duration == nil { ended = 1 }
            }
            if ended != 0 {
                playback.ended(at: time)
            } else {
                playback.synchronize(position: time, now: defaultAudioMonotonicNow())
            }
            #endif
            return (time.isFinite ? max(time, 0) : 0, ended != 0)
        }
    }

    func setThumbnailPrecision(_ precision: ThumbnailPrecision) {
        lock.withLock {
            #if os(Windows)
            nearestStill = false
            #elseif os(Linux)
            keyframesOnly = precision == .nearestKeyframe
            still = LinuxStillReader()
            #endif
            rune_media_set_keyframe_only(handle, precision == .nearestKeyframe ? 1 : 0)
        }
    }

    var lastPictureTime: Double? {
        let time = lock.withLock {
            #if os(Linux)
            if let shownTime = still.shownTime { return shownTime }
            #endif
            return rune_media_last_picture_time(handle)
        }
        return time >= 0 ? time : nil
    }

    #if os(Linux)
    var isSeeking: Bool { lock.withLock { rune_gst_seeking(handle) != 0 } }

    var probeGamut: ColorGamut { lock.withLock { rune_gst_is_wide_gamut(handle) != 0 ? .displayP3 : .srgb } }

    var negotiatedMetadata: VideoMeta {
        var info = RuneMediaInfo()
        lock.withLock { rune_gst_current_info(handle, &info) }
        return VideoMeta(kind: meta.kind,
                         duration: info.duration.isFinite && info.duration >= 0 ? info.duration : nil,
                         size: info.width > 0 ? orient.upright(width: info.width, height: info.height) : nil,
                         hasSound: info.has_audio != 0, frameDuration: info.frame_duration,
                         reportedFrameDuration: info.frame_duration)
    }
    #endif

    #if os(Windows)
    // Reading player state never waits for an in-flight MF source-reader call.
    var isSeeking: Bool {
        guard !headless, lock.try() else { return false }
        defer { lock.unlock() }
        return playback.phase.isSeeking
    }

    var liveTime: Double? {
        guard !headless, lock.try() else { return nil }
        defer { lock.unlock() }
        return playback.liveTime(at: defaultAudioMonotonicNow(), duration: meta.duration)
    }

    private func landedPicture() {
        guard !headless, playback.phase.pictureTarget != nil else { return }
        let pts = rune_media_last_picture_time(handle)
        guard pts >= 0 && pts.isFinite else { return }
        rune_media_set_keyframe_only(handle, 0)
        if let clock = playback.shown(pts: pts, target: defaultAudioMonotonicNow(), lead: rune_media_present_lead()) {
            rune_mf_clock_land(handle, clock.pos)
            audio?.update(time: clock.pos, playing: true, muted: playback.muted,
                          rate: playback.rate, volume: playback.volume, seek: true)
        }
    }

    func nextVideoDelay() -> Double {
        // Dispatch converts its interval to signed nanoseconds. Tiny positive
        // playback rates can put the next sample beyond that representable range.
        lock.withLock { min(rune_media_next_video_delay(handle), Double(Int32.max)) }
    }
    #endif

    func isFrameDue(previousTime: Double?, currentTime: Double) -> Bool {
        #if os(Windows)
        // Media Foundation checks the next sample's PTS against the target
        // refresh and suppresses repeats, including variable-rate sources.
        return true
        #elseif os(Linux)
        // GStreamer presents variable-rate samples on its own clock. A
        // nonblocking appsink pull only returns a new frame when ready.
        return true
        #else
        return previousTime.map { floor($0 / meta.frameDuration) } != floor(currentTime / meta.frameDuration)
        #endif
    }

    /// A nil timestamp retrieves a live or paused frame at the native clock.
    func frame(at time: Double?, retaining previousSampleTime: Double? = nil) throws -> DesktopMediaFrame? {
        guard meta.kind == .video else { return nil }
        return try lock.withLock {
            #if os(Windows)
            let target = time ?? playback.phase.pictureTarget ?? -1
            if nv12.width > 0 {
                var picture: OpaquePointer?
                var error = [CChar](repeating: 0, count: 512)
                let result = error.withUnsafeMutableBufferPointer {
                    rune_media_picture(handle, target, previousSampleTime ?? -1, &picture, $0.baseAddress, $0.count)
                }
                guard result >= 0 else { throw Self.failure(error) }
                guard let picture else { return nil }
                landedPicture()
                let info = rune_media_picture_info(picture)
                let format: SurfacePixelFormat = info.full_range == 0 ? .nv12Video : .nv12Full
                // The standalone Swift nearest-sample reader exposes the
                // track's camera transfer. The player and thumbnail paths
                // match the display-referred DirectComposition layer.
                let matrix: SurfaceMatrix = info.bt709 == 0 ? .bt601 : .bt709
                let color: SurfaceColorInfo = headless && nearestStill
                    ? .init(matrix: matrix, transfer: .bt709)
                    : WindowsVideoState.mfPictureColor(matrix: matrix)
                if rune_media_picture_texture(picture) != nil {
                    return .texture(WindowsDecodedPicture(handle: picture, width: info.width, height: info.height, format: format,
                                                         color: color, orient: orient))
                }
                let owner = WindowsSoftwarePicture(picture)
                guard let packed = rune_media_picture_bytes(picture) else {
                    throw NativeSurfaceError.importFailed("Media Foundation returned an empty NV12 picture")
                }
                let count = Int(info.width) * Int(info.height)
                return .bytes(try ByteFrame(width: info.width, height: info.height, format: format, color: color,
                                            planes: [owner.plane(packed, count: count),
                                                     owner.plane(packed + count, count: count / 2)]))
            }
            let byteCount = Int(width) * Int(height) * 4
            if frameBuffer.isEmpty { frameBuffer = Data(count: byteCount) }
            var error = [CChar](repeating: 0, count: 512)
            let result = error.withUnsafeMutableBufferPointer { diagnostic in
                frameBuffer.withUnsafeMutableBytes { pixels in
                    rune_media_frame(handle, target, pixels.bindMemory(to: UInt8.self).baseAddress,
                                     pixels.count, diagnostic.baseAddress, diagnostic.count)
                }
            }
            guard result >= 0 else { throw Self.failure(error) }
            guard result != 0 else { return nil }
            landedPicture()
            let frame = try ByteFrame(width: width, height: height, format: .bgra, color: .srgb, planes: [frameBuffer])
            frameBuffer = Data()
            return .bytes(frame)
            #elseif os(Linux)
            if headless, let time, !keyframesOnly {
                let frame = try still.frame(handle, at: time)
                if let previousSampleTime, still.shownTime == previousSampleTime { return nil }
                return frame.map(DesktopMediaFrame.bytes)
            }
            return try LinuxStillReader.pull(handle, at: time).map { .bytes($0.frame) }
            #else
            return nil
            #endif
        }
    }

    static func failure(_ diagnostic: [CChar]) -> NativeSurfaceError {
        let message = String(decoding: diagnostic.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return .importFailed(message.isEmpty ? "Native media decoder failed" : message)
    }
}
#endif
