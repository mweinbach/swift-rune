#if canImport(AVFoundation) && !os(watchOS)
import Foundation
@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import IOSurface

/// Track outputs can return a host-only BGRA buffer even when IOSurface
/// allocation was requested. Detach those bytes before releasing the lock.
enum AppleVirtualPicture {
    case buffer(CoreVideoPixelBuffer)
    case bytes(ByteFrame)

    // CoreVideo's "Get" result is borrowed. SDK overlays differ in whether
    // that ownership is annotated for the Swift importer.
    private static func borrowed(_ color: CGColorSpace?) -> CGColorSpace? { color }
    private static func borrowed(_ color: Unmanaged<CGColorSpace>?) -> CGColorSpace? {
        color?.takeUnretainedValue()
    }

    init(_ raw: CVPixelBuffer) throws {
        let buffer = CoreVideoPixelBuffer.fromRaw(raw)
        if CVPixelBufferGetIOSurface(raw) != nil {
            self = .buffer(buffer)
            return
        }
        guard CVPixelBufferGetPixelFormatType(raw) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(raw, .readOnly) == kCVReturnSuccess else {
            throw NativeSurfaceError.importFailed("AVAssetReader did not deliver readable BGRA")
        }
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        let width = CVPixelBufferGetWidth(raw)
        let height = CVPixelBufferGetHeight(raw)
        let stride = CVPixelBufferGetBytesPerRow(raw)
        guard (1...16_384).contains(width), (1...16_384).contains(height),
              let base = CVPixelBufferGetBaseAddress(raw), stride >= width * 4,
              stride <= CVPixelBufferGetDataSize(raw) / height else {
            throw NativeSurfaceError.importFailed("invalid video pixel buffer dimensions")
        }
        let row = width * 4
        var data = Data(count: row * height)
        data.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                dst.baseAddress?.advanced(by: y * row).copyMemory(from: base.advanced(by: y * stride), byteCount: row)
            }
        }
        let info = try buffer.validatedColorInfo()
        if let colorSpace = Self.borrowed(CVImageBufferGetColorSpace(raw)),
           colorSpace.name.map({ CFEqual($0, CGColorSpace.sRGB) }) != true {
            let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: row, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: flags),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { throw NativeSurfaceError.importFailed("could not apply the video frame color space") }
            let (_, _, corrected) = try drawVideoCGImage(image, bitmapInfo: flags, gamut: .srgb).get()
            self = .bytes(try ByteFrame(width: UInt32(width), height: UInt32(height), format: .bgra,
                                        color: .init(), planes: [Data(corrected)]))
        } else {
            self = .bytes(try ByteFrame(width: UInt32(width), height: UInt32(height), format: .bgra,
                                        color: info, planes: [data]))
        }
    }

    func push(to surface: NativeSurface, orient: Orient, id: UInt64) throws {
        switch self {
        case .buffer(let buffer): try surface.pushOriented(buffer, orient: orient, frameId: id)
        case .bytes(let frame): try surface.pushBytesOriented(frame, orient: orient, frameId: id)
        }
    }
}

/// One reader owns a contiguous run of frames. The decoder drops it on a
/// backward seek, a large jump, a larger draw size or the end of playback.
private final class AppleVirtualStream: VirtualVideoStream {
    typealias Frame = AppleVirtualPicture
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput

    init(asset: AVAsset, track: AVAssetTrack, start: Double, scaleTo: SIMD2<UInt32>?) throws {
        let reader = try AVAssetReader(asset: asset)
        if start > 0 {
            let time = CMTime(seconds: start, preferredTimescale: 600_000)
            reader.timeRange = CMTimeRange(start: time, duration: .positiveInfinity)
        }
        var settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        if let scaleTo {
            settings[kCVPixelBufferWidthKey as String] = Int(scaleTo.x)
            settings[kCVPixelBufferHeightKey as String] = Int(scaleTo.y)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw NativeSurfaceError.importFailed("AVAssetReader cannot attach the video track")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? NativeSurfaceError.importFailed("AVAssetReader failed to start")
        }
        self.reader = reader
        self.output = output
    }

    deinit { reader.cancelReading() }

    func nextSample() throws -> TimedVideoSample<AppleVirtualPicture>? {
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0, let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let raw = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            let pts = raw.isFinite ? max(0, raw) : 0
            let duration = CMTimeGetSeconds(CMSampleBufferGetDuration(sample))
            let end = duration.isFinite && duration > 0 ? pts + duration : nil
            return TimedVideoSample(pts: pts, end: end, frame: try AppleVirtualPicture(buffer))
        }
        if reader.status == .failed {
            throw reader.error ?? NativeSurfaceError.importFailed("AVAssetReader failed")
        }
        return nil
    }
}

/// A player owns this state independently of any window drawing its surface.
/// Slow codec calls serialize with one another without holding the control lock.
final class AppleVirtualVideo: @unchecked Sendable {
    private let lock = NSLock()
    private var asset: AVURLAsset?
    private var track: AVAssetTrack?
    private var readerUnavailable = false
    private var decoder = VirtualVideoDecoder<AppleVirtualStream>()
    private var generator: AVAssetImageGenerator?
    private var generatorCap = VideoDrawnCap()

    private final class TrackRequest: @unchecked Sendable {
        let asset: AVURLAsset
        var result: AVAssetTrack?
        init(_ asset: AVURLAsset) { self.asset = asset }
    }

    private func loadTrack(_ asset: AVURLAsset) throws -> AVAssetTrack {
        if let track { return track }
        let box = TrackRequest(asset)
        let ready = DispatchSemaphore(value: 0)
        let task = Task.detached {
            box.result = try? await box.asset.loadTracks(withMediaType: .video).first
            ready.signal()
        }
        guard ready.wait(timeout: .now() + VideoPhases.loadPatienceSeconds) == .success, let found = box.result else {
            task.cancel()
            throw NativeSurfaceError.importFailed("no playable video track")
        }
        track = found
        return found
    }

    func decode(asset: AVURLAsset, allowReader: Bool, natural: SIMD2<UInt32>,
                orient: Orient, time: Double, step: Double, drawnPixels: SIMD2<UInt32>?)
        throws -> (AppleVirtualPicture, Double, Orient) {
        try lock.withLock {
            if self.asset !== asset {
                self.asset = asset
                decoder = VirtualVideoDecoder()
                readerUnavailable = !allowReader
                track = nil
                generator = nil
                generatorCap = VideoDrawnCap()
            }
            if !readerUnavailable {
                do {
                    let track = try loadTrack(asset)
                    let sample = try decoder.decode(natural: natural, at: time, frameStep: step,
                                                    drawnPixels: drawnPixels) { start, target in
                        try AppleVirtualStream(asset: asset, track: track, start: start,
                                               scaleTo: target == natural ? nil : target)
                    }
                    return (sample.frame, sample.pts, orient)
                } catch {
                    decoder.resetStream()
                    readerUnavailable = true
                }
            }
            let resolved = generatorCap.resolve(natural: natural, drawnPixels: drawnPixels)
            if generator == nil || resolved.changed {
                let size = max(resolved.size.x, resolved.size.y)
                generator = Player.makeAppleGenerator(asset: asset, applyTransform: true,
                                                      maxSize: size < max(natural.x, natural.y) ? CGFloat(size) : nil)
            }
            guard let generator else { throw VirtualVideoError.noFrames }
            let (picture, pts) = try Player.decodeAppleFrame(generator: generator, at: time)
            return (.bytes(picture), pts, .up)
        }
    }
}
#endif
