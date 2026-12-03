import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(simd)
import simd
#endif

// MARK: - 1. Image Constants, ImageId, Animation Loop Bound & URL Set (`image.rs`, `from_url.rs`, `animated.rs`)

/// Default shelf atlas page dimension (`rune::image::pixels::IMAGE_ATLAS_SIZE`).
public let IMAGE_ATLAS_SIZE: UInt32 = 1024

/// Maximum image dimension supported by mip generation and image atlas placement (`8192`).
public let IMAGE_MAX_SIDE: UInt32 = 8192

/// Process-wide GPU texture side limit (`rune_image::pixels::{limit_side, max_side}`, `#1611`).
public enum ImageAtlasLimits: Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var limitValue: UInt32 = IMAGE_MAX_SIDE

    /// Declares that a GPU in this process supports textures of at most `side` texels per side.
    /// `ImageAtlas` will clamp mip selection to the largest mip level fitting within `maxSide()`.
    public static func limitSide(_ side: UInt32) {
        let clamped = max(1, side)
        lock.withLock {
            if clamped < limitValue { limitValue = clamped }
        }
    }

    /// Returns the largest texture side `ImageAtlas` will place.
    public static func maxSide() -> UInt32 {
        lock.withLock { limitValue }
    }

    /// Test helper: resets the process-wide side limit (for isolated unit tests).
    internal static func resetForTesting(to side: UInt32 = IMAGE_MAX_SIDE) {
        lock.withLock { limitValue = max(1, side) }
    }
}

/// SHA-256 content-addressable image identity (`rune::ImageId`, 32-byte digest).
public struct ImageId: Hashable, Sendable {
    public let bytes: [UInt8]

    public init(bytes: [UInt8]) {
        precondition(bytes.count == 32, "ImageId requires 32 bytes")
        self.bytes = bytes
    }

    public static func contentHash(_ data: Data) -> ImageId {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return ImageId(bytes: Array(digest))
        #else
        return ImageId(bytes: ImageContentDigest.sha256(data))
        #endif
    }

    public static func forURL(_ url: String, pixelSize: UInt32) -> ImageId {
        var payload = Data("rune-url\0".utf8)
        payload.append(Data(url.utf8))
        payload.append(0)
        var le = pixelSize.littleEndian
        withUnsafeBytes(of: &le) { payload.append(contentsOf: $0) }
        return contentHash(payload)
    }

    public static func forURLSet(selectedURL: String, srcset: String) -> ImageId {
        var payload = Data("rune-url-set\0".utf8)
        payload.append(Data(selectedURL.utf8))
        payload.append(0)
        payload.append(Data(srcset.utf8))
        return contentHash(payload)
    }
}

/// Source entry for responsive `ImageCache.urlSet` selection (`rune::image::from_url`).
public enum ImageURLSet {
    public struct Source: Equatable, Sendable {
        public var url: String
        public var widthPixels: UInt32

        public init(url: String, widthPixels: UInt32) {
            self.url = url
            self.widthPixels = widthPixels
        }
    }

    /// Selects the narrowest source `>= ceil(sizePt * scale)`, or the widest available (`from_url::url_set`).
    public static func select(
        sources: [Source],
        sizePt: Float,
        scale: Float
    ) -> (selected: Source, srcset: String, id: ImageId)? {
        guard !sources.isEmpty else { return nil }
        let sorted = sources.sorted { $0.widthPixels < $1.widthPixels }
        let needed = (sizePt * max(1.0, scale)).rounded(.up)
        let chosen = sorted.first { Float($0.widthPixels) >= needed } ?? sorted.last!
        let srcset = sorted.map { "\($0.url) \($0.widthPixels)w" }.joined(separator: ", ")
        let id = ImageId.forURLSet(selectedURL: chosen.url, srcset: srcset)
        return (chosen, srcset, id)
    }
}

extension DecodedImage {
    /// Selects the animated frame at `elapsedSeconds`, honoring `loopCount > 0` (`D-G2`, `animated::Motion::at`).
    public func frameStoppingAfterLoops(at elapsedSeconds: Double) -> AnimatedImageFrame? {
        guard !frames.isEmpty else { return nil }
        return frames[framePosition(at: elapsedSeconds, startingAt: 0).index]
    }

    /// Converts mip 0 (linear-premultiplied sRGB RGBA8) back to straight-alpha sRGB RGBA8,
    /// downsampling a 2×-rasterized SVG to its rounded intrinsic size when smaller (`readback::decoded_to_rgba`).
    public func toRGBA() -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        guard let mip = mips.first else { return nil }
        let straight = LinearMipGenerator.straightRGBA(Array(mip.rgba))
        let full = (mip.width, mip.height)
        guard let intrinsic = intrinsicSize else {
            return (full.0, full.1, straight)
        }
        func side(_ v: Float) -> UInt32 {
            v.isFinite ? UInt32(max(1.0, v.rounded())) : UInt32.max
        }
        let nw = side(intrinsic.width), nh = side(intrinsic.height)
        if nw > full.0 || nh > full.1 {
            return (full.0, full.1, straight)
        }
        return try? LinearMipGenerator.downsampleRGBATo(width: full.0, height: full.1, bytes: straight, targetWidth: nw, targetHeight: nh)
    }

    /// Borrows mip-0 bytes (or straight RGBA for 2× SVGs downsampled to intrinsic size) for
    /// off-thread un-premultiplication and PNG encoding (`readback::with_decoded_copy_pixels`).
    public func withCopyPixels<R>(_ body: (CopyPixels) -> R) -> R? {
        guard let mip = mips.first else { return nil }
        let full = (mip.width, mip.height)
        if let intrinsic = intrinsicSize {
            func side(_ v: Float) -> UInt32 {
                v.isFinite ? UInt32(max(1.0, v.rounded())) : UInt32.max
            }
            let nw = side(intrinsic.width), nh = side(intrinsic.height)
            if nw <= full.0 && nh <= full.1 && (nw != full.0 || nh != full.1) {
                let straight = LinearMipGenerator.straightRGBA(Array(mip.rgba))
                if let (w, h, down) = try? LinearMipGenerator.downsampleRGBATo(width: full.0, height: full.1, bytes: straight, targetWidth: nw, targetHeight: nh) {
                    return body(.straight(width: w, height: h, bytes: down))
                }
            }
        }
        return body(.premulMip0(width: full.0, height: full.1, bytes: Array(mip.rgba)))
    }
}

// MARK: - 2. Streaming Pixel Buffer (`rune::image::pixels::Pixels`)

/// Shared reference-counted RGBA storage so `Pixels.replace` can recycle unshared buffers
/// without allocating a new wrapper (`#1844`, `#1907`) and `ImageAtlas` copies outside the lock (`#1832`).
private final class SharedRGBABuffer: @unchecked Sendable {
    var bytes: [UInt8]
    /// Caller-owned shared bytes (`FrameData::SharedRgba`, `9975c7b2e`): never recycled or mutated in place.
    let shared: SharedPixelBytes?
    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        self.shared = nil
    }
    init(shared: SharedPixelBytes) {
        self.bytes = shared.bytes
        self.shared = shared
    }
}

/// Immutable, reference-counted straight-alpha sRGB RGBA8 bytes that a producer's cache and any
/// number of `Pixels` handles share with zero CPU copy (`Arc<[u8]>` in `Pixels::from_shared` /
/// `Pixels::set_shared`, `9975c7b2e`). GPU uploads read straight from `bytes`.
public final class SharedPixelBytes: @unchecked Sendable {
    /// The shared bytes (`width * height * 4`, rows top first).
    public let bytes: [UInt8]

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    public var count: Int { bytes.count }
    public var isEmpty: Bool { bytes.isEmpty }
}

/// `width * height * 4` without overflow (`pixels.rs::rgba_byte_len`).
@inline(__always)
func pixelsRGBAByteLen(_ width: UInt32, _ height: UInt32) -> Int? {
    let (n, o1) = Int(width).multipliedReportingOverflow(by: Int(height))
    let (bytes, o2) = n.multipliedReportingOverflow(by: 4)
    return o1 || o2 ? nil : bytes
}

/// Streamable per-frame RGBA8 image buffer (`rune::Pixels`).
public final class Pixels: @unchecked Sendable {
    private final class IDGenerator: @unchecked Sendable {
        let lock = NSLock()
        var next: UInt64 = 1
        func take() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            let value = next
            next &+= 1
            return value
        }
    }
    private static let idGenerator = IDGenerator()

    public let id: UInt64
    private let lock = NSLock()
    private var widthValue: UInt32 = 0
    private var heightValue: UInt32 = 0
    private var rgbaBuffer: SharedRGBABuffer?
    private var decodedMips: DecodedImage?
    private var generationValue: UInt64 = 0
    private var ticketValue: UInt64 = 0
    private var wakers: [WeakWaker] = []
    private var subscriptions: [LiveSubscription] = []
    internal var cacheRetainOwner: AnyObject?
    public private(set) var sourceURLString: String?
    public private(set) var sourceSetString: String?

    private struct WeakWaker {
        weak var ref: Waker?
    }

    public init() {
        self.id = Self.idGenerator.take()
    }

    private convenience init(width: UInt32, height: UInt32, buffer: SharedRGBABuffer) {
        self.init()
        widthValue = width
        heightValue = height
        rgbaBuffer = buffer
        generationValue = 1
    }

    /// Creates a handle owning straight-alpha sRGB RGBA8 bytes (`width * height * 4` bytes, rows top
    /// first) without copying `rgba` (`Pixels::from_rgba`, `9975c7b2e`). The initial generation is
    /// non-zero so the first `ImageAtlas` placement stages it immediately.
    ///
    /// Returns an empty handle if `rgba.count` does not match `width * height * 4` or is empty,
    /// matching `set`.
    public static func fromRGBA(width: UInt32, height: UInt32, rgba: [UInt8]) -> Pixels {
        guard !rgba.isEmpty, pixelsRGBAByteLen(width, height) == rgba.count,
              width <= IMAGE_MAX_SIDE, height <= IMAGE_MAX_SIDE else { return Pixels() }
        return Pixels(width: width, height: height, buffer: SharedRGBABuffer(rgba))
    }

    /// Creates a handle sharing `shared` straight-alpha sRGB RGBA8 bytes with zero CPU copy and zero
    /// extra buffer allocation, so a producer's cache and the view share one buffer and GPU upload
    /// reads directly from it (`Pixels::from_shared`, `9975c7b2e`).
    ///
    /// Returns an empty handle if `shared.count` does not match `width * height * 4` or is empty.
    public static func fromShared(width: UInt32, height: UInt32, _ shared: SharedPixelBytes) -> Pixels {
        guard !shared.isEmpty, pixelsRGBAByteLen(width, height) == shared.count,
              width <= IMAGE_MAX_SIDE, height <= IMAGE_MAX_SIDE else { return Pixels() }
        return Pixels(width: width, height: height, buffer: SharedRGBABuffer(shared: shared))
    }

    /// Replaces the image with shared straight-alpha sRGB RGBA8 bytes without copying them or
    /// allocating another backing buffer (`Pixels::set_shared`, `9975c7b2e`).
    ///
    /// Call from any thread: like `set`, it wakes windows and overlays showing this handle. A buffer
    /// whose length is not `width * height * 4` is dropped without publishing a frame or displacing
    /// the previous one; passing an empty buffer clears the handle.
    public func setShared(width: UInt32, height: UInt32, _ shared: SharedPixelBytes) {
        guard pixelsRGBAByteLen(width, height) == shared.count else { return }
        guard width <= IMAGE_MAX_SIDE, height <= IMAGE_MAX_SIDE else { return }
        let fresh = shared.isEmpty ? nil : SharedRGBABuffer(shared: shared)
        var replaced: SharedRGBABuffer?
        let (toWake, wakesToNotify) = lock.withLock { () -> ([Waker], [LiveWake]) in
            ticketValue &+= 1
            widthValue = width
            heightValue = height
            replaced = rgbaBuffer
            rgbaBuffer = fresh
            decodedMips = nil
            generationValue &+= 1
            return (collectWakersLocked(), collectLiveWakesLocked())
        }
        replaced = nil
        notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
    }

    /// The caller-owned shared bytes currently displayed, if the frame came from `fromShared` /
    /// `setShared` (zero-copy identity check for tests and producers).
    public var sharedBytes: SharedPixelBytes? {
        lock.withLock { rgbaBuffer?.shared }
    }

    public func setSourceURL(_ url: String) {
        lock.lock()
        sourceURLString = url
        lock.unlock()
    }

    public func setSourceSet(_ srcset: String) {
        lock.lock()
        sourceSetString = srcset
        lock.unlock()
    }

    /// Replaces the frame contents with straight-alpha RGBA8 pixels (`Pixels::set`).
    /// Ignores payloads shorter than `width * height * 4` or oversized frames (`> 8192`).
    public func set(width: UInt32, height: UInt32, rgba: [UInt8]) {
        _ = replace(width: width, height: height, rgba: rgba)
    }

    /// Replaces the image like `set` and returns the buffer the previous frame held so streaming
    /// producers can refill and reuse it without per-frame heap allocations (`Pixels::replace`, `#1907`, `#1844`).
    ///
    /// Passing `width == 0` or `height == 0` with empty `rgba` clears the handle to empty.
    /// Oversized dimensions (`> IMAGE_MAX_SIDE`) or undersized payloads are ignored without modifying state.
    @discardableResult
    public func replace(width: UInt32, height: UInt32, rgba: [UInt8]) -> [UInt8] {
        if width == 0 || height == 0 {
            guard rgba.isEmpty else { return [] }
            var oldBuf: SharedRGBABuffer?
            let (toWake, wakesToNotify) = lock.withLock { () -> ([Waker], [LiveWake]) in
                ticketValue &+= 1
                widthValue = 0
                heightValue = 0
                oldBuf = rgbaBuffer
                rgbaBuffer = nil
                decodedMips = nil
                generationValue &+= 1
                return (collectWakersLocked(), collectLiveWakesLocked())
            }
            let reclaimed = reclaimBuffer(&oldBuf)
            notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
            return reclaimed
        }
        guard width <= IMAGE_MAX_SIDE, height <= IMAGE_MAX_SIDE else { return [] }
        // Drop any buffer whose byte length is not exactly `width * height * 4` without
        // publishing a frame or advancing the latest-wins ticket (`pixels.rs::replace`, `5a228fe80`).
        let (pixelCount, mulOF1) = Int(width).multipliedReportingOverflow(by: Int(height))
        let (needed, mulOF2) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !mulOF1, !mulOF2, rgba.count == needed else { return [] }
        let incoming = rgba

        // Fast path: reuse SharedRGBABuffer in place when uniquely referenced.
        let fastResult: ([UInt8], [Waker], [LiveWake])? = lock.withLock {
            if isKnownUniquelyReferenced(&rgbaBuffer), let existing = rgbaBuffer, existing.shared == nil {
                ticketValue &+= 1
                let old = existing.bytes
                existing.bytes = incoming
                widthValue = width
                heightValue = height
                decodedMips = nil
                generationValue &+= 1
                return (old, collectWakersLocked(), collectLiveWakesLocked())
            }
            return nil
        }
        if let (oldBytes, toWake, wakesToNotify) = fastResult {
            notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
            return oldBytes
        }

        // Slow path: allocate wrapper outside lock, swap under lock, reclaim outside lock.
        let fresh = SharedRGBABuffer(incoming)
        var replacedBuf: SharedRGBABuffer?
        let (toWake, wakesToNotify) = lock.withLock { () -> ([Waker], [LiveWake]) in
            ticketValue &+= 1
            widthValue = width
            heightValue = height
            replacedBuf = rgbaBuffer
            rgbaBuffer = fresh
            decodedMips = nil
            generationValue &+= 1
            return (collectWakersLocked(), collectLiveWakesLocked())
        }
        let reclaimed = reclaimBuffer(&replacedBuf)
        notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
        return reclaimed
    }

    private func reclaimBuffer(_ buf: inout SharedRGBABuffer?) -> [UInt8] {
        // Replacing caller-owned shared bytes hands nothing back (`reclaim_rgba`, `9975c7b2e`).
        if let b = buf, b.shared != nil {
            buf = nil
            return []
        }
        if isKnownUniquelyReferenced(&buf), let b = buf {
            let out = b.bytes
            b.bytes = []
            buf = nil
            return out
        }
        buf = nil
        return []
    }

    /// Runs `body` with the current straight-alpha sRGB RGBA frame `(width, height, bytes)` without copying,
    /// releasing the frame lock before `body` executes (`Pixels::with_rgba`, `#1907`).
    /// Returns `nil` when empty or when the handle holds decoded mipmaps from `ImageCache`.
    public func withRGBA<R>(_ body: (UInt32, UInt32, [UInt8]) -> R) -> R? {
        let snap: (UInt32, UInt32, SharedRGBABuffer)? = lock.withLock {
            guard let buf = rgbaBuffer, widthValue > 0, heightValue > 0 else { return nil }
            return (widthValue, heightValue, buf)
        }
        guard let (w, h, buf) = snap else { return nil }
        return body(w, h, buf.bytes)
    }

    /// Reads the current pixels back as straight-alpha sRGB RGBA8 (`width * height * 4` bytes,
    /// rows top first), whether raw RGBA or decoded mipmaps (`Pixels::to_rgba`, `#2338`).
    public func toRGBA() -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        let snap = snapshot()
        if let decoded = snap.mips {
            return decoded.toRGBA()
        }
        guard let buf = snap.rgbaBuffer, snap.width > 0, snap.height > 0 else { return nil }
        return (snap.width, snap.height, buf.bytes)
    }

    /// Borrows the current frame's pixels (straight RGBA or mip-0 premul) for clipboard PNG encoding (`Pixels::with_copy_pixels`).
    public func withCopyPixels<R>(_ body: (CopyPixels) -> R) -> R? {
        let snap = snapshot()
        if let decoded = snap.mips {
            return decoded.withCopyPixels(body)
        }
        guard let buf = snap.rgbaBuffer, snap.width > 0, snap.height > 0 else { return nil }
        return body(.straight(width: snap.width, height: snap.height, bytes: buf.bytes))
    }

    internal func advanceTicket() -> UInt64 {
        lock.withLock {
            ticketValue &+= 1
            return ticketValue
        }
    }

    internal func isCurrentTicket(_ ticket: UInt64) -> Bool {
        lock.withLock { ticketValue == ticket }
    }

    /// Stores `image` only if `ticket` is still the latest-wins ticket (`Pixels::store_mips_if_current`).
    @discardableResult
    internal func storeMipsIfCurrent(ticket: UInt64, image: DecodedImage) -> Bool {
        guard let base = image.mips.first, base.width > 0, base.height > 0,
              base.width <= IMAGE_MAX_SIDE, base.height <= IMAGE_MAX_SIDE,
              base.rgba.count == Int(base.width) * Int(base.height) * 4 else { return false }
        let result: ([Waker], [LiveWake])? = lock.withLock {
            guard ticketValue == ticket else { return nil }
            widthValue = base.width
            heightValue = base.height
            rgbaBuffer = nil
            decodedMips = image
            generationValue &+= 1
            return (collectWakersLocked(), collectLiveWakesLocked())
        }
        guard let (toWake, wakesToNotify) = result else { return false }
        if let stream = image.streamMotion {
            stream.attachNotifier { [weak self] in
                self?.notifyAll()
            }
        }
        notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
        return true
    }

    /// Stores decoded mipmaps without notifying subscribers yet so `CachedImage.resolve` can
    /// publish `isReady` after storing pixels and then notify (`store_mips`, `#1741`).
    internal func storeDecodedWithoutNotifying(_ image: DecodedImage) {
        guard let base = image.mips.first, base.width > 0, base.height > 0,
              base.width <= IMAGE_MAX_SIDE, base.height <= IMAGE_MAX_SIDE,
              base.rgba.count == Int(base.width) * Int(base.height) * 4 else { return }
        if let stream = image.streamMotion {
            stream.attachNotifier { [weak self] in
                self?.notifyAll()
            }
        }
        lock.withLock {
            ticketValue &+= 1
            widthValue = base.width
            heightValue = base.height
            rgbaBuffer = nil
            decodedMips = image
            generationValue &+= 1
        }
    }

    internal func notifyAll() {
        let (toWake, wakesToNotify) = lock.withLock {
            (collectWakersLocked(), collectLiveWakesLocked())
        }
        notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
    }

    public func setDecoded(_ image: DecodedImage) {
        storeDecodedWithoutNotifying(image)
        notifyAll()
    }

    private func collectWakersLocked() -> [Waker] {
        wakers.removeAll { $0.ref == nil }
        return wakers.compactMap(\.ref)
    }

    private func collectLiveWakesLocked() -> [LiveWake] {
        subscriptions.removeAll { $0.wake == nil }
        return subscriptions.compactMap { sub in
            guard sub.isActive, let w = sub.wake else { return nil }
            return w
        }
    }

    private func notifySubscribers(toWake: [Waker], wakesToNotify: [LiveWake]) {
        for w in toWake { w.wake() }
        for w in wakesToNotify { w.notify() }
    }

    public func subscribe(_ waker: Waker) {
        lock.lock()
        wakers.removeAll { $0.ref == nil }
        if !wakers.contains(where: { $0.ref === waker }) {
            wakers.append(WeakWaker(ref: waker))
        }
        lock.unlock()
    }

    public func subscribe(_ wake: LiveWake) -> LiveSubscription {
        lock.lock()
        subscriptions.removeAll { !$0.isActive || $0.wake == nil }
        if let existing = subscriptions.first(where: { $0.wake === wake }) {
            lock.unlock()
            return existing
        }
        let sub = LiveSubscription(sourceId: id, wake: wake)
        subscriptions.append(sub)
        lock.unlock()
        return sub
    }

    public var size: (width: UInt32, height: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        return (widthValue, heightValue)
    }

    public var generation: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }

    public var signature: (id: UInt64, generation: UInt64) {
        lock.withLock { (id, generationValue) }
    }

    public func rgbaBytes() -> [UInt8] {
        let snap = snapshot()
        return snap.mips?.mips.first.map { Array($0.rgba) } ?? (snap.rgbaBuffer?.bytes ?? [])
    }

    public var isPremultiplied: Bool {
        lock.lock()
        defer { lock.unlock() }
        return decodedMips != nil
    }

    /// Test helper: raw identity of the current shared RGBA storage for in-place reuse verification.
    internal var rgbaStorageObjectIdentifierForTest: ObjectIdentifier? {
        lock.withLock { rgbaBuffer.map(ObjectIdentifier.init) }
    }

    fileprivate func snapshot() -> (width: UInt32, height: UInt32, rgbaBuffer: SharedRGBABuffer?, mips: DecodedImage?, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (widthValue, heightValue, rgbaBuffer, decodedMips, generationValue)
    }
}

/// An atomic pixel snapshot. The raw RGBA is only materialized when an upload is needed.
internal struct PixelsPresentation {
    let width: UInt32
    let height: UInt32
    let generation: UInt64
    let frameIndex: Int
    let nextDeadline: Double?
    fileprivate let rgbaBuffer: SharedRGBABuffer?
    fileprivate let frameBytes: Data?
    fileprivate let mips: [ImageMipLevel]?
    var rgba: [UInt8] { (frameBytes ?? mips?.first?.rgba).map(Array.init) ?? (rgbaBuffer?.bytes ?? []) }
    var premultiplied: Bool { mips != nil && frameBytes == nil }

    /// Smallest mip at least as large as `drawnSize` in both axes, honoring `filter` and `ImageAtlasLimits.maxSide()`.
    func selectedMip(for drawnSize: SIMD2<Float>, filter: ImageFilter = .linear) -> (level: Int, mip: ImageMipLevel)? {
        guard let mips, !mips.isEmpty else { return nil }
        var level = 0
        if filter == .linear {
            let minW = min(max(1.0, drawnSize.x), Float(width))
            let minH = min(max(1.0, drawnSize.y), Float(height))
            while level + 1 < mips.count {
                let next = mips[level + 1]
                if Float(next.width) < minW || Float(next.height) < minH { break }
                level += 1
            }
        }
        let limit = ImageAtlasLimits.maxSide()
        while max(mips[level].width, mips[level].height) > limit && level + 1 < mips.count {
            level += 1
        }
        let mip = mips[level]
        guard mip.width > 0, mip.height > 0, mip.width <= IMAGE_MAX_SIDE, mip.height <= IMAGE_MAX_SIDE,
              mip.rgba.count == Int(mip.width) * Int(mip.height) * 4 else { return nil }
        return (level, mip)
    }
}

/// Each atlas starts an animation on the first timed paint of a pixel generation.
internal struct ImagePlayback: Sendable {
    private struct Track: Sendable {
        var generation: UInt64
        var time: Double
        weak var stream: StreamAnimationMotion?
    }
    private var starts: [UInt64: Track] = [:]

    mutating func sample(_ pixels: Pixels, at now: Double?) -> PixelsPresentation? {
        let snap = pixels.snapshot()
        guard snap.width > 0, snap.height > 0, snap.width <= IMAGE_MAX_SIDE, snap.height <= IMAGE_MAX_SIDE else {
            return nil
        }
        var index = 0
        var deadline: Double?
        var streamedMips: [ImageMipLevel]?
        if let image = snap.mips, image.isAnimated, let now, now.isFinite {
            let origin: Double
            if let prior = starts[pixels.id], prior.generation == snap.generation {
                origin = prior.time
            } else {
                origin = now
                starts[pixels.id] = Track(generation: snap.generation, time: now, stream: image.streamMotion)
            }
            if let stream = image.streamMotion {
                let sel = stream.select(at: now - origin)
                index = sel.index
                deadline = sel.nextChange.map { origin + $0 }
                streamedMips = sel.mips
            } else {
                (index, deadline) = image.framePosition(at: now, startingAt: origin)
            }
        }
        let frame = streamedMips == nil ? snap.mips.flatMap { $0.frames.indices.contains(index) ? $0.frames[index] : nil }.flatMap {
            guard $0.width > 0, $0.height > 0, $0.width <= IMAGE_MAX_SIDE, $0.height <= IMAGE_MAX_SIDE,
                  $0.rgba.count == Int($0.width) * Int($0.height) * 4 else { return nil as AnimatedImageFrame? }
            return $0
        } : nil
        let mips = streamedMips ?? snap.mips?.mips(forFrame: index)
        return PixelsPresentation(
            width: streamedMips?.first?.width ?? frame?.width ?? snap.width,
            height: streamedMips?.first?.height ?? frame?.height ?? snap.height,
            generation: snap.generation,
            frameIndex: index,
            nextDeadline: deadline,
            rgbaBuffer: snap.rgbaBuffer,
            frameBytes: frame?.rgba,
            mips: mips
        )
    }

    mutating func retain(_ ids: Set<UInt64>) {
        guard !starts.isEmpty else { return }
        for (id, track) in starts where !ids.contains(id) {
            track.stream?.trim()
            starts.removeValue(forKey: id)
        }
    }

    mutating func clearAll() {
        for (_, track) in starts {
            track.stream?.trim()
        }
        starts.removeAll()
    }
}

// MARK: - 3. Vertical-Band Shelf Allocator & ImagePage (`crates/rune-image/src/shelf.rs`)

internal struct ImageShelfAllocator: Sendable {
    private struct Band: Sendable {
        var y: UInt32
        var h: UInt32
        var free: [(UInt32, UInt32)]
        var live: UInt32
    }

    private var bands: [Band] = []
    private(set) var usedRows: UInt32 = 0

    var isEmpty: Bool { usedRows == 0 }

    var hasFreeSpace: Bool {
        usedRows < IMAGE_ATLAS_SIZE || bands.contains { $0.live == 0 || !$0.free.isEmpty }
    }

    mutating func reset() {
        bands.removeAll(keepingCapacity: true)
        usedRows = 0
    }

    mutating func allocStandalone(pageW: UInt32, pageH: UInt32, w: UInt32, h: UInt32) -> (UInt32, UInt32)? {
        guard usedRows == 0 && w == pageW && h == pageH else { return nil }
        usedRows = h
        return (0, 0)
    }

    mutating func allocShelf(w: UInt32, h: UInt32) -> (UInt32, UInt32)? {
        guard w > 0, h > 0, w <= IMAGE_ATLAS_SIZE, h <= IMAGE_ATLAS_SIZE else { return nil }
        let maxTight = max(h.saturatingMul2, h.saturatingAdd32)
        if let (bi, fi) = findActiveBand(w: w, h: h, maxH: maxTight) {
            return takeFromBand(bi: bi, fi: fi, w: w)
        }
        var bestEmpty: Int?
        for i in bands.indices where bands[i].live == 0 && bands[i].h >= h {
            if let cur = bestEmpty {
                if bands[i].h < bands[cur].h { bestEmpty = i }
            } else {
                bestEmpty = i
            }
        }
        if let bi = bestEmpty {
            let y = bands[bi].y
            let rem = bands[bi].h - h
            bands[bi].h = h
            bands[bi].live = 1
            bands[bi].free.removeAll(keepingCapacity: true)
            if w < IMAGE_ATLAS_SIZE {
                bands[bi].free.append((w, IMAGE_ATLAS_SIZE))
            }
            if rem > 0 {
                bands.insert(Band(y: y + h, h: rem, free: [(0, IMAGE_ATLAS_SIZE)], live: 0), at: bi + 1)
            }
            return (0, y)
        }
        if UInt64(usedRows) + UInt64(h) <= UInt64(IMAGE_ATLAS_SIZE) {
            let y = usedRows
            let free: [(UInt32, UInt32)] = w < IMAGE_ATLAS_SIZE ? [(w, IMAGE_ATLAS_SIZE)] : []
            bands.append(Band(y: y, h: h, free: free, live: 1))
            usedRows = y + h
            return (0, y)
        }
        if let (bi, fi) = findActiveBand(w: w, h: h, maxH: IMAGE_ATLAS_SIZE) {
            return takeFromBand(bi: bi, fi: fi, w: w)
        }
        return nil
    }

    mutating func free(isShelf: Bool, x: UInt32, y: UInt32, w: UInt32) {
        guard isShelf else {
            usedRows = 0
            return
        }
        // Binary search bands by y.
        var lo = 0, hi = bands.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if bands[mid].y < y { lo = mid + 1 } else { hi = mid }
        }
        guard lo < bands.count && bands[lo].y == y else { return }
        let idx = lo
        bands[idx].live = bands[idx].live > 0 ? (bands[idx].live - 1) : 0
        if bands[idx].live == 0 {
            bands[idx].free = [(0, IMAGE_ATLAS_SIZE)]
            if idx + 1 < bands.count && bands[idx + 1].live == 0 {
                bands[idx].h += bands[idx + 1].h
                bands.remove(at: idx + 1)
            }
            if idx > 0 && bands[idx - 1].live == 0 {
                bands[idx - 1].h += bands[idx].h
                bands.remove(at: idx)
            }
            while bands.last?.live == 0 {
                bands.removeLast()
            }
            usedRows = bands.last.map { $0.y + $0.h } ?? 0
            return
        }
        let spanLo = x, spanHi = x + w
        var pos = 0
        while pos < bands[idx].free.count && bands[idx].free[pos].0 < spanLo { pos += 1 }
        let mergePrev = pos > 0 && bands[idx].free[pos - 1].1 == spanLo
        let mergeNext = pos < bands[idx].free.count && bands[idx].free[pos].0 == spanHi
        switch (mergePrev, mergeNext) {
        case (true, true):
            bands[idx].free[pos - 1].1 = bands[idx].free[pos].1
            bands[idx].free.remove(at: pos)
        case (true, false):
            bands[idx].free[pos - 1].1 = spanHi
        case (false, true):
            bands[idx].free[pos].0 = spanLo
        case (false, false):
            bands[idx].free.insert((spanLo, spanHi), at: pos)
        }
    }

    private func findActiveBand(w: UInt32, h: UInt32, maxH: UInt32) -> (Int, Int)? {
        var best: (bi: Int, fi: Int, waste: UInt32)?
        for bi in bands.indices {
            let b = bands[bi]
            guard b.live > 0 && b.h >= h && b.h <= maxH else { continue }
            guard let fi = b.free.firstIndex(where: { $0.1 - $0.0 >= w }) else { continue }
            let waste = b.h - h
            if best == nil || waste < best!.waste {
                best = (bi, fi, waste)
            }
        }
        return best.map { ($0.bi, $0.fi) }
    }

    private mutating func takeFromBand(bi: Int, fi: Int, w: UInt32) -> (UInt32, UInt32) {
        let (x0, x1) = bands[bi].free[fi]
        if x0 + w == x1 {
            bands[bi].free.remove(at: fi)
        } else {
            bands[bi].free[fi].0 = x0 + w
        }
        bands[bi].live += 1
        return (x0, bands[bi].y)
    }
}

/// Dirty rectangle queued for direct GPU upload when `Backing == .gpu` (`shelf::PendingWrite`).
internal struct PendingPageWrite: Sendable {
    let x: UInt32
    let y: UInt32
    let w: UInt32
    let h: UInt32
    let bytes: [UInt8]
}

/// One shelf-packed or standalone RGBA8 atlas page (`rune::image::pixels::ImagePage`).
public struct ImagePage: Sendable {
    public var width: UInt32
    public var height: UInt32
    /// Optional CPU-side RGBA8 shadow buffer (empty in `.gpu` backing mode once uploaded).
    public var data: [UInt8]
    public var dirty: Range<UInt32>?
    internal var shelves = ImageShelfAllocator()
    internal var active: Bool = true
    internal var fullUpload: Bool = true
    internal var pending: [PendingPageWrite] = []
    internal var shown: Bool = false
    internal var touched: Bool = false
    internal var liveSlots: Int = 0

    public init(width: UInt32, height: UInt32, retainCpu: Bool = true) {
        let (w, h) = Self.initialSize(w: width, h: height)
        self.width = w
        self.height = h
        self.data = retainCpu ? [UInt8](repeating: 0, count: Int(w) * Int(h) * 4) : []
        self.dirty = nil
        self.active = true
        self.fullUpload = true
    }

    internal static func initialSize(w: UInt32, h: UInt32) -> (UInt32, UInt32) {
        if w > IMAGE_ATLAS_SIZE || h > IMAGE_ATLAS_SIZE {
            return (w, h)
        }
        return (IMAGE_ATLAS_SIZE, shelfHeight(for: h))
    }

    internal static func initialBytes(w: UInt32, h: UInt32) -> Int {
        let (pw, ph) = initialSize(w: w, h: h)
        return Int(pw) * Int(ph) * 4
    }

    private static func shelfHeight(for required: UInt32) -> UInt32 {
        var rows: UInt32 = IMAGE_PAGE_START_ROWS
        while rows < required && rows < IMAGE_ATLAS_SIZE { rows *= 2 }
        return min(rows, IMAGE_ATLAS_SIZE)
    }

    /// Whether this page currently owns a live allocation (true even when `data` is released in `.gpu` mode).
    public var isActive: Bool { active }

    /// Logical RGBA8 footprint of this page's texture in bytes, or 0 when inactive.
    public var pixelBytes: Int { active ? Int(width) * Int(height) * 4 : 0 }

    /// CPU heap bytes currently retained in `self.data`.
    public var cpuBytes: Int { data.count }

    internal var isShelf: Bool { active && width == IMAGE_ATLAS_SIZE && height <= IMAGE_ATLAS_SIZE }

    internal var hasFreeSpace: Bool { !active || !shown || (isShelf && shelves.hasFreeSpace) }

    internal mutating func dropCpuData() {
        data = []
    }

    internal mutating func queuePending(_ write: PendingPageWrite) {
        if let idx = pending.firstIndex(where: { $0.x == write.x && $0.y == write.y && $0.w == write.w && $0.h == write.h }) {
            pending[idx] = write
        } else {
            pending.append(write)
        }
    }

    internal mutating func freeRect(x: UInt32, y: UInt32, w: UInt32) {
        guard active else { return }
        shelves.free(isShelf: isShelf, x: x, y: y, w: w)
        pending.removeAll { $0.x == x && $0.y == y && $0.w == w }
    }

    internal mutating func empty() {
        shelves.reset()
        active = false
        dirty = nil
        fullUpload = false
        pending.removeAll(keepingCapacity: false)
        data = []
    }

    internal mutating func shrinkToFitRows() {
        guard active && isShelf else { return }
        let targetH = Self.shelfHeight(for: shelves.usedRows)
        if targetH < height {
            height = targetH
            if !data.isEmpty {
                let keepBytes = Int(width) * Int(height) * 4
                data = Array(data.prefix(keepBytes))
            }
            fullUpload = true
            dirty = 0..<height
        }
    }

    mutating func allocate(width w: UInt32, height h: UInt32) -> (UInt32, UInt32)? {
        guard active else { return nil }
        if !isShelf {
            return shelves.allocStandalone(pageW: width, pageH: height, w: w, h: h)
        }
        guard let at = shelves.allocShelf(w: w, h: h) else { return nil }
        if shelves.usedRows > height {
            height = Self.shelfHeight(for: shelves.usedRows)
            if !data.isEmpty {
                let targetCount = Int(width) * Int(height) * 4
                if data.count < targetCount {
                    data.append(contentsOf: repeatElement(0, count: targetCount - data.count))
                }
            }
            fullUpload = true
            dirty = 0..<height
        }
        return at
    }

    mutating func write(_ source: some ContiguousBytes, x: UInt32, y: UInt32, w: UInt32, h: UInt32) {
        if !data.isEmpty {
            let rowBytes = Int(w) * 4
            let pageStride = Int(width) * 4
            let offset = Int(y) * pageStride + Int(x) * 4
            source.withUnsafeBytes { src in
                data.withUnsafeMutableBytes { dst in
                    guard let src = src.baseAddress, let dst = dst.baseAddress else { return }
                    for row in 0..<Int(h) {
                        (dst + offset + row * pageStride).copyMemory(from: src + row * rowBytes, byteCount: rowBytes)
                    }
                }
            }
        } else {
            let copyBytes = source.withUnsafeBytes { Array($0.bindMemory(to: UInt8.self)) }
            queuePending(PendingPageWrite(x: x, y: y, w: w, h: h, bytes: copyBytes))
        }
        let end = y + h
        dirty = dirty.map { min($0.lowerBound, y)..<max($0.upperBound, end) } ?? y..<end
    }
}

/// Placement result inside `ImageAtlas` (`rune::image::pixels::Placed`).
public struct PlacedImage: Equatable, Sendable {
    public var rect: SIMD4<UInt32>
    public var page: Int
    public var premultiplied: Bool

    public init(rect: SIMD4<UInt32>, page: Int, premultiplied: Bool) {
        self.rect = rect
        self.page = page
        self.premultiplied = premultiplied
    }
}

/// Multi-page shelf-packed GPU upload atlas for `Pixels` and decoded mipmaps (`rune::image::pixels::ImageAtlas`).
public struct ImageAtlas: Sendable {
    /// Whether `ImageAtlas` retains a full-page CPU shadow copy (`ImagePage.data`) beside GPU textures (`pixels::Backing`, `#2688`).
    public enum Backing: Sendable, Equatable {
        case cpu
        case gpu
    }

    private struct SlotKey: Hashable, Sendable {
        var pixelsID: UInt64
        var level: Int
    }

    private struct Slot: Sendable {
        var page: Int
        var x: UInt32
        var y: UInt32
        var w: UInt32
        var h: UInt32
        var generation: UInt64
        var frameIndex: Int
        weak var livePixels: Pixels?
        var shown: Bool = false
        var touched: Bool = false
        var lastFrame: UInt64 = 0
        var relocate: Bool = false

        var area: UInt64 { UInt64(w) * UInt64(h) }
    }

    public var pages: [ImagePage] = []
    private var slots: [SlotKey: Slot] = [:]
    private var playback = ImagePlayback()
    private var frameCounter: UInt64 = 0
    private var deferredThisFrame: [(page: Int, x: UInt32, y: UInt32, w: UInt32)] = []
    private var deferredPrevFrame: [(page: Int, x: UInt32, y: UInt32, w: UInt32)] = []
    public private(set) var backing: Backing = .cpu
    public private(set) var copies: UInt64 = 0

    public init() {}

    /// Places `pixels` for `drawnSize` (device pixels), copying bytes on first use or generation change.
    public mutating func place(_ pixels: Pixels, drawnSize: SIMD2<Float>, at now: Double? = nil) -> PlacedImage? {
        placeAtFiltered(pixels, drawnSize: drawnSize, at: now, filter: .linear)?.placed
    }

    /// Places `pixels` with explicit `ImageFilter` (`.nearest` picks mip 0 clamped to `ImageAtlasLimits.maxSide()`),
    /// returning both placement and next animation deadline (`ImageAtlas::place_at_filtered`, `#2054`).
    public mutating func placeAtFiltered(
        _ pixels: Pixels,
        drawnSize: SIMD2<Float>,
        at now: Double? = nil,
        filter: ImageFilter = .linear
    ) -> (placed: PlacedImage, nextDeadline: Double?)? {
        // Snapshot & sample outside long lock holds (#1832).
        guard let snap = playback.sample(pixels, at: now) else { return nil }
        let selected = snap.selectedMip(for: drawnSize, filter: filter)
        let mip = selected?.mip
        let w = mip?.width ?? snap.width
        let h = mip?.height ?? snap.height
        let sideCap = ImageAtlasLimits.maxSide()
        guard w <= sideCap && h <= sideCap else { return nil }
        let rawCount = mip?.rgba.count ?? snap.frameBytes?.count ?? snap.rgbaBuffer?.bytes.count ?? 0
        guard rawCount >= Int(w) * Int(h) * 4 else { return nil }

        let key = SlotKey(pixelsID: pixels.id, level: selected?.level ?? 0)
        if let existing = slots[key], existing.w != w || existing.h != h {
            removeSlot(key: key)
            if existing.touched {
                deferredThisFrame.append((existing.page, existing.x, existing.y, existing.w))
            } else {
                pages[existing.page].freeRect(x: existing.x, y: existing.y, w: existing.w)
            }
        } else if let existing = slots[key], existing.relocate && !existing.touched {
            if let (newPage, nx, ny) = tryAllocateWithin(width: w, height: h, maxPages: IMAGE_ATLAS_MAX_PAGES, reclaimStale: true) {
                removeSlot(key: key)
                pages[existing.page].freeRect(x: existing.x, y: existing.y, w: existing.w)
                insertSlot(key: key, slot: Slot(
                    page: newPage, x: nx, y: ny, w: w, h: h, generation: 0, frameIndex: -1,
                    livePixels: pixels, shown: false, touched: false, lastFrame: frameCounter, relocate: false
                ))
            } else {
                slots[key]?.relocate = false
            }
        }

        if slots[key] == nil {
            let (pageIdx, sx, sy) = allocate(width: w, height: h)
            insertSlot(key: key, slot: Slot(
                page: pageIdx, x: sx, y: sy, w: w, h: h, generation: 0, frameIndex: -1,
                livePixels: pixels, shown: false, touched: false, lastFrame: frameCounter, relocate: false
            ))
        }
        guard var slot = slots[key] else { return nil }
        slot.touched = true
        slot.lastFrame = frameCounter
        slot.livePixels = pixels
        pages[slot.page].touched = true

        if slot.generation != snap.generation || slot.frameIndex != snap.frameIndex {
            slot.generation = snap.generation
            slot.frameIndex = snap.frameIndex
            copies &+= 1
            if let mip {
                pages[slot.page].write(mip.rgba, x: slot.x, y: slot.y, w: w, h: h)
            } else if let frame = snap.frameBytes {
                pages[slot.page].write(frame, x: slot.x, y: slot.y, w: w, h: h)
            } else if let buf = snap.rgbaBuffer {
                pages[slot.page].write(buf.bytes, x: slot.x, y: slot.y, w: w, h: h)
            }
        }
        slots[key] = slot
        return (
            PlacedImage(rect: SIMD4<UInt32>(slot.x, slot.y, w, h), page: slot.page, premultiplied: mip != nil),
            snap.nextDeadline
        )
    }

    /// Whether the atlas currently holds a slot for `pixels` at mip `level`.
    public func hasSlot(_ pixels: Pixels, level: Int = 0) -> Bool {
        slots[SlotKey(pixelsID: pixels.id, level: level)] != nil
    }

    public var slotCount: Int { slots.count }

    /// Reclaims dropped images everywhere, images on untouched pages above page 0, and oldest
    /// unshown slots past `IMAGE_ATLAS_MAX_SLOTS` / `IMAGE_ATLAS_MAX_BYTES` / `IMAGE_ATLAS_MAX_PAGES`
    /// (`#2115`, `#2124`, `#2191`, `#28bdf95b2`).
    public mutating func endFrame() {
        frameCounter &+= 1
        if !deferredPrevFrame.isEmpty {
            for item in deferredPrevFrame {
                if pages.indices.contains(item.page) {
                    pages[item.page].freeRect(x: item.x, y: item.y, w: item.w)
                }
            }
            deferredPrevFrame.removeAll(keepingCapacity: true)
        }
        let firstKept = pages.first?.isShelf == true
        var toRemove: [SlotKey] = []
        for (key, slot) in slots {
            let keep = slot.touched || (slot.livePixels != nil && (pages[slot.page].touched || (slot.page == 0 && firstKept)))
            if !keep { toRemove.append(key) }
        }
        for key in toRemove {
            if let slot = removeSlot(key: key) {
                pages[slot.page].freeRect(x: slot.x, y: slot.y, w: slot.w)
            }
        }
        enforceBounds()
        retainPlaybackStarts()
        for key in Array(slots.keys) {
            if var s = slots[key] {
                s.shown = s.touched
                s.touched = false
                slots[key] = s
            }
        }
        let hasDeferred = !deferredThisFrame.isEmpty
        var lastLivePage = -1
        for i in pages.indices {
            pages[i].shown = pages[i].touched
            pages[i].touched = false
            let held = hasDeferred && deferredThisFrame.contains(where: { $0.page == i })
            if pages[i].liveSlots == 0 && !held {
                pages[i].empty()
            } else {
                lastLivePage = i
            }
        }
        let keepCount = lastLivePage + 1
        if keepCount < pages.count {
            pages.removeLast(pages.count - keepCount)
        }
        if pages.count > IMAGE_ATLAS_MAX_PAGES
            && pages.prefix(IMAGE_ATLAS_MAX_PAGES).contains(where: \.hasFreeSpace) {
            for key in Array(slots.keys) {
                if let s = slots[key], s.page >= IMAGE_ATLAS_MAX_PAGES {
                    slots[key]?.relocate = true
                }
            }
        }
        swap(&deferredPrevFrame, &deferredThisFrame)
    }

    /// At rest, forgets unseen images (including page 0), shrinks shelf pages to their remaining rows,
    /// and empties pages left with zero slots.
    public mutating func rest() {
        for item in deferredPrevFrame {
            if pages.indices.contains(item.page) { pages[item.page].freeRect(x: item.x, y: item.y, w: item.w) }
        }
        for item in deferredThisFrame {
            if pages.indices.contains(item.page) { pages[item.page].freeRect(x: item.x, y: item.y, w: item.w) }
        }
        deferredPrevFrame.removeAll(keepingCapacity: false)
        deferredThisFrame.removeAll(keepingCapacity: false)

        var toRemove: [SlotKey] = []
        for (key, slot) in slots {
            if !(slot.shown && slot.livePixels != nil) {
                toRemove.append(key)
            }
        }
        for key in toRemove {
            if let slot = removeSlot(key: key) {
                pages[slot.page].freeRect(x: slot.x, y: slot.y, w: slot.w)
            }
        }
        retainPlaybackStarts()
        var lastLivePage = -1
        for i in pages.indices {
            if pages[i].liveSlots == 0 {
                pages[i].empty()
            } else {
                pages[i].shrinkToFitRows()
                lastLivePage = i
            }
        }
        let keepCount = lastLivePage + 1
        if keepCount < pages.count {
            pages.removeLast(pages.count - keepCount)
        }
    }

    /// Drops every page, slot, and animation start, freeing all CPU buffers (`ImageAtlas::clear`).
    @discardableResult
    public mutating func clear() -> Bool {
        let had = !pages.isEmpty || !slots.isEmpty
        playback.clearAll()
        pages.removeAll()
        slots.removeAll()
        deferredThisFrame.removeAll()
        deferredPrevFrame.removeAll()
        return had
    }

    /// Switches how the atlas stages pixel data (`.gpu` releases all `ImagePage.data` shadow buffers, `#2688`).
    public mutating func setBacking(_ newBacking: Backing) {
        backing = newBacking
        switch newBacking {
        case .gpu:
            for i in pages.indices where !pages[i].data.isEmpty {
                if pages[i].dirty != nil { pages[i].fullUpload = true }
                pages[i].dropCpuData()
            }
        case .cpu:
            for i in pages.indices where pages[i].isActive && pages[i].data.isEmpty {
                pages[i].data = readPageRGBA(at: i)
            }
        }
    }

    /// Releases all retained `ImagePage.data` CPU shadow buffers and switches to `.gpu` backing (`#2688`).
    public mutating func releaseCpuPages() {
        setBacking(.gpu)
    }

    /// Total CPU heap bytes currently retained in `ImagePage.data` across all pages.
    public func cpuBytes() -> Int {
        pages.reduce(0) { $0 + $1.cpuBytes }
    }

    /// Total logical texture RGBA8 bytes across all active pages.
    public func totalPixelBytes() -> Int {
        pages.reduce(0) { $0 + $1.pixelBytes }
    }

    /// Clears pending upload state on an inactive or oversized page.
    public mutating func clearPageUploads(at index: Int) {
        guard pages.indices.contains(index) else { return }
        pages[index].dirty = nil
        pages[index].fullUpload = false
        pages[index].pending.removeAll(keepingCapacity: true)
    }

    /// Drains upload rectangles for active page `index` directly to GPU without requiring a retained CPU shadow buffer.
    public mutating func drainPageUploads(
        at index: Int,
        forceFull: Bool = false,
        upload: (_ x: UInt32, _ y: UInt32, _ width: UInt32, _ height: UInt32, _ rgba: [UInt8]) -> Void
    ) {
        guard pages.indices.contains(index) else { return }
        if !pages[index].isActive {
            clearPageUploads(at: index)
            return
        }
        let pageW = pages[index].width
        let pageH = pages[index].height
        if !pages[index].data.isEmpty {
            let rows: Range<UInt32>?
            if forceFull || pages[index].fullUpload {
                pages[index].dirty = nil
                rows = 0..<pageH
            } else {
                rows = pages[index].dirty
                pages[index].dirty = nil
            }
            pages[index].fullUpload = false
            pages[index].pending.removeAll(keepingCapacity: true)
            if let rows {
                let rowBytes = Int(pageW) * 4
                let maxY = UInt32(pages[index].data.count / max(1, rowBytes))
                let y0 = rows.lowerBound
                let y1 = min(min(rows.upperBound, pageH), maxY)
                if y1 > y0 {
                    let slice = Array(pages[index].data[(Int(y0) * rowBytes)..<(Int(y1) * rowBytes)])
                    upload(0, y0, pageW, y1 - y0, slice)
                }
            }
            return
        }

        let needFull = forceFull || pages[index].fullUpload || (pages[index].dirty != nil && pages[index].pending.isEmpty)
        let pending = pages[index].pending
        pages[index].pending.removeAll(keepingCapacity: true)
        pages[index].fullUpload = false
        pages[index].dirty = nil

        if needFull {
            for key in Array(slots.keys) {
                guard var slot = slots[key],
                      slot.page == index,
                      slot.x + slot.w <= pageW,
                      slot.y + slot.h <= pageH else { continue }
                if pending.contains(where: { $0.x == slot.x && $0.y == slot.y && $0.w == slot.w && $0.h == slot.h }) {
                    continue
                }
                if let (bytes, updatedFrame) = readLiveSlot(slot: slot, level: key.level, notifyFallback: true) {
                    upload(slot.x, slot.y, slot.w, slot.h, bytes)
                    if let updatedFrame {
                        slot.frameIndex = updatedFrame
                        slots[key] = slot
                    }
                }
            }
        }
        for p in pending {
            if p.x + p.w <= pageW && p.y + p.h <= pageH && p.bytes.count == Int(p.w) * Int(p.h) * 4 {
                upload(p.x, p.y, p.w, p.h, p.bytes)
            }
        }
    }

    /// Reconstructs a full tightly packed RGBA8 buffer for active page `index` from live slots & pending writes.
    public func readPageRGBA(at index: Int) -> [UInt8] {
        guard pages.indices.contains(index), pages[index].isActive else { return [] }
        if !pages[index].data.isEmpty { return pages[index].data }
        let page = pages[index]
        var out = [UInt8](repeating: 0, count: page.pixelBytes)
        let strideBytes = Int(page.width) * 4
        func blit(x: UInt32, y: UInt32, w: UInt32, h: UInt32, bytes: [UInt8]) {
            let rowBytes = Int(w) * 4
            guard bytes.count >= rowBytes * Int(h) else { return }
            out.withUnsafeMutableBytes { dstRaw in
                bytes.withUnsafeBytes { srcRaw in
                    guard let dst = dstRaw.baseAddress, let src = srcRaw.baseAddress else { return }
                    for line in 0..<Int(h) {
                        let dOff = (Int(y) + line) * strideBytes + Int(x) * 4
                        let sOff = line * rowBytes
                        (dst + dOff).copyMemory(from: src + sOff, byteCount: rowBytes)
                    }
                }
            }
        }
        for (key, slot) in slots where slot.page == index && slot.x + slot.w <= page.width && slot.y + slot.h <= page.height {
            if page.pending.contains(where: { $0.x == slot.x && $0.y == slot.y && $0.w == slot.w && $0.h == slot.h }) {
                continue
            }
            if let (bytes, _) = readLiveSlot(slot: slot, level: key.level, notifyFallback: false) {
                blit(x: slot.x, y: slot.y, w: slot.w, h: slot.h, bytes: bytes)
            }
        }
        for p in page.pending where p.x + p.w <= page.width && p.y + p.h <= page.height {
            blit(x: p.x, y: p.y, w: p.w, h: p.h, bytes: p.bytes)
        }
        return out
    }

    private func readLiveSlot(slot: Slot, level: Int, notifyFallback: Bool) -> (bytes: [UInt8], updatedFrame: Int?)? {
        guard let pixels = slot.livePixels else { return nil }
        let snap = pixels.snapshot()
        let need = Int(slot.w) * Int(slot.h) * 4
        if let decoded = snap.mips {
            if let stream = decoded.streamMotion {
                if slot.frameIndex == 0 {
                    if let mip = decoded.mips[safe: level], mip.width == slot.w, mip.height == slot.h, mip.rgba.count == need {
                        return (Array(mip.rgba), nil)
                    }
                    return nil
                }
                switch stream.snapshotOrFallback(frame: slot.frameIndex) {
                case .exact(let mips):
                    if let mip = mips[safe: level], mip.width == slot.w, mip.height == slot.h, mip.rgba.count == need {
                        return (Array(mip.rgba), nil)
                    }
                case .fallback(let actualFrame, let mips):
                    let srcMips = mips ?? decoded.mips
                    if let mip = srcMips[safe: level], mip.width == slot.w, mip.height == slot.h, mip.rgba.count == need {
                        if notifyFallback { stream.notify() }
                        return (Array(mip.rgba), actualFrame)
                    }
                }
                return nil
            } else {
                let mips = decoded.mips(forFrame: slot.frameIndex)
                if let mip = mips[safe: level], mip.width == slot.w, mip.height == slot.h, mip.rgba.count == need {
                    return (Array(mip.rgba), nil)
                }
                return nil
            }
        } else if let buf = snap.rgbaBuffer, snap.width == slot.w, snap.height == slot.h, buf.bytes.count == need {
            return (buf.bytes, nil)
        }
        return nil
    }

    public mutating func invalidate() {
        for i in pages.indices where pages[i].isActive {
            pages[i].fullUpload = true
            pages[i].dirty = 0..<pages[i].height
        }
    }

    private mutating func insertSlot(key: SlotKey, slot: Slot) {
        pages[slot.page].liveSlots += 1
        if let old = slots.updateValue(slot, forKey: key) {
            pages[old.page].liveSlots -= 1
        }
    }

    @discardableResult
    private mutating func removeSlot(key: SlotKey) -> Slot? {
        guard let old = slots.removeValue(forKey: key) else { return nil }
        pages[old.page].liveSlots -= 1
        return old
    }

    private mutating func dropPageSlots(_ pageIdx: Int) {
        guard pages[pageIdx].liveSlots > 0 else { return }
        let keys = slots.filter { $0.value.page == pageIdx }.map(\.key)
        for k in keys { removeSlot(key: k) }
    }

    private mutating func retainPlaybackStarts() {
        let liveIDs = Set(slots.keys.map(\.pixelsID))
        playback.retain(liveIDs)
    }

    private func pagePinned(_ page: Int) -> Bool {
        deferredThisFrame.contains { $0.page == page }
    }

    private func activePageCount() -> Int {
        pages.reduce(0) { $0 + ($1.isActive ? 1 : 0) }
    }

    private mutating func enforceBounds() {
        var bytes = totalPixelBytes()
        var active = activePageCount()
        func over() -> Bool {
            slots.count > IMAGE_ATLAS_MAX_SLOTS || bytes > IMAGE_ATLAS_MAX_BYTES || active > IMAGE_ATLAS_MAX_PAGES
        }
        guard over() else { return }
        let evictable = slots
            .filter { !$0.value.touched }
            .sorted { $0.value.lastFrame < $1.value.lastFrame }
            .map(\.key)
        for key in evictable {
            guard over() else { break }
            if let s = removeSlot(key: key) {
                pages[s.page].freeRect(x: s.x, y: s.y, w: s.w)
                if !pagePinned(s.page) && pages[s.page].liveSlots == 0 {
                    bytes -= pages[s.page].pixelBytes
                    active -= pages[s.page].isActive ? 1 : 0
                    pages[s.page].empty()
                }
            }
        }
        if totalPixelBytes() > IMAGE_ATLAS_MAX_BYTES {
            for i in pages.indices { pages[i].shrinkToFitRows() }
        }
    }

    private mutating func tryAllocateWithin(width w: UInt32, height h: UInt32, maxPages: Int, reclaimStale: Bool) -> (Int, UInt32, UInt32)? {
        let retainCpu = (backing == .cpu)
        let limit = min(maxPages, pages.count)
        for i in 0..<limit {
            if !pages[i].isActive {
                pages[i] = ImagePage(width: w, height: h, retainCpu: retainCpu)
            }
            if let (x, y) = pages[i].allocate(width: w, height: h) {
                return (i, x, y)
            }
        }
        let isShelfReq = w <= IMAGE_ATLAS_SIZE && h <= IMAGE_ATLAS_SIZE
        if isShelfReq {
            for i in 0..<limit where !pages[i].shown && !pages[i].touched && pages[i].isShelf && !pages[i].shelves.isEmpty && !pagePinned(i) {
                dropPageSlots(i)
                pages[i].shelves.reset()
                pages[i].pending.removeAll(keepingCapacity: true)
                if let (x, y) = pages[i].allocate(width: w, height: h) {
                    return (i, x, y)
                }
            }
        }
        guard reclaimStale else { return nil }
        for i in 0..<limit where !pages[i].shown && !pages[i].touched && !pagePinned(i) {
            dropPageSlots(i)
            pages[i] = ImagePage(width: w, height: h, retainCpu: retainCpu)
            if let (x, y) = pages[i].allocate(width: w, height: h) {
                return (i, x, y)
            }
        }
        guard isShelfReq else { return nil }
        var pinned = [UInt64](repeating: 0, count: limit)
        var hasStale = false
        for s in slots.values where s.page < limit {
            if s.touched || s.shown {
                pinned[s.page] += s.area
            } else if pages[s.page].isShelf {
                hasStale = true
            }
        }
        guard hasStale else { return nil }
        let needArea = UInt64(w) * UInt64(h)
        let maxArea = UInt64(IMAGE_ATLAS_SIZE) * UInt64(IMAGE_ATLAS_SIZE)
        let evictable = slots
            .filter { _, s in
                s.page < limit && !s.touched && !s.shown && pages[s.page].isShelf
                    && pinned[s.page] + needArea <= maxArea
            }
            .sorted { a, b in
                let aAlive = a.value.livePixels != nil
                let bAlive = b.value.livePixels != nil
                if aAlive != bAlive { return !aAlive }
                return a.value.lastFrame < b.value.lastFrame
            }
            .map(\.key)
        for key in evictable {
            if let s = removeSlot(key: key) {
                pages[s.page].freeRect(x: s.x, y: s.y, w: s.w)
                if let (x, y) = pages[s.page].allocate(width: w, height: h) {
                    return (s.page, x, y)
                }
            }
        }
        return nil
    }

    private mutating func allocate(width w: UInt32, height h: UInt32) -> (Int, UInt32, UInt32) {
        let needBytes = ImagePage.initialBytes(w: w, h: h)
        let reclaim = pages.count >= IMAGE_ATLAS_MAX_PAGES || totalPixelBytes() + needBytes > IMAGE_ATLAS_MAX_BYTES
        if let placed = tryAllocateWithin(width: w, height: h, maxPages: pages.count, reclaimStale: reclaim) {
            return placed
        }
        var page = ImagePage(width: w, height: h, retainCpu: backing == .cpu)
        let (x, y) = page.allocate(width: w, height: h) ?? (0, 0)
        pages.append(page)
        return (pages.count - 1, x, y)
    }
}

private extension UInt32 {
    var saturatingMul2: UInt32 {
        let (v, ov) = multipliedReportingOverflow(by: 2)
        return ov ? UInt32.max : v
    }
    var saturatingAdd32: UInt32 {
        let (v, ov) = addingReportingOverflow(32)
        return ov ? UInt32.max : v
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
