import Foundation

/// External browser sources have their own bounded allocation policy.
public let MAX_WEB_EXTERNAL_IMAGE_DIM: UInt32 = 8192

public enum WebExternalImageKind: UInt32, CaseIterable, Sendable {
    case videoFrame, imageBitmap, htmlCanvas, offscreenCanvas, htmlVideo

    public var name: String {
        switch self {
        case .videoFrame: "VideoFrame"
        case .imageBitmap: "ImageBitmap"
        case .htmlCanvas: "HTMLCanvasElement"
        case .offscreenCanvas: "OffscreenCanvas"
        case .htmlVideo: "HTMLVideoElement"
        }
    }
    public var defaultCloseOnDrop: Bool { self == .videoFrame }
    public var supportsClose: Bool { self == .videoFrame || self == .imageBitmap }
    public var supportsDirectWebGL2Copy: Bool { self == .imageBitmap || self == .htmlCanvas || self == .htmlVideo }
    public var supportsWebGPUCopy: Bool { true }
    public var supportsCPUCanvasDraw: Bool { true }
}

public enum WebGpuUploadPath: Sendable, Equatable {
    case directCopy, stageVia2dCanvas
}

public func planGpuUploadPath(
    kind: WebExternalImageKind, isWebGPU: Bool, flipY: Bool, premultipliedAlpha: Bool
) -> WebGpuUploadPath {
    if isWebGPU { return .directCopy }
    // WebGL ignores the pixel-store transform flags for an ImageBitmap.
    if kind == .imageBitmap && (flipY || premultipliedAlpha) { return .stageVia2dCanvas }
    return kind.supportsDirectWebGL2Copy ? .directCopy : .stageVia2dCanvas
}

public func effectiveWebMaxDim(_ deviceLimit: UInt32) -> UInt32 {
    min(deviceLimit, MAX_WEB_EXTERNAL_IMAGE_DIM)
}

@discardableResult
public func validateWebExternalSize(_ size: SIMD2<UInt32>) throws -> SIMD2<UInt32> {
    guard size.x > 0, size.y > 0 else {
        throw NativeSurfaceError.importFailed("web external image dimensions must be non-zero")
    }
    guard max(size.x, size.y) <= MAX_WEB_EXTERNAL_IMAGE_DIM else {
        throw NativeSurfaceError.importFailed(
            "web external image dimensions \(size.x)x\(size.y) exceed safe limit \(MAX_WEB_EXTERNAL_IMAGE_DIM)"
        )
    }
    return size
}

@discardableResult
public func validateWebGpuSize(_ size: SIMD2<UInt32>, maxTextureDimension2D: UInt32) throws -> SIMD2<UInt32> {
    try validateWebExternalSize(size)
    let limit = effectiveWebMaxDim(maxTextureDimension2D)
    guard limit > 0 else { throw NativeSurfaceError.importFailed("GPU device reported zero maxTextureDimension2D") }
    guard max(size.x, size.y) <= limit else {
        throw NativeSurfaceError.importFailed(
            "web external image dimensions \(size.x)x\(size.y) exceed GPU texture limit \(limit)"
        )
    }
    return size
}

public func clampWebExternalSize(_ size: SIMD2<UInt32>, maxTextureDimension2D: UInt32) -> SIMD2<UInt32>? {
    let limit = effectiveWebMaxDim(maxTextureDimension2D)
    guard size.x > 0, size.y > 0, limit > 0 else { return nil }
    return SIMD2(min(limit, size.x), min(limit, size.y))
}

public enum TextureAllocReason: Sendable, Equatable {
    case initial
    case sizeChanged(from: SIMD2<UInt32>, to: SIMD2<UInt32>)
    case exportedSnapshot
    case sourceKindChanged
}

public enum TextureSlotAction: Sendable, Equatable {
    case reuse(size: SIMD2<UInt32>)
    case allocate(size: SIMD2<UInt32>, reason: TextureAllocReason)
}

public func planTextureSlot(
    existingSize: SIMD2<UInt32>?, existingExported: Bool, existingIsWebExternal: Bool,
    nextSize: SIMD2<UInt32>, maxTextureDimension2D: UInt32
) throws -> TextureSlotAction {
    let size = try validateWebGpuSize(nextSize, maxTextureDimension2D: maxTextureDimension2D)
    guard let prior = existingSize else { return .allocate(size: size, reason: .initial) }
    if !existingIsWebExternal { return .allocate(size: size, reason: .sourceKindChanged) }
    if existingExported { return .allocate(size: size, reason: .exportedSnapshot) }
    if prior == size { return .reuse(size: size) }
    return .allocate(size: size, reason: .sizeChanged(from: prior, to: size))
}

public struct WebTextureSlot: Sendable, Equatable {
    public private(set) var currentSize: SIMD2<UInt32>?
    public private(set) var allocations: UInt64 = 0
    public private(set) var reuses: UInt64 = 0

    public init() {}

    public mutating func transition(
        nextSize: SIMD2<UInt32>, exported: Bool, sourceMatches: Bool, maxTextureDimension2D: UInt32
    ) throws -> TextureSlotAction {
        let action = try planTextureSlot(
            existingSize: currentSize, existingExported: exported, existingIsWebExternal: sourceMatches,
            nextSize: nextSize, maxTextureDimension2D: maxTextureDimension2D
        )
        currentSize = nextSize
        switch action {
        case .reuse: if reuses < .max { reuses += 1 }
        case .allocate: if allocations < .max { allocations += 1 }
        }
        return action
    }

    public mutating func reset() { currentSize = nil }
}

public struct WebExternalCpuDrawPlan: Equatable, Sendable, Encodable {
    public let clip: SIMD4<Double>
    /// Canvas2D's six scalar transform arguments. The origin is the center
    /// of the displayed image so orientation and mirror share one pivot.
    public let transform: [Double]
    public let srcSize: SIMD2<Double>
    public let alpha: Double
    public let smoothing: Bool
}

public func planCpuDraw(
    frameSize: SIMD2<UInt32>, drawRect: SIMD4<Float>, drawClip: SIMD4<Float>,
    fit: SurfaceFit, place: SurfacePlace, opacity: Float, filter: ImageFilter,
    orient: Orient, mirrored: Bool
) -> WebExternalCpuDrawPlan? {
    guard frameSize.x > 0, frameSize.y > 0, orient.isValid, opacity.isFinite, opacity > 0,
          drawRect.x.isFinite, drawRect.y.isFinite, drawRect.z.isFinite, drawRect.w.isFinite,
          drawRect.z > 0, drawRect.w > 0 else { return nil }
    let x = Double(max(drawRect.x, drawClip.x)), y = Double(max(drawRect.y, drawClip.y))
    let width = Double(min(drawRect.x + drawRect.z, drawClip.z)) - x
    let height = Double(min(drawRect.y + drawRect.w, drawClip.w)) - y
    guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
    let upright = orient.upright(width: frameSize.x, height: frameSize.y)
    let image = place.imageRect(forNode: drawRect, imageSize: upright, fit: fit)
    guard image.x.isFinite, image.y.isFinite, image.z.isFinite, image.w.isFinite,
          image.z > 0, image.w > 0 else { return nil }
    let sx = Double(image.z) / Double(upright.0) * (mirrored ? -1 : 1)
    let sy = Double(image.w) / Double(upright.1)
    return WebExternalCpuDrawPlan(
        clip: [x, y, width, height],
        transform: [Double(orient.m00) * sx, Double(orient.m01) * sy,
                    Double(orient.m10) * sx, Double(orient.m11) * sy,
                    Double(image.x) + Double(image.z) * 0.5, Double(image.y) + Double(image.w) * 0.5],
        srcSize: SIMD2(Double(frameSize.x), Double(frameSize.y)),
        alpha: Double(min(1, opacity)), smoothing: filter == .linear
    )
}
