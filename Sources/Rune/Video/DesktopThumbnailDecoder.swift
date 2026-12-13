#if canImport(CRuneMedia)
import Foundation

/// Headless still reader. The same decoder serves the entire batch in timestamp order, including
/// signed HTTP requests, orientation correction, native frame layout and actual PTS reporting.
internal final class DesktopThumbnailDecoder: ThumbnailDecoderProtocol, Sendable {
    private let decoder: DesktopMediaDecoder

    init(source: MediaSource, headers: [(String, String)], precision: ThumbnailPrecision) throws {
        let request = MediaRequest(source: source, headers: headers.map { (name: $0.0, value: $0.1) })
        let asset = try DesktopMediaSource(request: request)
        decoder = try DesktopMediaDecoder(source: asset, kind: .video, headless: true)
        decoder.setThumbnailPrecision(precision)
    }

    func decode(at time: Double, maxSize: UInt32, precision _: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError> {
        let duration = decoder.meta.duration ?? 0
        let target = max(0, duration > 0 ? min(time, duration) : time)
        var attempts = [target]
        if duration > 0 {
            let tail = max(0, duration - decoder.meta.frameStep)
            if tail != target { attempts.append(tail) }
            if tail > 0 && target > 0 { attempts.append(0) }
        }
        var first: ThumbnailError?
        for seconds in attempts {
            do {
                guard case .bytes(let frame)? = try decoder.frame(at: seconds) else {
                    if first == nil { first = "no picture at that time" }
                    continue
                }
                let picture = try VideoNV12Converter.byteFrameToRGBA(frame, orient: decoder.orient).get()
                let natural = decoder.meta.size ?? (picture.width, picture.height)
                let (tw, th) = LinearMipGenerator.scaledDimensions(width: natural.0, height: natural.1, maxPx: maxSize)
                let (w, h, bytes) = try LinearMipGenerator.downsampleRGBATo(
                    width: picture.width, height: picture.height, bytes: picture.rgba, targetWidth: tw, targetHeight: th
                )
                return .success(.init(width: w, height: h, rgba: bytes, actualTime: decoder.lastPictureTime ?? seconds))
            } catch {
                if first == nil { first = ThumbnailError(String(describing: error)) }
            }
        }
        return .failure(first ?? "no picture at that time")
    }
}
#endif
