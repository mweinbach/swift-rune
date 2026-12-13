// rune-core/src/vector/lottie/limits.rs
import Foundation
import RuneMotion

/// Both input size and work done while expanding a composition are bounded.
public struct LottieLimits: Hashable, Sendable {
    public var maxBytes = 4 * 1024 * 1024
    public var maxJsonDepth = 64
    public var maxJsonValues = 250_000
    public var maxDimension: Float = 16_384
    public var maxLayers = 2_048
    public var maxShapes = 4_096
    public var maxKeyframes = 4_096
    public var maxTotalKeyframes = 65_536
    public var maxVertices = 8_192
    public var maxTotalVertices = 131_072
    public var maxPrecompDepth = 16
    public var maxRepeaterCopies = 64
    public var maxMarkers = 512

    public init() {}
}

public enum LottieError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case inputTooLarge(bytes: Int, max: Int)
    case jsonDepthExceeded(max: Int)
    case jsonNodeLimitExceeded(max: Int)
    case invalidJson(String)
    case invalidDocument(String)
    case dimensionOutOfBounds(width: Float, height: Float, max: Float)
    case invalidFrameRate(Double)
    case invalidFrameRange(inFrame: Double, outFrame: Double)
    case layerLimitExceeded(max: Int)
    case shapeLimitExceeded(max: Int)
    case keyframeLimitExceeded(max: Int)
    case vertexLimitExceeded(max: Int)
    case precompDepthExceeded(max: Int)
    case invalidArchive(String)
    case archivePathTraversal(String)
    case archiveEntryLimitExceeded(count: Int, max: Int)
    case archiveSizeLimitExceeded(bytes: Int, max: Int)
    case archiveCompressionRatioExceeded(compressed: Int, decompressed: Int, maxRatio: Int)
    case invalidManifest(String)
    case animationNotFound(String)
    case imageAssetLimitExceeded(max: Int)
    case io(String)
    case urlRejected(String)
    case cancelled

    public var errorDescription: String? { description }
    public var description: String {
        switch self {
        case let .inputTooLarge(bytes, max): "lottie input too large (\(bytes) bytes > max \(max))"
        case .jsonDepthExceeded(let max): "lottie JSON nesting depth exceeded limit (\(max))"
        case .jsonNodeLimitExceeded(let max): "lottie JSON value count exceeded limit (\(max))"
        case .invalidJson(let msg): "invalid lottie JSON: \(msg)"
        case .invalidDocument(let msg): "invalid lottie document: \(msg)"
        case let .dimensionOutOfBounds(w, h, max): "lottie dimensions \(w)x\(h) out of bounds (0 < dim <= \(max))"
        case .invalidFrameRate(let fr): "invalid lottie frame rate: \(fr)"
        case let .invalidFrameRange(start, end): "invalid lottie frame range: \(start)..\(end)"
        case .layerLimitExceeded(let max): "lottie layer count exceeded limit (\(max))"
        case .shapeLimitExceeded(let max): "lottie shape count exceeded limit (\(max))"
        case .keyframeLimitExceeded(let max): "lottie keyframe count exceeded limit (\(max))"
        case .vertexLimitExceeded(let max): "lottie path vertex count exceeded limit (\(max))"
        case .precompDepthExceeded(let max): "lottie precomp nesting exceeded limit (\(max)) or cycled"
        case .invalidArchive(let msg): "invalid .lottie archive: \(msg)"
        case .archivePathTraversal(let msg): "unsafe .lottie path: \(msg)"
        case let .archiveEntryLimitExceeded(count, max): ".lottie archive entry count (\(count)) exceeded limit (\(max))"
        case let .archiveSizeLimitExceeded(bytes, max): ".lottie archive size (\(bytes) bytes) exceeded limit (\(max))"
        case let .archiveCompressionRatioExceeded(c, d, ratio):
            ".lottie entry inflation ratio (\(d)/\(c)) exceeded max \(ratio)x"
        case .invalidManifest(let msg): "invalid .lottie manifest: \(msg)"
        case .animationNotFound(let id): "animation `\(id)` not found in .lottie archive"
        case .imageAssetLimitExceeded(let max): "lottie image asset exceeded limit (\(max))"
        case .io(let msg): "lottie I/O error: \(msg)"
        case .urlRejected(let msg): "lottie URL rejected: \(msg)"
        case .cancelled: "lottie load cancelled"
        }
    }
}

public enum LottieWarningKind: Sendable, Hashable {
    case textLayerSkipped, imageLayerSkipped, unsupportedLayerType, unsupportedBlendMode
    case unsupportedMaskMode, unsupportedMatteMode, unsupportedEffect, expressionIgnored
    case threeDLayerFlattened, mergePathsDegraded, parentCycleBroken, missingPrecompAsset
}

public struct LottieWarning: Sendable, Equatable {
    public let kind: LottieWarningKind
    public internal(set) var count: Int
    public let detail: String
}

public struct LottieMarker: Sendable, Equatable {
    public let name: String
    public let frame: Double
    public let durationFrames: Double
    public var endFrame: Double { frame + max(0, durationFrames) }

    public init(name: String, frame: Double, durationFrames: Double) {
        self.name = name
        self.frame = frame
        self.durationFrames = durationFrames
    }
}

/// Immutable animation shared by players and the image cache.
public final class LottieAnimation: Sendable {
    public let name: String?
    public let frameRate: Double
    public let inFrame: Double
    public let outFrame: Double
    public let scene: VectorScene
    public let markers: [LottieMarker]
    public let warnings: [LottieWarning]
    public let imageAssets: [LottieImageAsset]
    public let estimatedBytes: Int

    init(name: String?, frameRate: Double, inFrame: Double, outFrame: Double, scene: VectorScene,
         markers: [LottieMarker], warnings: [LottieWarning], imageAssets: [LottieImageAsset],
         estimatedBytes: Int) {
        self.name = name
        self.frameRate = frameRate
        self.inFrame = inFrame
        self.outFrame = outFrame
        self.scene = scene
        self.markers = markers
        self.warnings = warnings
        self.imageAssets = imageAssets
        self.estimatedBytes = estimatedBytes
    }

    public static func fromJsonStr(_ json: String, limits: LottieLimits = .init()) throws -> LottieAnimation {
        guard json.utf8.count <= limits.maxBytes || json.hasPrefix("\u{FEFF}") else {
            throw LottieError.inputTooLarge(bytes: json.utf8.count, max: limits.maxBytes)
        }
        return try fromJsonSlice(Array(json.utf8), limits: limits)
    }

    public static func fromJsonSlice(_ bytes: [UInt8], limits: LottieLimits = .init()) throws -> LottieAnimation {
        try LottieLowering(limits).parse(bytes)
    }

    public var size: Vec2 { scene.viewBox }
    public var frameCount: Double { max(0, outFrame - inFrame) }
    public var durationSecs: Double { frameCount / frameRate }
    public func frameToSecs(_ frame: Double) -> Double {
        guard frame.isFinite else { return 0 }
        return max(0, (min(outFrame, max(inFrame, frame)) - inFrame) / frameRate)
    }
    public func secsToFrame(_ secs: Double) -> Double {
        guard secs.isFinite else { return inFrame }
        return inFrame + min(durationSecs, max(0, secs)) * frameRate
    }
    public func marker(_ name: String) -> LottieMarker? { markers.first { $0.name == name } }
    public func imageAsset(_ id: String) -> LottieImageAsset? { imageAssets.first { $0.id == id } }
    // The vector renderer retains image data for inspection but skips raster layers.
    public var drawableImageAssetIds: [String] { [] }
    public func sampleShape(_ seconds: Double) -> Shape { scene.sampleShape(seconds) }
    public func sampleFrame(_ frame: Double) -> Shape {
        var shape = Shape()
        scene.sampleIntoAt(frameToSecs(frame), holdEnd: frame >= outFrame && durationSecs > 0, &shape)
        return shape
    }
    public func sampleShapeIn(_ viewport: Vec2, _ seconds: Double, fit: VectorFit = .stretch) -> Shape {
        scene.sampleShapeIn(viewport, seconds, fit: fit)
    }
}
