/// One forward decode pass. Targets are sorted, distinct, and nonempty.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct GopDecodeRequest: Sendable, Equatable {
    public let assetId: ThumbnailAssetId
    public let seekPts: RationalTime
    public let nextKeyframePts: RationalTime?
    public let targets: [RationalTime]
    public let sizeSpec: ThumbnailSizeSpec
    public let emitKeyframePreview: Bool

    public init(assetId: ThumbnailAssetId, seekPts: RationalTime, nextKeyframePts: RationalTime?,
                targets: [RationalTime], sizeSpec: ThumbnailSizeSpec, emitKeyframePreview: Bool) {
        self.assetId = assetId
        self.seekPts = seekPts
        self.nextKeyframePts = nextKeyframePts
        self.targets = targets
        self.sizeSpec = sizeSpec
        self.emitKeyframePreview = emitKeyframePreview
    }
}

/// A keyframe preview whose requested PTS equals the seek PTS is shared by the entire GOP.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct DecodedThumbnail: Sendable {
    public let requestedPts: RationalTime
    public let actualPts: RationalTime
    public let frame: VideoFrame
    public let layout: ThumbnailLayout
    public let quality: ThumbnailQuality

    public init(requestedPts: RationalTime, actualPts: RationalTime, frame: VideoFrame,
                layout: ThumbnailLayout, quality: ThumbnailQuality) {
        self.requestedPts = requestedPts
        self.actualPts = actualPts
        self.frame = frame
        self.layout = layout
        self.quality = quality
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public protocol GopDecoderSession: Sendable {
    var gopIndex: GopIndex { get }
    var sourceGeometry: DisplayGeometry { get }

    /// Seek once, then emit decoded frames in presentation order. Check cancellation between frames.
    func decodeGopBatch(_ request: GopDecodeRequest, cancel: StripCancelToken,
                        onFrame: (DecodedThumbnail) -> Void) throws
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public protocol GopDecoderFactory: Sendable {
    func open(_ assetId: ThumbnailAssetId) throws -> any GopDecoderSession
}
