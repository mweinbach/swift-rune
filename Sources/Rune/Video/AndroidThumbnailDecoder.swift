#if !os(WASI)
import Foundation

/// Android stills share the host's bounded MediaExtractor stream adapter.
final class AndroidThumbnailDecoder: ThumbnailDecoderProtocol, Sendable {
    private let source: AndroidSourceSpec
    private let headers: [(name: String, value: String)]
    private let factory: any AndroidPlayerFactory

    init(source: MediaSource, headers: [(String, String)], registry: AndroidPlayers = .shared) throws {
        self.headers = headers
        self.source = try AndroidMedia.resolve(source, headers: headers)
        factory = try registry.factory()
    }

    func decode(at time: Double, maxSize: UInt32, precision _: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError> {
        do {
            let frame = try factory.decodeStill(source, headers: headers, atUs: AndroidMedia.microseconds(time))
            let bytes = try frame.byteFrame()
            let upright = try VideoNV12Converter.byteFrameToRGBA(bytes, orient: frame.orientation).get()
            let (w, h) = LinearMipGenerator.scaledDimensions(width: upright.width, height: upright.height, maxPx: maxSize)
            let (width, height, rgba) = try LinearMipGenerator.downsampleRGBATo(
                width: upright.width, height: upright.height, bytes: upright.rgba, targetWidth: w, targetHeight: h
            )
            return .success(.init(width: width, height: height, rgba: rgba, actualTime: frame.presentationTime))
        } catch { return .failure(ThumbnailError(String(describing: error))) }
    }
}
#endif
