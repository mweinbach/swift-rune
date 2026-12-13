/// Straight-alpha RGBA8 for one frame, in the image's native color gamut.
public struct FrameRGBA: Sendable, Equatable {
    public var width: UInt32
    public var height: UInt32
    public var rgba: [UInt8]
    public var gamut: ColorGamut

    public init(width: UInt32, height: UInt32, rgba: [UInt8], gamut: ColorGamut = .srgb) {
        self.width = width
        self.height = height
        self.rgba = rgba
        self.gamut = gamut
    }

    internal init(_ mip: ImageMipLevel, gamut: ColorGamut) {
        self.init(
            width: mip.width, height: mip.height,
            rgba: LinearMipGenerator.straightRGBA(Array(mip.rgba)), gamut: gamut
        )
    }
}

extension DecodedImage {
    /// Read a frame independently of playback. A streamed cache miss may perform
    /// synchronous decode through the requested index.
    public func frameRGBA(_ index: Int) -> FrameRGBA? {
        guard index >= 0 else { return nil }
        if index == 0, let blocks {
            guard let (w, h, rgba) = blocks.decodeStraight(0, gamut: gamut, convertToSRGB: false) else { return nil }
            return FrameRGBA(width: w, height: h, rgba: rgba, gamut: gamut)
        }
        if index != 0 {
            if let streamMotion { return streamMotion.decodeFrameRGBA(index, gamut: gamut) }
            guard frames.indices.contains(index) else { return nil }
        }
        return chain(forFrame: index)?.first.map { FrameRGBA($0, gamut: gamut) }
    }
}

extension CachedImage {
    /// Obtain straight-alpha pixels while preserving native Display P3 primaries.
    public func frameRGBA(_ index: Int) -> FrameRGBA? {
        state.decoded?.frameRGBA(index)
    }
}
