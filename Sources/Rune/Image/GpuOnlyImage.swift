import Foundation

extension ImageDecodeInput {
    /// Only reloadable inputs can opt out of retained CPU storage. Manually
    /// supplied RGBA and block buffers have no independent backing source.
    var gpuReloadSource: ImageDecodeInput? {
        let policy: ImageLimits
        switch self {
        case .encodedLimited(_, let limits), .encodedScaledLimited(_, _, let limits),
             .fileLimited(_, _, let limits), .fileScaled(_, _, let limits):
            policy = limits
        default: return nil
        }
        return policy.gpuOnly ? self : nil
    }
}

/// Compact metadata survives eviction of all decoded pixel buffers.
struct GpuOnlyMeta: Sendable {
    let size: SIMD2<UInt32>
    let intrinsicSize: (width: Float, height: Float)?
    let gamut: ColorGamut
    let opaque: Bool
    let mipCount: Int
    let block: BlockUploadInfo?

    init(_ decoded: DecodedImage) {
        size = SIMD2(decoded.width, decoded.height)
        intrinsicSize = decoded.intrinsicSize
        gamut = decoded.gamut
        opaque = decoded.opaque
        mipCount = decoded.mipCount
        block = decoded.blockInfo
    }

    func level(for drawn: SIMD2<Float>, filter: ImageFilter = .linear, limit: UInt32 = .max) -> Int {
        ImageMipChain.level(size: size, count: mipCount, drawn: drawn, filter: filter, limit: limit)
    }
}

/// One shared reload per source, independent of the number of windows and devices.
/// A completed upload can release only the exact snapshot it consumed.
final class GpuOnlyImage: @unchecked Sendable {
    private let lock = NSLock()
    private var current: DecodedImage?
    private var metadata: GpuOnlyMeta
    private let source: ImageDecodeInput
    private let wake: @Sendable () -> Void
    private weak var state: CachedImageState?
    private weak var pixels: Pixels?
    private var reloading = false
    private var cancel: (@Sendable () -> Void)?

    init(decoded: DecodedImage, source: ImageDecodeInput, state: CachedImageState,
         pixels: Pixels, wake: @escaping @Sendable () -> Void) {
        current = decoded
        metadata = GpuOnlyMeta(decoded)
        self.source = source
        self.state = state
        self.pixels = pixels
        self.wake = wake
    }

    deinit { cancel?() }

    var snapshot: DecodedImage? { lock.withLock { current } }
    var meta: GpuOnlyMeta { lock.withLock { metadata } }
    var isReloading: Bool { lock.withLock { reloading } }

    func onAbandon(_ body: @escaping @Sendable () -> Void) {
        let needed = lock.withLock {
            if reloading { cancel = body }
            return reloading
        }
        if !needed { body() }
    }

    func releaseCPU(_ uploaded: DecodedImage) {
        pixels?.releaseCPU(uploaded, owner: self)
        lock.withLock {
            if current?.primaryMips === uploaded.primaryMips { current = nil }
        }
    }

    func requestReload() {
        guard let state, let pixels else { return }
        let start = lock.withLock {
            guard current == nil && !reloading else { return false }
            reloading = true
            return true
        }
        guard start else { return }
        ImageDecoderPool.shared.submit(.init(reload: self, state: state, pixels: pixels, input: source, wake: wake))
    }

    @discardableResult
    func finishReload(_ result: Result<DecodedImage, DecodeFailure>) -> Bool {
        guard case .success(let decoded) = result, !decoded.isAnimated, decoded.mipCount > 0,
              let state, state.gpuOnly === self, let pixels else {
            lock.withLock { reloading = false; cancel = nil }
            return false
        }
        lock.withLock {
            reloading = false
            cancel = nil
            current = decoded
            metadata = GpuOnlyMeta(decoded)
        }
        guard pixels.restoreCPU(decoded, owner: self) else { return false }
        pixels.notifyAll()
        if let target = state.gpu.takePendingReloadDevice() {
            state.dispatchGpuUpload(pixels: pixels, targetDevice: target)
        } else if state.gpu.warmRequested && !state.gpu.isResident {
            state.dispatchGpuUpload(pixels: pixels, targetDevice: nil)
        }
        return true
    }
}

/// Temporary access to the source of a standalone compressed texture.
/// Hold through upload, then pass it to the matching atlas finish method.
public struct BlockUpload: Sendable {
    let decoded: DecodedImage
    let gpuOnly: GpuOnlyImage?

    public func level(_ index: Int) -> (width: UInt32, height: UInt32, bytes: [UInt8])? {
        decoded.blockLevel(index)
    }

    public func decodeLevelRGBA(_ level: Int) -> (width: UInt32, height: UInt32, bytes: [UInt8])? {
        try? decoded.blocks?.decodeRaw(level)
    }
}
