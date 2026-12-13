public let DEFAULT_THUMBNAIL_MAX_SIDE: UInt32 = 320
public let MAX_THUMBNAIL_DIMENSION: UInt32 = 8_192

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public enum ThumbnailStripError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidTargetSize(SIMD2<UInt32>)
    case invalidTimestamp(RationalTime)
    case cancelled
    case decoderOpenFailed(String)
    case decodeFailed(String)
    case invalidFrame(FrameError)
    case poolShutdown

    public var description: String {
        switch self {
        case .invalidTargetSize(let size):
            "thumbnail target size \(size.x)x\(size.y) must be within 1..=\(MAX_THUMBNAIL_DIMENSION)"
        case .invalidTimestamp(let time): "invalid thumbnail timestamp \(time.num)/\(time.den)"
        case .cancelled: "thumbnail strip decode cancelled"
        case .decoderOpenFailed(let message): "failed to open thumbnail decoder: \(message)"
        case .decodeFailed(let message): "thumbnail decode failed: \(message)"
        case .invalidFrame(let error): "invalid thumbnail frame: \(error)"
        case .poolShutdown: "thumbnail strip pool has shut down"
        }
    }
}

public enum ThumbnailSizeMode: Sendable, Hashable {
    case fitBox(maxWidth: UInt32, maxHeight: UInt32)
    case fixedHeight(height: UInt32, maxWidth: UInt32)
    case fixedWidth(width: UInt32, maxHeight: UInt32)

    fileprivate var bounds: SIMD2<UInt32> {
        switch self {
        case .fitBox(let w, let h), .fixedWidth(let w, let h), .fixedHeight(let h, let w): SIMD2(w, h)
        }
    }
}

/// A bound in upright display pixels, after cropping, pixel aspect and orientation.
public struct ThumbnailSizeSpec: Sendable, Hashable {
    public var mode: ThumbnailSizeMode
    public var allowUpscale: Bool
    public var evenDimensions: Bool

    public init(
        mode: ThumbnailSizeMode = .fitBox(maxWidth: DEFAULT_THUMBNAIL_MAX_SIDE, maxHeight: DEFAULT_THUMBNAIL_MAX_SIDE),
        allowUpscale: Bool = false, evenDimensions: Bool = false
    ) {
        self.mode = mode
        self.allowUpscale = allowUpscale
        self.evenDimensions = evenDimensions
    }

    public static func fitSquare(_ side: UInt32) -> Self { .fitBox(side, side) }
    public static func fitBox(_ maxWidth: UInt32, _ maxHeight: UInt32) -> Self {
        .init(mode: .fitBox(maxWidth: maxWidth, maxHeight: maxHeight))
    }
    public static func fixedHeight(_ height: UInt32, maxWidth: UInt32) -> Self {
        .init(mode: .fixedHeight(height: height, maxWidth: maxWidth))
    }
    public static func fixedWidth(_ width: UInt32, maxHeight: UInt32) -> Self {
        .init(mode: .fixedWidth(width: width, maxHeight: maxHeight))
    }
    public func withAllowUpscale(_ enabled: Bool) -> Self {
        var spec = self
        spec.allowUpscale = enabled
        return spec
    }
    public func withEvenDimensions(_ enabled: Bool) -> Self {
        var spec = self
        spec.evenDimensions = enabled
        return spec
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    public func validate() throws(ThumbnailStripError) {
        let bounds = mode.bounds
        guard (1...MAX_THUMBNAIL_DIMENSION).contains(bounds.x),
              (1...MAX_THUMBNAIL_DIMENSION).contains(bounds.y) else { throw .invalidTargetSize(bounds) }
    }
}

public struct ThumbnailLayout: Sendable, Hashable {
    public let outputSize: SIMD2<UInt32>
    public let sourceDisplay: DisplayGeometry
    public let displayAspect: Double
    public let scaleFactor: Double

    public init(outputSize: SIMD2<UInt32>, sourceDisplay: DisplayGeometry, displayAspect: Double, scaleFactor: Double) {
        self.outputSize = outputSize
        self.sourceDisplay = sourceDisplay
        self.displayAspect = displayAspect
        self.scaleFactor = scaleFactor
    }

    public var width: UInt32 { outputSize.x }
    public var height: UInt32 { outputSize.y }
    public var estimatedRGBABytes: UInt64 {
        let (size, overflow) = (UInt64(width) * UInt64(height)).multipliedReportingOverflow(by: 4)
        return overflow ? .max : size
    }
}

/// Resolve one constrained dimension first, then round the other using the exact display
/// aspect. This avoids compounding sample aspect rounding for anamorphic sources.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public func resolveThumbnailLayout(
    _ geometry: DisplayGeometry, spec: ThumbnailSizeSpec
) throws(ThumbnailStripError) -> ThumbnailLayout {
    try spec.validate()
    let (dw, dh) = geometry.displaySize
    let aspect = geometry.displayAspect
    guard dw > 0, dh > 0, aspect.isFinite, aspect > 0 else {
        throw .invalidTargetSize(SIMD2(dw, dh))
    }
    func dimension(_ raw: Double, cap: UInt32) -> UInt32 {
        guard raw.isFinite else { return 1 }
        return UInt32(max(1, min(Double(cap), raw.rounded())))
    }
    func even(_ value: UInt32, cap: UInt32) -> UInt32 {
        cap < 2 ? 1 : min(cap & ~1, max(2, value & ~1))
    }
    var cap = spec.mode.bounds
    var width: UInt32, height: UInt32
    switch spec.mode {
    case .fitBox:
        let sx = Double(cap.x) / Double(dw)
        let sy = Double(cap.y) / Double(dh)
        let scale = spec.allowUpscale ? min(sx, sy) : min(1, sx, sy)
        if sx <= sy {
            width = dimension(Double(dw) * scale, cap: cap.x)
            height = dimension(Double(width) / aspect, cap: cap.y)
        } else {
            height = dimension(Double(dh) * scale, cap: cap.y)
            width = dimension(Double(height) * aspect, cap: cap.x)
        }
    case .fixedHeight:
        if !spec.allowUpscale { cap.y = min(cap.y, dh) }
        let ideal = (Double(cap.y) * aspect).rounded()
        width = dimension(ideal, cap: cap.x)
        height = ideal <= Double(cap.x) ? cap.y : dimension(Double(cap.x) / aspect, cap: cap.y)
    case .fixedWidth:
        if !spec.allowUpscale { cap.x = min(cap.x, dw) }
        let ideal = (Double(cap.x) / aspect).rounded()
        height = dimension(ideal, cap: cap.y)
        width = ideal <= Double(cap.y) ? cap.x : dimension(Double(cap.y) * aspect, cap: cap.x)
    }
    if spec.evenDimensions {
        width = even(width, cap: cap.x)
        height = even(height, cap: cap.y)
    }
    return .init(outputSize: SIMD2(width, height), sourceDisplay: geometry, displayAspect: aspect,
                 scaleFactor: min(Double(width) / Double(dw), Double(height) / Double(dh)))
}
