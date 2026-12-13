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
    private struct Follower { weak var pixels: Pixels? }
    private var followers: [Follower] = []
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

    func attachFollower(_ target: Pixels) {
        let (size, image) = lock.withLock {
            followers.removeAll { $0.pixels == nil }
            if !followers.contains(where: { $0.pixels === target }) {
                followers.append(Follower(pixels: target))
            }
            return (metadata.size, current)
        }
        // A Pixels read can consult the metadata lock. Never take those two
        // locks in the opposite order, even for a newly attached follower.
        target.storeGPUOnlyFollower(self, size: size, image: image)
        var previous = image
        while true {
            let now = snapshot
            if previous?.primaryMips === now?.primaryMips { return }
            if let now { _ = target.restoreCPU(now, owner: self) }
            else if let previous { target.releaseCPU(previous, owner: self) }
            previous = now
        }
    }

    private func clientsLocked() -> [Pixels] {
        followers.removeAll { $0.pixels == nil }
        var targets = followers.compactMap(\.pixels)
        if let pixels { targets.append(pixels) }
        return targets
    }

    func releaseCPU(_ uploaded: DecodedImage) {
        let targets = lock.withLock {
            if current?.primaryMips === uploaded.primaryMips { current = nil }
            return clientsLocked()
        }
        for target in targets { target.releaseCPU(uploaded, owner: self) }
    }

    func requestReload() {
        let targets = lock.withLock { clientsLocked() }
        guard let pixels = targets.first(where: { $0.imageState?.gpuOnly === self }),
              let state = pixels.imageState else { return }
        let start = lock.withLock {
            guard current == nil && !reloading else { return false }
            reloading = true
            return true
        }
        guard start else { return }
        ImageDecoderPool.shared.submit(.init(reload: self, state: state, pixels: pixels, input: source, wake: wake))
    }

    var hasClient: Bool {
        let targets = lock.withLock { clientsLocked() }
        return targets.contains { $0.imageState?.gpuOnly === self }
    }

    @discardableResult
    func finishReload(_ result: Result<DecodedImage, DecodeFailure>) -> Bool {
        guard case .success(let decoded) = result, !decoded.isAnimated, decoded.mipCount > 0 else {
            lock.withLock { reloading = false; cancel = nil }
            return false
        }
        let targets = lock.withLock {
            reloading = false
            cancel = nil
            current = decoded
            metadata = GpuOnlyMeta(decoded)
            return clientsLocked()
        }
        // Restore all views before any inline upload can release their shared bytes.
        let restored = targets.filter { $0.restoreCPU(decoded, owner: self) }
        for target in restored {
            guard let state = target.imageState, state.gpuOnly === self else { continue }
            target.notifyAll()
            if let device = state.gpu.takePendingReloadDevice() {
                state.dispatchGpuUpload(pixels: target, targetDevice: device)
            } else if state.gpu.warmRequested && !state.gpu.isResident {
                state.dispatchGpuUpload(pixels: target, targetDevice: nil)
            }
        }
        return !restored.isEmpty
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
