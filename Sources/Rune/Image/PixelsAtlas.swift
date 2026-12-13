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
        let needed = (sizePt * scale).rounded(.up)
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
        if let blocks { return blocks.decodeStraight(0, gamut: gamut, convertToSRGB: true) }
        guard let mip = primaryMips.first else { return nil }
        let straight = gamut.straightSRGB(Array(mip.rgba), premultiplied: true)
        let full = (mip.width, mip.height)
        guard let intrinsic = intrinsicSize else {
            return (full.0, full.1, straight)
        }
        func side(_ v: Float) -> UInt32 {
            v.isFinite && v < Float(UInt32.max) ? UInt32(max(1.0, v.rounded())) : UInt32.max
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
        if blocks != nil {
            guard let (w, h, bytes) = toRGBA() else { return nil }
            return body(.straight(width: w, height: h, bytes: bytes))
        }
        guard let mip = primaryMips.first else { return nil }
        let full = (mip.width, mip.height)
        if let intrinsic = intrinsicSize {
            func side(_ v: Float) -> UInt32 {
                v.isFinite && v < Float(UInt32.max) ? UInt32(max(1.0, v.rounded())) : UInt32.max
            }
            let nw = side(intrinsic.width), nh = side(intrinsic.height)
            if nw <= full.0 && nh <= full.1 && (nw != full.0 || nh != full.1) {
                let straight = gamut.straightSRGB(Array(mip.rgba), premultiplied: true)
                if let (w, h, down) = try? LinearMipGenerator.downsampleRGBATo(width: full.0, height: full.1, bytes: straight, targetWidth: nw, targetHeight: nh) {
                    return body(.straight(width: w, height: h, bytes: down))
                }
            }
        }
        if gamut != .srgb {
            return body(.straight(width: full.0, height: full.1,
                                  bytes: gamut.straightSRGB(Array(mip.rgba), premultiplied: true)))
        }
        return body(.premulMip0(width: full.0, height: full.1, bytes: Array(mip.rgba)))
    }
}

// MARK: - 2. Streaming Pixel Buffer (`rune::image::pixels::Pixels`)

/// Shared reference-counted RGBA storage so `Pixels.replace` can recycle unshared buffers
/// without allocating a new wrapper (`#1844`, `#1907`) and `ImageAtlas` copies outside the lock (`#1832`).
private final class SharedRGBABuffer: @unchecked Sendable {
    var bytes: [UInt8]
    /// Changes since the immediately preceding generation. Older atlas slots need a full upload.
    var history = ImageDirtyHistory()
    var gamut: ColorGamut = .srgb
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
    guard let w = Int(exactly: width), let h = Int(exactly: height) else { return nil }
    let (n, o1) = w.multipliedReportingOverflow(by: h)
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
    // Capture the coordinator here. Final release may run on an arbitrary
    // worker, including outside the task which registered this image.
    private let imageBudgetOwner = ImageResidency.coordinator

    deinit { imageBudgetOwner.sourceDropped(id) }

    // Controlled views own a distinct atlas key and subscription set. Only the original
    // owns the buffer and pending cache entry. The weak reverse links avoid a cycle.
    private struct WeakView {
        weak var pixels: Pixels?
    }
    private let original: Pixels?
    private var derived: [WeakView] = []
    internal let animationControl: AnimationControl?

    public let id: UInt64
    private let lock = NSLock()
    private var widthValue: UInt32 = 0
    private var heightValue: UInt32 = 0
    private var rgbaBuffer: SharedRGBABuffer?
    private var decodedMips: DecodedImage?
    private var gpuOnly: GpuOnlyImage?
    private var generationValue: UInt64 = 0
    private var ticketValue: UInt64 = 0
    private var wakers: [WeakWaker] = []
    private var subscriptions: [LiveSubscription] = []
    internal var cacheRetainOwner: AnyObject?
    internal var imageState: CachedImageState? { original?.imageState ?? cacheRetainOwner as? CachedImageState }
    public private(set) var sourceURLString: String?
    public private(set) var sourceSetString: String?

    private struct WeakWaker {
        weak var ref: Waker?
    }

    public init() {
        self.id = Self.idGenerator.take()
        self.original = nil
        self.animationControl = nil
    }

    private init(original: Pixels, control: AnimationControl) {
        self.id = Self.idGenerator.take()
        self.original = original
        self.animationControl = control
        original.lock.withLock {
            sourceURLString = original.sourceURLString
            sourceSetString = original.sourceSetString
            original.derived.removeAll { $0.pixels == nil }
            original.derived.append(.init(pixels: self))
        }
        control.attach(original, view: self)
    }

    /// Draw this image with an independent play head while sharing decoded pixels.
    public func withAnimationControl(_ control: AnimationControl) -> Pixels {
        Pixels(original: original ?? self, control: control)
    }

    internal var animationSnapshot: DecodedImage? { snapshot().mips }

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
        setSharedGamut(width: width, height: height, shared, gamut: .srgb)
    }

    /// Publish immutable RGBA bytes tagged with their native primaries.
    public func setSharedGamut(width: UInt32, height: UInt32, _ shared: SharedPixelBytes, gamut: ColorGamut) {
        if let original { return original.setSharedGamut(width: width, height: height, shared, gamut: gamut) }
        guard pixelsRGBAByteLen(width, height) == shared.count else { return }
        guard width <= IMAGE_MAX_SIDE, height <= IMAGE_MAX_SIDE else { return }
        let fresh = shared.isEmpty ? nil : SharedRGBABuffer(shared: shared)
        fresh?.gamut = gamut
        var replaced: SharedRGBABuffer?
        let (toWake, wakesToNotify) = lock.withLock { () -> ([Waker], [LiveWake]) in
            ticketValue &+= 1
            widthValue = width
            heightValue = height
            replaced = rgbaBuffer
            rgbaBuffer = fresh
            decodedMips = nil
            gpuOnly = nil
            generationValue &+= 1
            rgbaBuffer?.history.reset(generationValue)
            return (collectWakersLocked(), collectLiveWakesLocked())
        }
        withExtendedLifetime(replaced) {}
        notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
    }

    /// The caller-owned shared bytes currently displayed, if the frame came from `fromShared` /
    /// `setShared` (zero-copy identity check for tests and producers).
    public var sharedBytes: SharedPixelBytes? {
        if let original { return original.sharedBytes }
        return lock.withLock { rgbaBuffer?.shared }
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

    /// The byte-oriented read APIs keep these primaries. Clipboard readback converts to sRGB.
    public var gamut: ColorGamut {
        if let original { return original.gamut }
        return lock.withLock { rgbaBuffer?.gamut ?? decodedMips?.gamut ?? gpuOnly?.meta.gamut ?? .srgb }
    }

    public func setGamut(width: UInt32, height: UInt32, rgba: [UInt8], gamut: ColorGamut) {
        replaceGamut(width: width, height: height, rgba: rgba, gamut: gamut)
    }

    /// Replaces the image like `set` and returns the buffer the previous frame held so streaming
    /// producers can refill and reuse it without per-frame heap allocations (`Pixels::replace`, `#1907`, `#1844`).
    ///
    /// Passing `width == 0` or `height == 0` with empty `rgba` clears the handle to empty.
    /// Oversized dimensions (`> IMAGE_MAX_SIDE`) or undersized payloads are ignored without modifying state.
    @discardableResult
    public func replace(width: UInt32, height: UInt32, rgba: [UInt8]) -> [UInt8] {
        replaceGamut(width: width, height: height, rgba: rgba, gamut: .srgb)
    }

    @discardableResult
    public func replaceGamut(width: UInt32, height: UInt32, rgba: [UInt8], gamut: ColorGamut) -> [UInt8] {
        if let original { return original.replaceGamut(width: width, height: height, rgba: rgba, gamut: gamut) }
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
                gpuOnly = nil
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
                existing.gamut = gamut
                existing.history.reset(generationValue &+ 1)
                widthValue = width
                heightValue = height
                decodedMips = nil
                gpuOnly = nil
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
        fresh.gamut = gamut
        var replacedBuf: SharedRGBABuffer?
        let (toWake, wakesToNotify) = lock.withLock { () -> ([Waker], [LiveWake]) in
            ticketValue &+= 1
            widthValue = width
            heightValue = height
            replacedBuf = rgbaBuffer
            rgbaBuffer = fresh
            decodedMips = nil
            gpuOnly = nil
            generationValue &+= 1
            rgbaBuffer?.history.reset(generationValue)
            return (collectWakersLocked(), collectLiveWakesLocked())
        }
        let reclaimed = reclaimBuffer(&replacedBuf)
        notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
        return reclaimed
    }

    /// Patch a straight RGBA8 framebuffer using clipped [x, y, width, height] texel rectangles.
    /// A first publication, resize or switch from decoded mipmaps replaces the full frame.
    public func updateRects(width: UInt32, height: UInt32, src: [UInt8], rects: [SIMD4<UInt32>]) {
        if let original { return original.updateRects(width: width, height: height, src: src, rects: rects) }
        guard width <= IMAGE_MAX_SIDE, height <= IMAGE_MAX_SIDE,
              pixelsRGBAByteLen(width, height) == src.count else { return }
        guard !src.isEmpty else {
            set(width: width, height: height, rgba: [])
            return
        }
        let clipped = ImageDirtyHistory.clipped(rects, width: width, height: height)
        func patch(_ buffer: SharedRGBABuffer) {
            for rect in clipped {
                for row in rect.y..<(rect.y + rect.w) {
                    let offset = Int(row * width + rect.x) * 4
                    let span = offset..<(offset + Int(rect.z) * 4)
                    buffer.bytes.replaceSubrange(span, with: src[span])
                }
            }
            // Bound the retained damage list and the number of small GPU writes.
        }
        while true {
            lock.lock()
            guard width == widthValue, height == heightValue, rgbaBuffer != nil else {
                lock.unlock()
                set(width: width, height: height, rgba: src)
                return
            }
            guard !clipped.isEmpty else { lock.unlock(); return }
            if isKnownUniquelyReferenced(&rgbaBuffer), let buffer = rgbaBuffer, buffer.shared == nil {
                patch(buffer)
            } else {
                // A shared buffer or renderer snapshot remains immutable. Copy outside the lock
                // and retry if another producer published while we were applying the patches.
                let generation = generationValue
                let next = SharedRGBABuffer(rgbaBuffer!.bytes)
                next.gamut = rgbaBuffer!.gamut
                next.history = rgbaBuffer!.history
                lock.unlock()
                patch(next)
                lock.lock()
                guard generationValue == generation else { lock.unlock(); continue }
                rgbaBuffer = next
            }
            ticketValue &+= 1
            generationValue &+= 1
            rgbaBuffer?.history.record(generationValue, clipped, width: width, height: height)
            let wakes = collectWakersLocked()
            let live = collectLiveWakesLocked()
            lock.unlock()
            notifySubscribers(toWake: wakes, wakesToNotify: live)
            return
        }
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
        if let original { return original.withRGBA(body) }
        let snap: (UInt32, UInt32, SharedRGBABuffer)? = lock.withLock {
            guard let buf = rgbaBuffer, widthValue > 0, heightValue > 0 else { return nil }
            return (widthValue, heightValue, buf)
        }
        guard let (w, h, buf) = snap else { return nil }
        // The reader owns the buffer throughout its callback, including
        // reentrant replace() calls that would otherwise recycle its bytes.
        return withExtendedLifetime(buf) { body(w, h, buf.bytes) }
    }

    /// Reads the current pixels back as straight-alpha sRGB RGBA8 (`width * height * 4` bytes,
    /// rows top first), whether raw RGBA or decoded mipmaps (`Pixels::to_rgba`, `#2338`).
    public func toRGBA() -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        let snap = snapshot()
        if let decoded = snap.mips {
            return decoded.toRGBA()
        }
        guard let buf = snap.rgbaBuffer, snap.width > 0, snap.height > 0 else { return nil }
        return (snap.width, snap.height, buf.gamut.straightSRGB(buf.bytes))
    }

    /// Borrows the current frame's pixels (straight RGBA or mip-0 premul) for clipboard PNG encoding (`Pixels::with_copy_pixels`).
    public func withCopyPixels<R>(_ body: (CopyPixels) -> R) -> R? {
        let snap = snapshot()
        if let decoded = snap.mips {
            return decoded.withCopyPixels(body)
        }
        guard let buf = snap.rgbaBuffer, snap.width > 0, snap.height > 0 else { return nil }
        return body(.straight(width: snap.width, height: snap.height, bytes: buf.gamut.straightSRGB(buf.bytes)))
    }

    internal func advanceTicket() -> UInt64 {
        if let original { return original.advanceTicket() }
        return lock.withLock {
            ticketValue &+= 1
            return ticketValue
        }
    }

    internal func isCurrentTicket(_ ticket: UInt64) -> Bool {
        if let original { return original.isCurrentTicket(ticket) }
        return lock.withLock { ticketValue == ticket }
    }

    /// Stores `image` only if `ticket` is still the latest-wins ticket (`Pixels::store_mips_if_current`).
    @discardableResult
    internal func storeMipsIfCurrent(ticket: UInt64, image: DecodedImage) -> Bool {
        if let original { return original.storeMipsIfCurrent(ticket: ticket, image: image) }
        guard let base = Self.validatedSize(image) else { return false }
        let result: ([Waker], [LiveWake])? = lock.withLock {
            guard ticketValue == ticket else { return nil }
            widthValue = base.width
            heightValue = base.height
            rgbaBuffer = nil
            decodedMips = image
            gpuOnly = nil
            generationValue &+= 1
            return (collectWakersLocked(), collectLiveWakesLocked())
        }
        guard let (toWake, wakesToNotify) = result else { return false }
        image.streamMotion?.attachSource(self)
        notifySubscribers(toWake: toWake, wakesToNotify: wakesToNotify)
        return true
    }

    /// Stores decoded mipmaps without notifying subscribers yet so `CachedImage.resolve` can
    /// publish `isReady` after storing pixels and then notify (`store_mips`, `#1741`).
    internal func storeDecodedWithoutNotifying(_ image: DecodedImage, gpuOnly: GpuOnlyImage? = nil) {
        if let original { return original.storeDecodedWithoutNotifying(image, gpuOnly: gpuOnly) }
        guard let base = Self.validatedSize(image) else { return }
        image.streamMotion?.attachSource(self)
        lock.withLock {
            ticketValue &+= 1
            widthValue = base.width
            heightValue = base.height
            rgbaBuffer = nil
            decodedMips = image
            self.gpuOnly = gpuOnly
            generationValue &+= 1
        }
    }

    /// Followers can arrive after the uploader has released the CPU bytes.
    /// Preserve the image's genuine dimensions and its shared reload source.
    func storeGPUOnlyFollower(_ owner: GpuOnlyImage, size: SIMD2<UInt32>, image: DecodedImage?) {
        lock.withLock {
            ticketValue &+= 1
            widthValue = size.x
            heightValue = size.y
            rgbaBuffer = nil
            decodedMips = image
            gpuOnly = owner
            generationValue &+= 1
        }
    }

    private static func validatedSize(_ image: DecodedImage) -> (width: UInt32, height: UInt32)? {
        if let info = image.blockInfo { return (info.baseSize.x, info.baseSize.y) }
        guard let base = image.primaryMips.first, base.width > 0, base.height > 0,
              base.width <= IMAGE_MAX_SIDE, base.height <= IMAGE_MAX_SIDE,
              base.rgba.count == Int(base.width) * Int(base.height) * 4 else { return nil }
        return (base.width, base.height)
    }

    internal func releaseCPU(_ uploaded: DecodedImage, owner: GpuOnlyImage) {
        if let original { return original.releaseCPU(uploaded, owner: owner) }
        lock.withLock {
            if gpuOnly === owner && decodedMips?.primaryMips === uploaded.primaryMips { decodedMips = nil }
        }
    }

    /// A reload at the same size is the same presented content on every other
    /// device. A producer replacement or hot reload makes this receipt stale.
    internal func restoreCPU(_ image: DecodedImage, owner: GpuOnlyImage) -> Bool {
        if let original { return original.restoreCPU(image, owner: owner) }
        guard let base = Self.validatedSize(image) else { return false }
        return lock.withLock {
            guard gpuOnly === owner else { return false }
            if widthValue != base.width || heightValue != base.height {
                widthValue = base.width
                heightValue = base.height
                generationValue &+= 1
            }
            decodedMips = image
            return true
        }
    }

    /// Snapshot the subscriptions without retaining the pixels while a
    /// decoder calls into arbitrary application or live-view wake handlers.
    internal func completionNotifications() -> (() -> Void)? {
        if let original { return original.completionNotifications() }
        return lock.withLock {
            let wakers = collectWakersLocked()
            let live = collectLiveWakesLocked()
            derived.removeAll { $0.pixels == nil }
            guard !wakers.isEmpty || !live.isEmpty || !derived.isEmpty else { return nil }
            return { [views = derived] in
                for waker in wakers { waker.wake() }
                for wake in live { wake.notify() }
                for view in views { view.pixels?.notifyTransport() }
            }
        }
    }

    internal func notifyAll() {
        if let original { return original.notifyAll() }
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
        let views = lock.withLock {
            derived.removeAll { $0.pixels == nil }
            return derived.compactMap(\.pixels)
        }
        for view in views { view.notifyTransport() }
    }

    internal func notifyTransport() {
        let (toWake, wakesToNotify) = lock.withLock {
            (collectWakersLocked(), collectLiveWakesLocked())
        }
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
        lock.withLock { LiveSubscription.install(for: wake, sourceId: id, in: &subscriptions) }
    }

    public var size: (width: UInt32, height: UInt32) {
        if let original { return original.size }
        lock.lock()
        defer { lock.unlock() }
        return (widthValue, heightValue)
    }

    public var generation: UInt64 {
        if let original { return original.generation }
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }

    public var signature: (id: UInt64, generation: UInt64) {
        if let original { return (id, original.generation) }
        return lock.withLock { (id, generationValue) }
    }

    public func rgbaBytes() -> [UInt8] {
        let snap = snapshot()
        if let mip = snap.mips, mip.isBlocks { return mip.frameRGBA(0)?.rgba ?? [] }
        return snap.mips?.primaryMips.first.map { Array($0.rgba) } ?? (snap.rgbaBuffer?.bytes ?? [])
    }

    public var isPremultiplied: Bool {
        if let original { return original.isPremultiplied }
        lock.lock()
        defer { lock.unlock() }
        return decodedMips != nil && decodedMips?.isBlocks != true
    }

    /// Test helper: raw identity of the current shared RGBA storage for in-place reuse verification.
    internal var rgbaStorageObjectIdentifierForTest: ObjectIdentifier? {
        if let original { return original.rgbaStorageObjectIdentifierForTest }
        return lock.withLock { rgbaBuffer.map(ObjectIdentifier.init) }
    }

    fileprivate func snapshot() -> (width: UInt32, height: UInt32, rgbaBuffer: SharedRGBABuffer?, mips: DecodedImage?, generation: UInt64, gpuOnly: GpuOnlyImage?) {
        if let original { return original.snapshot() }
        lock.lock()
        defer { lock.unlock() }
        return (widthValue, heightValue, rgbaBuffer, decodedMips, generationValue, gpuOnly)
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
    fileprivate let mips: ImageMipChain?
    var rgba: [UInt8] { (frameBytes ?? mips?.first?.rgba).map(Array.init) ?? (rgbaBuffer?.bytes ?? []) }
    var premultiplied: Bool { mips != nil && frameBytes == nil }
    let gamut: ColorGamut
    let animated: Bool
    var still: DecodedImage?
    var gpuOnly: GpuOnlyImage?
    var opaque: Bool { !animated && (still?.opaque ?? gpuOnly?.meta.opaque ?? false) }
    var staticGamut: ColorGamut? { rgbaBuffer == nil ? nil : gamut }

    /// Retain a single producer generation through the entire preflight
    /// and copy. A concurrent publication takes the copy-on-write path.
    static func staticRGBA(_ pixels: Pixels) -> Self? {
        let snap = pixels.snapshot()
        guard let buffer = snap.rgbaBuffer, snap.mips == nil,
              pixelsRGBAByteLen(snap.width, snap.height) == buffer.bytes.count else { return nil }
        return Self(width: snap.width, height: snap.height, generation: snap.generation,
                    frameIndex: 0, nextDeadline: nil, rgbaBuffer: buffer, frameBytes: nil,
                    mips: nil, gamut: buffer.gamut, animated: false)
    }

    func dirtyRects(since previous: UInt64) -> [SIMD4<UInt32>]? {
        guard previous != 0, let rgbaBuffer, rgbaBuffer.shared == nil else { return nil }
        return rgbaBuffer.history.rects(since: previous, width: width, height: height)
    }

    /// Smallest mip at least as large as `drawnSize` in both axes, honoring `filter` and `ImageAtlasLimits.maxSide()`.
    func selectedMip(for drawnSize: SIMD2<Float>, filter: ImageFilter = .linear,
                     limit: UInt32? = nil) -> (level: Int, mip: ImageMipLevel)? {
        guard let mips, let level = mips.level(for: drawnSize, filter: filter, limit: limit ?? ImageAtlasLimits.maxSide()),
              let mip = mips.level(level) else { return nil }
        guard mip.width > 0, mip.height > 0, mip.width <= IMAGE_MAX_SIDE, mip.height <= IMAGE_MAX_SIDE,
              mip.rgba.count == Int(mip.width) * Int(mip.height) * 4 else { return nil }
        return (level, mip)
    }
}

/// Each atlas starts an animation on the first timed paint of a pixel generation.
internal struct ImagePlayback: Sendable {
    struct Track: Sendable {
        var generation: UInt64
        var time: Double
        weak var stream: StreamAnimationMotion?
        var frameIndex: Int
        // A stream has two decoder slots shared by all views. A paused view must keep
        // its last presentation even when a sibling advances past both slots.
        var displayed: [ImageMipLevel]?
    }
    private var starts: [UInt64: Track] = [:]
    var heapBytes: Int { starts.capacity * (MemoryLayout<(UInt64, Track)>.stride + 1) }
    private var clock = ImageAnimationClock()
    var animatedImagesPaused: Bool { clock.isPaused }
    var hasAnimations: Bool { !starts.isEmpty }
    func isAnimated(_ id: UInt64) -> Bool { starts[id] != nil }

    @discardableResult
    mutating func setAnimatedImagesPaused(_ paused: Bool) -> Bool { clock.setPaused(paused) }

    mutating func sample(_ pixels: Pixels, at now: Double?) -> PixelsPresentation? {
        let snap = pixels.snapshot()
        guard snap.width > 0, snap.height > 0, snap.width <= IMAGE_MAX_SIDE, snap.height <= IMAGE_MAX_SIDE else {
            return nil
        }
        var index = 0
        var deadline: Double?
        var streamedMips: [ImageMipLevel]?
        let time = now.flatMap { $0.isFinite ? $0 : nil }
        if let image = snap.mips, image.isAnimated, time != nil || pixels.animationControl != nil {
            let sample = time.map { clock.sample($0) }
            let paused = sample?.paused ?? clock.isFrozen
            let prior = starts[pixels.id].flatMap { $0.generation == snap.generation ? $0 : nil }
            let origin = prior?.time ?? sample?.effective ?? 0
            if let control = pixels.animationControl {
                let evaluation = control.evaluate(
                    at: sample?.effective, ends: image.effectiveFrameEnds ?? [],
                    paused: paused, stamp: clock.stamp()
                )
                index = evaluation.frame
                deadline = evaluation.next.flatMap { sample?.toRaw($0) }
                if let stream = image.streamMotion {
                    if let prior, prior.frameIndex == index {
                        streamedMips = prior.displayed
                        if let next = evaluation.prefetch { stream.prefetch(next) }
                    } else {
                        let result = stream.select(target: index, nextFrame: evaluation.prefetch, wake: pixels)
                        if !result.exact, let prior {
                            (index, streamedMips) = (prior.frameIndex, prior.displayed)
                        } else {
                            (index, streamedMips) = (result.index, result.mips)
                        }
                    }
                }
            } else if let sample {
                if let stream = image.streamMotion {
                    if paused {
                        if let prior {
                            (index, streamedMips) = (prior.frameIndex, prior.displayed)
                        } else {
                            let target = stream.targetFrame(at: sample.effective - origin)
                            if target > 0 {
                                let result = stream.select(target: target, nextFrame: nil, wake: pixels)
                                (index, streamedMips) = (result.index, result.mips)
                            }
                        }
                    } else {
                        let result = stream.select(at: sample.effective - origin)
                        (index, streamedMips) = (result.index, result.mips)
                        deadline = result.nextChange.map { sample.toRaw(origin + $0) }
                    }
                } else {
                    let result = image.framePosition(at: sample.effective, startingAt: origin)
                    index = result.index
                    deadline = paused ? nil : result.next.map { sample.toRaw($0) }
                }
            }
            starts[pixels.id] = Track(
                generation: snap.generation, time: origin, stream: image.streamMotion,
                frameIndex: index, displayed: streamedMips
            )
        } else if snap.mips?.isAnimated != true {
            starts.removeValue(forKey: pixels.id)
        }
        let frame = streamedMips == nil ? snap.mips.flatMap { $0.frames.indices.contains(index) ? $0.frames[index] : nil }.flatMap {
            guard $0.width > 0, $0.height > 0, $0.width <= IMAGE_MAX_SIDE, $0.height <= IMAGE_MAX_SIDE,
                  $0.rgba.count == Int($0.width) * Int($0.height) * 4 else { return nil as AnimatedImageFrame? }
            return $0
        } : nil
        let mips = streamedMips.map { ImageMipChain(eager: $0, verifiedOpaque: false) } ?? snap.mips?.chain(forFrame: index)
        return PixelsPresentation(
            width: streamedMips?.first?.width ?? frame?.width ?? snap.width,
            height: streamedMips?.first?.height ?? frame?.height ?? snap.height,
            generation: snap.generation,
            frameIndex: index,
            nextDeadline: deadline,
            rgbaBuffer: snap.rgbaBuffer,
            frameBytes: frame?.rgba,
            mips: mips,
            gamut: snap.rgbaBuffer?.gamut ?? snap.mips?.gamut ?? snap.gpuOnly?.meta.gamut ?? .srgb,
            animated: snap.mips?.isAnimated == true,
            still: snap.mips?.isAnimated == false ? snap.mips : nil, gpuOnly: snap.gpuOnly
        )
    }

    mutating func retain(_ ids: Set<UInt64>) { retain(ids, trimStreams: true) }

    mutating func retain(_ ids: Set<UInt64>, trimStreams: Bool) {
        guard !starts.isEmpty else { return }
        var liveStreams = Set(starts.compactMap { ids.contains($0.key) ? $0.value.stream?.id : nil })
        for (id, track) in starts where !ids.contains(id) {
            if trimStreams, let stream = track.stream, liveStreams.insert(stream.id).inserted { stream.trim() }
            starts.removeValue(forKey: id)
        }
        if starts.capacity > max(16, starts.count * 2) {
            starts = Dictionary(uniqueKeysWithValues: starts.map { ($0.key, $0.value) })
        }
    }

    mutating func clearAll() {
        retain([])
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

    var heapBytes: Int {
        let head = bands.capacity * MemoryLayout<Band>.stride
        return bands.reduce(head) { $0 + $1.free.capacity * MemoryLayout<(UInt32, UInt32)>.stride }
    }

    var isEmpty: Bool { usedRows == 0 }

    var liveRows: UInt32 { bands.reduce(0) { $0 + ($1.live > 0 ? $1.h : 0) } }

    mutating func compactBands() -> [UInt32: UInt32] {
        var rows: UInt32 = 0
        var shifts: [UInt32: UInt32] = [:]
        bands.removeAll { $0.live == 0 }
        for index in bands.indices {
            if bands[index].y != rows {
                shifts[bands[index].y] = rows
                bands[index].y = rows
            }
            rows += bands[index].h
        }
        usedRows = rows
        return shifts
    }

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

    func canFit(w: UInt32, h: UInt32, below maxY: UInt32) -> Bool {
        guard w > 0, h > 0, w <= IMAGE_ATLAS_SIZE, h <= IMAGE_ATLAS_SIZE else { return false }
        return bands.prefix { $0.y < maxY }.contains { band in
            band.h >= h && (band.live == 0 || band.free.contains { $0.1 - $0.0 >= w })
        }
    }

    mutating func allocShelf(w: UInt32, h: UInt32, below maxY: UInt32? = nil,
                             pageWidth: UInt32 = IMAGE_ATLAS_SIZE, pageHeight: UInt32 = IMAGE_ATLAS_SIZE) -> (UInt32, UInt32)? {
        guard w > 0, h > 0, w <= pageWidth, h <= pageHeight else { return nil }
        let maxTight = max(h.saturatingMul2, h.saturatingAdd32)
        if let (bi, fi) = findActiveBand(w: w, h: h, maxH: maxTight, maxY: maxY ?? .max) {
            return takeFromBand(bi: bi, fi: fi, w: w)
        }
        var bestEmpty: Int?
        for i in bands.indices where bands[i].live == 0 && bands[i].h >= h {
            if let maxY {
                if bands[i].y < maxY { bestEmpty = i }
                break
            }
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
            if w < pageWidth {
                bands[bi].free.append((w, pageWidth))
            }
            if rem > 0 {
                bands.insert(Band(y: y + h, h: rem, free: [(0, pageWidth)], live: 0), at: bi + 1)
            }
            return (0, y)
        }
        if maxY == nil && UInt64(usedRows) + UInt64(h) <= UInt64(pageHeight) {
            let y = usedRows
            let free: [(UInt32, UInt32)] = w < pageWidth ? [(w, pageWidth)] : []
            bands.append(Band(y: y, h: h, free: free, live: 1))
            usedRows = y + h
            return (0, y)
        }
        if let (bi, fi) = findActiveBand(w: w, h: h, maxH: pageHeight, maxY: maxY ?? .max) {
            return takeFromBand(bi: bi, fi: fi, w: w)
        }
        return nil
    }

    mutating func free(isShelf: Bool, x: UInt32, y: UInt32, w: UInt32, pageWidth: UInt32 = IMAGE_ATLAS_SIZE) {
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
            bands[idx].free = [(0, pageWidth)]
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

    private func findActiveBand(w: UInt32, h: UInt32, maxH: UInt32, maxY: UInt32) -> (Int, Int)? {
        var best: (bi: Int, fi: Int, waste: UInt32)?
        for bi in bands.indices {
            let b = bands[bi]
            if b.y >= maxY { break }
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
    let slot: SIMD4<UInt32>
    /// No previous submission could have referenced this allocation.
    var disjoint = false

    var rect: SIMD4<UInt32> { SIMD4(x, y, w, h) }
    var isPatch: Bool { slot != rect }

    func belongsTo(x: UInt32, y: UInt32, w: UInt32) -> Bool {
        slot.x == x && slot.y == y && slot.z == w
    }
}

/// One shelf-packed or standalone RGBA8 atlas page (`rune::image::pixels::ImagePage`).
public struct ImagePage: Sendable {
    public var width: UInt32
    public var height: UInt32
    /// Stable texture identity. Zero disables content-keyed caching after counter wrap.
    public private(set) var pageId: UInt64
    public var pageID: UInt64 { pageId }
    public internal(set) var tailMeta: TailPageMeta?
    public internal(set) var sharedTailRef: SharedTailPageRef?
    var tailTiles: [SIMD2<UInt32>: ImageTailTile] = [:]
    public private(set) var contentGen: UInt64
    private let clock = ImagePageClock()
    private var sparseOnce = false
    private var storage: [UInt8]

    /// Mutable access automatically invalidates any previously computed CPU digest.
    public var data: [UInt8] {
        get { storage }
        _modify {
            bumpContentGen()
            yield &storage
        }
    }

    public mutating func bumpContentGen() {
        guard contentGen != 0 else { return }
        contentGen = clock.advance()
        if contentGen == 0 { pageId = 0 }
    }
    public var dirty: Range<UInt32>?
    public internal(set) var imageTextureSource: ImageTextureSource?
    public var blockMeta: BlockPageMeta? { imageTextureSource?.blockMeta }
    public var standaloneMeta: StandalonePageMeta? { imageTextureSource?.standaloneMeta }

    init(tail: TailPageMeta, retainCPU: Bool) {
        width = tail.size.x
        height = tail.size.y
        tailMeta = tail
        pageId = ImagePageClock.allocate()
        contentGen = pageId == 0 ? 0 : 1
        storage = retainCPU && tail == .rgba8 ? [UInt8](repeating: 0, count: Int(width) * Int(height) * 4) : []
    }

    init(texture: ImageTextureSource, retainCPU: Bool) {
        width = texture.size.x
        height = texture.size.y
        imageTextureSource = texture
        pageId = ImagePageClock.allocate()
        contentGen = pageId == 0 ? 0 : 1
        storage = retainCPU && texture.hasCPU ? texture.readRGBA(nativeTransfer: false) : []
        pendingAdopt = texture.isUploaded
        dirty = pendingAdopt ? nil : 0..<height
        fullUpload = !pendingAdopt
        _ = shelves.allocStandalone(pageW: width, pageH: height, w: width, h: height)
    }

    internal var shelves = ImageShelfAllocator()
    internal var active: Bool = true
    internal var fullUpload: Bool = true
    internal var resized: Bool = false
    internal var dirtyOverflow: Bool = false
    /// A worker has filled the native texture, but this page has not been
    /// bound to that texture on the drawing device yet.
    internal var pendingAdopt = false
    internal var dirtyRects: [(rect: SIMD4<UInt32>, slot: SIMD4<UInt32>)] = []
    internal var pending: [PendingPageWrite] = []
    internal var shown: Bool = false
    internal var touched: Bool = false
    internal var liveSlots: Int = 0
    internal var hasFreedSinceReset = false

    public init(width: UInt32, height: UInt32, retainCpu: Bool = true) {
        let (w, h) = Self.initialSize(w: width, h: height)
        self.width = w
        self.height = h
        pageId = ImagePageClock.allocate()
        contentGen = pageId == 0 ? 0 : 1
        storage = retainCpu ? [UInt8](repeating: 0, count: Int(w) * Int(h) * 4) : []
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

    static func shelfHeight(for required: UInt32) -> UInt32 {
        var rows: UInt32 = IMAGE_PAGE_START_ROWS
        while rows < required && rows < IMAGE_ATLAS_SIZE { rows *= 2 }
        return min(rows, IMAGE_ATLAS_SIZE)
    }

    /// Whether this page currently owns a live allocation (true even when `data` is released in `.gpu` mode).
    public var isActive: Bool { active }

    private func bytes(forRows rows: UInt32) -> Int {
        guard active else { return 0 }
        if isTailPage { return Int(clamping: tailPageBytes) }
        if let meta = blockMeta { return meta.levelBytes }
        if let meta = standaloneMeta { return meta.levelBytes }
        let pixels = UInt64(width) * UInt64(rows)
        return pixels <= UInt64(Int.max / 4) ? Int(pixels) * 4 : .max
    }

    /// Logical footprint of the page's actual texture in bytes, or 0 when inactive.
    public var pixelBytes: Int { bytes(forRows: height) }

    /// Bytes up to the last live shelf row, excluding spare rows reserved for growth.
    public var usedPixelBytes: Int { bytes(forRows: min(shelves.usedRows, height)) }

    /// Whether this page was drawn in the last completed frame or the current one.
    public var isShown: Bool { shown || touched }

    /// CPU heap bytes currently retained in `self.data`.
    public var cpuBytes: Int { data.count }

    var heapBytes: Int {
        let rects = dirtyRects.capacity * MemoryLayout<(SIMD4<UInt32>, SIMD4<UInt32>)>.stride
        let written = pending.capacity * MemoryLayout<PendingPageWrite>.stride
        let payload = pending.reduce(0) { $0 + ($1.isPatch ? $1.bytes.capacity : 0) }
        let tileTable = tailTiles.capacity * (MemoryLayout<(SIMD2<UInt32>, ImageTailTile)>.stride + 1)
        let tileBytes = tailTiles.values.reduce(0) { $0 + $1.bytes.capacity }
        return data.capacity + shelves.heapBytes + rects + written + payload + tileTable + tileBytes
    }

    internal var isShelf: Bool {
        active && imageTextureSource == nil && !isTailPage && width == IMAGE_ATLAS_SIZE && height <= IMAGE_ATLAS_SIZE
    }

    internal var hasFreeSpace: Bool {
        !active || (imageTextureSource == nil && !isTailPage && (!shown || (isShelf && shelves.hasFreeSpace)))
    }

    internal mutating func dropCpuData() {
        data = []
    }

    internal mutating func clearUploadState() {
        pendingAdopt = false
        dirty = nil
        fullUpload = false
        resized = false
        pending.removeAll(keepingCapacity: true)
        dirtyRects.removeAll(keepingCapacity: true)
        dirtyOverflow = false
    }

    private mutating func recordDirty(_ rect: SIMD4<UInt32>, slot: SIMD4<UInt32>) {
        if dirty == nil {
            dirtyRects.removeAll(keepingCapacity: true)
            dirtyOverflow = false
        }
        guard !fullUpload && !resized && !dirtyOverflow && rect.z > 0 && rect.w > 0 else { return }
        if dirtyRects.contains(where: { $0.slot == slot && ImageDirtyHistory.contains($0.rect, rect) }) { return }
        dirtyRects.removeAll { $0.slot == slot && ImageDirtyHistory.contains(rect, $0.rect) }
        if dirtyRects.count >= ImageDirtyHistory.capacity {
            dirtyRects.removeAll(keepingCapacity: true)
            dirtyOverflow = true
        } else {
            dirtyRects.append((rect, slot))
        }
    }

    internal mutating func queuePending(_ write: PendingPageWrite) {
        bumpContentGen()
        pending.removeAll {
            $0.belongsTo(x: write.slot.x, y: write.slot.y, w: write.slot.z)
                && (!write.isPatch || ($0.isPatch && ImageDirtyHistory.contains(write.rect, $0.rect)))
        }
        pending.append(write)
    }

    internal mutating func freeRect(x: UInt32, y: UInt32, w: UInt32) {
        guard active else { return }
        bumpContentGen()
        hasFreedSinceReset = true
        if isSharedTailPage { return }
        if let tailMeta {
            tailTiles.removeValue(forKey: SIMD2(x, y))
            shelves.free(isShelf: true, x: x, y: y, w: tailMeta.aligned(w, 1).x, pageWidth: width)
        } else {
            shelves.free(isShelf: isShelf, x: x, y: y, w: w)
        }
        pending.removeAll { $0.belongsTo(x: x, y: y, w: w) }
    }

    internal mutating func empty() {
        sparseOnce = false
        hasFreedSinceReset = false
        tailMeta = nil
        sharedTailRef = nil
        tailTiles.removeAll()
        shelves.reset()
        imageTextureSource = nil
        active = false
        clearUploadState()
        pending.removeAll(keepingCapacity: false)
        dirtyRects.removeAll(keepingCapacity: false)
        data = []
    }

    internal mutating func shrinkIfOversized() {
        let target = Self.shelfHeight(for: shelves.usedRows)
        guard isShelf, shelves.usedRows > 0, target < height else { sparseOnce = false; return }
        // One sparse trim may be a short transition. The second trim
        // confirms a half-size page, or a fourfold saving pays immediately.
        if height >= 4 * target || sparseOnce {
            shrinkToFitRows()
        } else {
            sparseOnce = true
        }
    }

    internal mutating func shrinkToFitRows() {
        sparseOnce = false
        guard active && isShelf else { return }
        let targetH = Self.shelfHeight(for: shelves.usedRows)
        if targetH < height {
            height = targetH
            let keepBytes = Int(width) * Int(height) * 4
            if storage.count > keepBytes { storage = Array(storage.prefix(keepBytes)) }
            bumpContentGen()
            fullUpload = true
            resized = false
            dirtyRects.removeAll(keepingCapacity: true)
            dirtyOverflow = false
            dirty = 0..<height
        }
    }

    mutating func allocate(width w: UInt32, height h: UInt32) -> (UInt32, UInt32)? {
        guard active && imageTextureSource == nil && !isTailPage else { return nil }
        if !isShelf {
            return shelves.allocStandalone(pageW: width, pageH: height, w: w, h: h)
        }
        guard let at = shelves.allocShelf(w: w, h: h) else { return nil }
        if shelves.usedRows > height / 2 { sparseOnce = false }
        if shelves.usedRows > height {
            bumpContentGen()
            height = Self.shelfHeight(for: shelves.usedRows)
            if !data.isEmpty {
                let targetCount = Int(width) * Int(height) * 4
                if data.count < targetCount {
                    storage.append(contentsOf: repeatElement(0, count: targetCount - storage.count))
                }
            }
            resized = true
            dirtyRects.removeAll(keepingCapacity: true)
            dirtyOverflow = false
            dirty = 0..<height
        }
        return at
    }

    mutating func write(
        _ source: some ContiguousBytes, x: UInt32, y: UInt32, w: UInt32, h: UInt32,
        slot: SIMD4<UInt32>? = nil, fresh: Bool = false
    ) {
        let rect = SIMD4(x, y, w, h)
        let bounds = slot ?? rect
        recordDirty(rect, slot: bounds)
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
            let copyBytes = source as? [UInt8] ?? source.withUnsafeBytes { Array($0.bindMemory(to: UInt8.self)) }
            queuePending(PendingPageWrite(x: x, y: y, w: w, h: h, bytes: copyBytes, slot: bounds,
                                          disjoint: fresh && !hasFreedSinceReset && bounds == rect))
        }
        let end = y + h
        dirty = dirty.map { min($0.lowerBound, y)..<max($0.upperBound, end) } ?? y..<end
    }

    fileprivate mutating func writeRGBA(
        _ bytes: [UInt8], slot: SIMD4<UInt32>, changed: [SIMD4<UInt32>]?, fresh: Bool = false
    ) {
        // A tiny Swift image is cheaper to stage whole if the patch descriptors
        // alone exceed its payload. Keep single-pixel updates on the patch path.
        guard let changed, !changed.isEmpty,
              changed.count == 1 || changed.count * MemoryLayout<SIMD4<UInt32>>.stride < bytes.count else {
            write(bytes, x: slot.x, y: slot.y, w: slot.z, h: slot.w, fresh: fresh)
            return
        }
        for rect in changed {
            let patch = ImageDirtyHistory.extract(bytes, width: slot.z, rect: rect)
            write(patch, x: slot.x + rect.x, y: slot.y + rect.y, w: rect.z, h: rect.w, slot: slot)
        }
    }
}

/// Placement result inside `ImageAtlas` (`rune::image::pixels::Placed`).
public struct PlacedImage: Equatable, Sendable {
    public var rect: SIMD4<UInt32>
    public var page: Int
    public var premultiplied: Bool
    public var linear: Bool
    public var opaque: Bool
    public var gamut: ColorGamut

    public init(rect: SIMD4<UInt32>, page: Int, premultiplied: Bool, gamut: ColorGamut = .srgb,
                linear: Bool = false, opaque: Bool = false) {
        self.linear = linear
        self.opaque = opaque
        self.gamut = gamut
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

    /// A still-image placement can be retained across paints while its pixels,
    /// texture coordinates, and atlas size limit remain unchanged.
    public struct Held: Equatable, Sendable {
        fileprivate var id: UInt64
        fileprivate var level: Int
        fileprivate var generation: UInt64
        fileprivate var gpuAllocID: UInt64 = 0
        fileprivate var limit: UInt32
        public fileprivate(set) var placed: PlacedImage

        public mutating func refreshGeneration(id: UInt64, generation: UInt64) {
            if self.id == id && level == 0 { self.generation = generation }
        }
    }

    private struct SlotKey: Hashable, Sendable {
        var pixelsID: UInt64
        var level: Int
    }

    /// Only the generation captured by a successful upload can release its CPU pixels.
    private final class UploadReceipt: Sendable {
        let owner: GpuOnlyImage
        let snapshot: DecodedImage
        init(_ owner: GpuOnlyImage, _ snapshot: DecodedImage) {
            self.owner = owner
            self.snapshot = snapshot
        }
    }

    private struct Slot: Sendable {
        var page: Int
        var x: UInt32
        var y: UInt32
        var w: UInt32
        var h: UInt32
        var generation: UInt64
        var uploadRevision: UInt64 = 0
        var frameIndex: Int
        weak var livePixels: Pixels?
        var shown: Bool = false
        var touched: Bool = false
        var lastFrame: UInt64 = 0
        var relocate: Bool = false

        var gamut: ColorGamut = .srgb
        var staticRGBA: Bool = false
        var animated: Bool = false
        var release: UploadReceipt?
        var uploaded = false
        var rect: SIMD4<UInt32> { SIMD4(x, y, w, h) }
        var area: UInt64 { UInt64(w) * UInt64(h) }
    }

    public var pages: [ImagePage] = []
    // Copied by value with the slot table. Only the renderer holding this
    // exact publication may rely on a sparse page's previous GPU contents.
    internal var imageUploadReceipt: UInt64 = 0
    private var slots = ImageAtlasSlots<SlotKey, Slot>()
    #if DEBUG
    public var slotVisits: Int { slots.visits }
    #endif
    private var bySource = [UInt64: Set<SlotKey>]()
    private var byPage = [Int: Set<SlotKey>]()
    private var unmanaged = Set<SlotKey>()
    private var unmanagedPages = Set<Int>()
    private var touched = Set<SlotKey>()
    private var shown = Set<SlotKey>()
    private var touchedPages = Set<Int>()
    private var shownPages = Set<Int>()
    private var releasedPages = Set<Int>()
    private var checkLater = Set<SlotKey>()
    private var freePages = [Int]()
    private var residencyCursor = ImageResidency.coordinator.cursor
    private var budgetedLastFrame = false
    private var pagesChanged = true
    private var bufferCosts = [Int: Int]()
    private var costChanged = Set<Int>()
    private var buffers = 0
    private var accountAll = true
    private var sharedTailPages: [SIMD2<UInt64>: Int] = [:]
    private var playback = ImagePlayback()
    private var lease = ImageStorageLease()

    var gaugeBytes: Int { lease.bytes }
    var heapBytes: Int {
        let pageTable = pages.capacity * MemoryLayout<ImagePage>.stride
        let slotTable = slots.capacity * (MemoryLayout<(SlotKey, Slot)>.stride + 1)
        let deferred = (deferredThisFrame.capacity + deferredPrevFrame.capacity)
            * MemoryLayout<(Int, UInt32, UInt32, UInt32)>.stride
        return pageTable + slotTable + playback.heapBytes + deferred + buffers
    }

    mutating func recordStorage(page: Int? = nil) {
        if let page { costChanged.insert(page) }
        if accountAll {
            bufferCosts.removeAll(keepingCapacity: !pages.isEmpty)
            buffers = 0
            for index in pages.indices {
                let bytes = pages[index].heapBytes
                buffers += bytes
                if bytes > 0 { bufferCosts[index] = bytes }
            }
            accountAll = false
        } else {
            for index in costChanged {
                let bytes = pages.indices.contains(index) ? pages[index].heapBytes : 0
                buffers += bytes - (bufferCosts[index] ?? 0)
                bufferCosts[index] = bytes > 0 ? bytes : nil
            }
        }
        costChanged.removeAll(keepingCapacity: !pages.isEmpty)
        lease.update(heapBytes)
    }

    public var animatedImagesPaused: Bool { playback.animatedImagesPaused }

    /// Freeze the current raster frames. Resume rebases deadlines on the next timed draw.
    @discardableResult
    public mutating func setAnimatedImagesPaused(_ paused: Bool) -> Bool {
        playback.setAnimatedImagesPaused(paused)
    }

    private var frameCounter: UInt64 = 0
    private var deferredThisFrame: [(page: Int, x: UInt32, y: UInt32, w: UInt32)] = []
    private var deferredPrevFrame: [(page: Int, x: UInt32, y: UInt32, w: UInt32)] = []
    public private(set) var gpuDeviceKey: UInt64?
    private var residency = ImageAtlasResidency()

    public var atlasID: UInt64 { residency.id }

    public func sharedTailRef(at index: Int) -> SharedTailPageRef? {
        guard pages.indices.contains(index), pages[index].isActive else { return nil }
        return pages[index].sharedTailRef
    }

    public private(set) var dirtyEpoch: UInt64 = 0
    public private(set) var fullSyncEpoch: UInt64 = 0
    /// Deleting a page or resetting its allocation invalidates its former
    /// sampling bounds, even if the same index is reused before upload.
    private var dirtyWhole = false
    private var changedPages: [Int] = []
    private var queuedPages: Set<Int> = []

    private mutating func markPageDirty(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        costChanged.insert(index)
        if pages[index].imageTextureSource == nil { pagesChanged = true }
        if queuedPages.insert(index).inserted { changedPages.append(index) }
        dirtyEpoch = max(1, dirtyEpoch &+ 1)
    }

    private mutating func invalidateUploadEpoch() {
        dirtyEpoch = max(1, dirtyEpoch &+ 1)
        fullSyncEpoch = max(1, fullSyncEpoch &+ 1)
        pagesChanged = true
        accountAll = true
        changedPages.removeAll(keepingCapacity: true)
        queuedPages.removeAll(keepingCapacity: true)
    }

    /// Drains the current upload changes without scanning the page table.
    public mutating func takeDirtyPages(_ out: inout [Int]) {
        out.removeAll(keepingCapacity: true)
        dirtyWhole = false
        for index in changedPages where pages.indices.contains(index) {
            pages[index].pendingAdopt = false
            out.append(index)
        }
        changedPages.removeAll(keepingCapacity: true)
        queuedPages.removeAll(keepingCapacity: true)
    }
    public var budgetScope: UInt64 { residency.scope }

    public mutating func setGpuDeviceKey(_ key: UInt64?) {
        guard gpuDeviceKey != key else { return }
        gpuDeviceKey = key
        residency.setDevice(key)
        if !pages.isEmpty {
            budgetedLastFrame = false
            dirtyWhole = true
            invalidateUploadEpoch()
        }
    }

    public func residentBytes() -> UInt64 {
        ImageResidency.gpuBudgetActive() ? residency.residentBytes : UInt64(totalPixelBytes())
    }

    public func residencyBudget() -> GpuBudget? { ImageResidency.gpuBudget() }

    public func attachBudgetHeadControl(
        sourceID: UInt64, generation: UInt64, bytes: UInt64,
        control: any GpuHeadControl, supportsPurgeable: Bool
    ) {
        ImageResidency.attachHeadControl(
            scope: budgetScope, sourceID: sourceID, generation: generation, bytes: bytes,
            control: control, supportsPurgeable: supportsPurgeable
        )
    }

    public private(set) var backing: Backing = .cpu
    public private(set) var copies: UInt64 = 0
    /// Advances when compaction changes the texel coordinates of a retained slot.
    public private(set) var layoutGen: UInt64 = 0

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
        guard let result = placeAtFilteredHeld(
            pixels, drawnSize: drawnSize, at: now, filter: filter
        ) else { return nil }
        return (result.placed, result.nextDeadline)
    }

    public mutating func placeAtFilteredHeld(
        _ pixels: Pixels,
        drawnSize: SIMD2<Float>,
        at now: Double? = nil,
        filter: ImageFilter = .linear
    ) -> (placed: PlacedImage, nextDeadline: Double?, held: Held?)? {
        let rawKey = SlotKey(pixelsID: pixels.id, level: 0)
        let limit = ImageAtlasLimits.maxSide()
        if let slot = slots[rawKey], slot.staticRGBA, !slot.relocate,
           slot.w <= limit, slot.h <= limit, slot.generation != 0, slot.generation == pixels.generation {
            touch(rawKey)
            let placed = PlacedImage(rect: slot.rect, page: slot.page, premultiplied: false, gamut: slot.gamut)
            let held = Held(id: pixels.id, level: 0, generation: slot.generation, limit: limit, placed: placed)
            return (placed, nil, held)
        }
        guard let snap = playback.sample(pixels, at: now) else { return nil }
        defer { recordStorage() }
        if let plan = residency.plan(
            sample: snap, pixels: pixels, drawnSize: drawnSize, filter: filter,
            limit: limit, device: backing == .gpu ? gpuDeviceKey : nil,
            acceptsShared: backing == .gpu, hasTail: { level, meta in
                guard let old = slots[SlotKey(pixelsID: pixels.id, level: level)],
                      old.generation == snap.generation else { return false }
                return pages[old.page].tailMeta == meta && !pages[old.page].isSharedTailPage
            }, textureAt: { level in
                guard let old = slots[SlotKey(pixelsID: pixels.id, level: level)] else { return nil }
                return pages[old.page].imageTextureSource
            }
        ) {
            return placeBudgeted(plan, sample: snap, pixels: pixels, limit: limit)
        }
        let dispatch = snap.dedicatedTexture(
            for: pixels, drawnSize: drawnSize, filter: filter, limit: limit,
            device: backing == .gpu ? gpuDeviceKey : nil,
            existing: { level in
                let key = SlotKey(pixelsID: pixels.id, level: level)
                guard let slot = slots[key], slot.generation == snap.generation, !slot.relocate else { return nil }
                return pages[slot.page].imageTextureSource
            },
            uploadedSibling: {
                pages.contains {
                    guard let source = $0.imageTextureSource else { return false }
                    return source.sourceId == pixels.id && source.generation == snap.generation && source.isUploaded
                }
            }
        )
        switch dispatch {
        case .pending: return nil
        case .texture(let texture):
            return placeTexture(texture, pixels: pixels, limit: limit)
        case .shelf: break
        }
        if let owner = snap.gpuOnly, snap.still == nil {
            let meta = owner.meta
            let level = meta.level(for: drawnSize, filter: filter, limit: limit)
            let key = SlotKey(pixelsID: pixels.id, level: level)
            if let slot = slots[key], slot.generation == snap.generation, slot.frameIndex == 0,
               !slot.relocate, max(slot.w, slot.h) <= limit {
                touch(key)
                let placed = PlacedImage(rect: slot.rect, page: slot.page, premultiplied: true, gamut: meta.gamut, opaque: meta.opaque)
                let held = Held(id: pixels.id, level: level, generation: snap.generation, limit: limit, placed: placed)
                return (placed, nil, held)
            }
            owner.requestReload()
            return nil
        }
        let selected = snap.selectedMip(for: drawnSize, filter: filter)
        let mip = selected?.mip
        let w = mip?.width ?? snap.width
        let h = mip?.height ?? snap.height
        let sideCap = ImageAtlasLimits.maxSide()
        guard w <= sideCap && h <= sideCap else { return nil }
        let rawCount = mip?.rgba.count ?? snap.frameBytes?.count ?? snap.rgbaBuffer?.bytes.count ?? 0
        guard rawCount >= Int(w) * Int(h) * 4 else { return nil }

        let key = SlotKey(pixelsID: pixels.id, level: selected?.level ?? 0)
        if let existing = slots[key], existing.w != w || existing.h != h || pages[existing.page].imageTextureSource != nil || pages[existing.page].isTailPage {
            removeSlot(key: key)
            if existing.touched {
                deferredThisFrame.append((existing.page, existing.x, existing.y, existing.w))
            } else {
                pages[existing.page].freeRect(x: existing.x, y: existing.y, w: existing.w)
            }
        } else if let existing = slots[key], existing.relocate && !existing.touched {
            let moved: (Int, UInt32, UInt32)?
            if existing.page >= IMAGE_ATLAS_MAX_PAGES {
                moved = tryAllocateWithin(width: w, height: h, maxPages: IMAGE_ATLAS_MAX_PAGES, reclaimStale: true)
            } else {
                moved = pages[existing.page].shelves.allocShelf(w: w, h: h, below: existing.y)
                    .map { (existing.page, $0.0, $0.1) }
            }
            if let (newPage, nx, ny) = moved {
                removeSlot(key: key)
                if existing.shown {
                    deferredPrevFrame.append((existing.page, existing.x, existing.y, existing.w))
                } else {
                    pages[existing.page].freeRect(x: existing.x, y: existing.y, w: existing.w)
                }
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
        recordTouch(key, page: slot.page)

        if slot.generation != snap.generation || slot.frameIndex != snap.frameIndex {
            markPageDirty(slot.page)
            let previous = slot.generation
            let fresh = previous == 0 && slot.frameIndex == -1
            slot.generation = snap.generation
            slot.uploadRevision = UploadSerial.next()
            slot.gamut = snap.gamut
            slot.staticRGBA = snap.rgbaBuffer != nil
            slot.animated = snap.animated
            slot.frameIndex = snap.frameIndex
            slot.uploaded = false
            slot.release = snap.gpuOnly.flatMap { owner in snap.still.map { UploadReceipt(owner, $0) } }
            copies &+= 1
            if let mip {
                pages[slot.page].write(mip.rgba, x: slot.x, y: slot.y, w: w, h: h, fresh: fresh)
            } else if let frame = snap.frameBytes {
                pages[slot.page].write(frame, x: slot.x, y: slot.y, w: w, h: h, fresh: fresh)
            } else if let buf = snap.rgbaBuffer {
                pages[slot.page].writeRGBA(buf.bytes, slot: slot.rect, changed: snap.dirtyRects(since: previous), fresh: fresh)
            }
        }
        slots[key] = slot
        let placed = PlacedImage(rect: slot.rect, page: slot.page, premultiplied: mip != nil, gamut: snap.gamut, opaque: snap.opaque)
        let held = snap.animated ? nil : Held(
            id: pixels.id, level: key.level, generation: snap.generation, limit: sideCap, placed: placed
        )
        return (placed, snap.nextDeadline, held)
    }

    private mutating func removeBudgetSlot(_ key: SlotKey) {
        guard let old = removeSlot(key: key) else { return }
        if old.touched {
            deferredThisFrame.append((old.page, old.x, old.y, old.w))
        } else {
            pages[old.page].freeRect(x: old.x, y: old.y, w: old.w)
            if pages[old.page].liveSlots == 0 && !pagePinned(old.page) && !pages[old.page].isTailPage {
                emptyPage(old.page)
            }
        }
    }

    private mutating func allocateTail(_ mip: ImageTailMip) -> (Int, UInt32, UInt32)? {
        for index in pages.indices where pages[index].tailMeta == mip.meta {
            if let (x, y) = pages[index].allocateTail(w: mip.width, h: mip.height) {
                return (index, x, y)
            }
        }
        var page = ImagePage(tail: mip.meta, retainCPU: backing == .cpu)
        guard let (x, y) = page.allocateTail(w: mip.width, h: mip.height) else { return nil }
        return (installPage(page), x, y)
    }

    private mutating func insertTail(_ mip: ImageTailMip, sample: PixelsPresentation, pixels: Pixels) {
        let key = SlotKey(pixelsID: pixels.id, level: mip.level)
        if let current = slots[key], current.generation == mip.generation,
           pages[current.page].tailMeta == mip.meta, !pages[current.page].isSharedTailPage { return }
        removeBudgetSlot(key)
        guard let (index, x, y) = allocateTail(mip) else { return }
        var slot = Slot(
            page: index, x: x, y: y, w: mip.width, h: mip.height, generation: mip.generation,
            frameIndex: 0, livePixels: pixels, lastFrame: frameCounter, gamut: mip.gamut
        )
        if let owner = sample.gpuOnly, let decoded = sample.still {
            slot.release = UploadReceipt(owner, decoded)
        }
        insertSlot(key: key, slot: slot)
        pages[index].writeTail(mip.tile(x: x, y: y))
        copies &+= 1
    }

    private mutating func bindTail(_ tail: PublishedTail, pixels: Pixels) {
        let key = SlotKey(pixelsID: pixels.id, level: tail.level)
        if let current = slots[key], current.generation == tail.generation, current.rect == tail.rect,
           pages[current.page].binds(tail) { return }
        removeBudgetSlot(key)
        let page: Int
        if let i = sharedTailPages[tail.page.binding], pages.indices.contains(i), pages[i].binds(tail) {
            page = i
        } else {
            page = installPage(ImagePage(shared: tail))
            sharedTailPages[tail.page.binding] = page
        }
        let r = tail.rect
        insertSlot(key: key, slot: Slot(page: page, x: r.x, y: r.y, w: r.z, h: r.w,
                                        generation: tail.generation, frameIndex: 0, livePixels: pixels,
                                        lastFrame: frameCounter, gamut: tail.gamut, uploaded: true))
    }

    private mutating func placeBudgeted(
        _ plan: ImageBudgetDraw, sample: PixelsPresentation, pixels: Pixels, limit: UInt32
    ) -> (placed: PlacedImage, nextDeadline: Double?, held: Held?)? {
        if let shared = plan.shared { bindTail(shared, pixels: pixels) }
        if let mip = plan.tail { insertTail(mip, sample: sample, pixels: pixels) }
        if plan.dropHeads {
            for key in bySource[pixels.id] ?? [] {
                if let old = slots[key], pages[old.page].imageTextureSource != nil { removeBudgetSlot(key) }
            }
        }
        if let texture = plan.texture {
            return placeTexture(texture, pixels: pixels, limit: limit)
        }
        let preferred = plan.preferredTail.map { SlotKey(pixelsID: pixels.id, level: $0) }
        func usable(_ key: SlotKey) -> Bool {
            guard key.pixelsID == pixels.id, let slot = slots[key], slot.generation == sample.generation,
                  slot.w <= limit, slot.h <= limit else { return false }
            if let shared = plan.shared { return shared.level == key.level && pages[slot.page].binds(shared) }
            return !pages[slot.page].isSharedTailPage && pages[slot.page].tailMeta == plan.tailMeta
        }
        // A deferred or purged head paints the best available small mip in
        // this frame. It must be re-evaluated when the real upload completes.
        guard let key = preferred.flatMap({ usable($0) ? $0 : nil }) ??
                (bySource[pixels.id] ?? []).filter(usable).min(by: { $0.level < $1.level }),
              let slot = slots[key] else { return nil }
        touch(key)
        let placed = PlacedImage(
            rect: slot.rect, page: slot.page, premultiplied: plan.premultiplied,
            gamut: plan.gamut, linear: plan.linear, opaque: sample.opaque
        )
        let held = key == preferred ? Held(
            id: pixels.id, level: key.level, generation: sample.generation, limit: limit, placed: placed
        ) : nil
        return (placed, nil, held)
    }

    private mutating func placeTexture(
        _ texture: ImageTextureSource, pixels: Pixels, limit: UInt32
    ) -> (placed: PlacedImage, nextDeadline: Double?, held: Held?) {
        let key = SlotKey(pixelsID: pixels.id, level: texture.level)
        let width = texture.size.x, height = texture.size.y
        let index: Int
        if let slot = slots[key], pages[slot.page].imageTextureSource === texture {
            index = slot.page
            touch(key)
        } else {
            let page = ImagePage(texture: texture, retainCPU: backing == .cpu)
            let old = removeSlot(key: key)
            if let old, !old.touched, old.w == width, old.h == height,
               pages[old.page].imageTextureSource != nil, !pagePinned(old.page) {
                // The source changed generations, but the page and its
                // sampling bounds survive. Only this binding needs damage.
                index = old.page
                pages[index] = page
                markPageDirty(index)
            } else {
                if let old {
                    if old.touched {
                        deferredThisFrame.append((old.page, old.x, old.y, old.w))
                    } else {
                        pages[old.page].freeRect(x: old.x, y: old.y, w: old.w)
                        if pages[old.page].liveSlots == 0 && !pagePinned(old.page) { emptyPage(old.page) }
                    }
                }
                index = installPage(page)
            }
            insertSlot(key: key, slot: Slot(
                page: index, x: 0, y: 0, w: width, h: height, generation: texture.generation,
                frameIndex: 0, livePixels: pixels, gamut: texture.gamut
            ))
            touch(key)
            copies &+= 1
        }
        let placed = PlacedImage(rect: SIMD4(0, 0, width, height), page: index,
                                 premultiplied: texture.premultiplied, gamut: texture.gamut, linear: texture.linear, opaque: texture.opaque)
        let held = Held(id: pixels.id, level: texture.level, generation: texture.generation, gpuAllocID: texture.gpuAllocID, limit: limit, placed: placed)
        return (placed, nil, held)
    }

    public func canHold(_ held: Held) -> Bool {
        let key = SlotKey(pixelsID: held.id, level: held.level)
        guard held.limit == ImageAtlasLimits.maxSide(), let slot = slots[key] else { return false }
        return residency.canHold(pages[slot.page], sourceID: held.id, generation: held.generation)
            && (pages[slot.page].imageTextureSource?.gpuAllocID ?? 0) == held.gpuAllocID
            && slot.page == held.placed.page && slot.rect == held.placed.rect
            && slot.generation == held.generation && !slot.relocate && !slot.animated
            && slot.frameIndex == 0 && slot.livePixels?.generation == held.generation
    }

    private mutating func touch(_ key: SlotKey) {
        guard let page = slots[key]?.page else { return }
        slots[key]?.touched = true
        slots[key]?.lastFrame = frameCounter
        recordTouch(key, page: page)
    }

    @discardableResult
    public mutating func hold(_ held: Held) -> Bool {
        guard canHold(held), residency.touchHeld(
            pages[held.placed.page], sourceID: held.id, generation: held.generation
        ) else { return false }
        touch(SlotKey(pixelsID: held.id, level: held.level))
        return true
    }

    @discardableResult
    public mutating func holdAll(_ held: [Held]) -> Bool {
        guard held.allSatisfy(canHold) else { return false }
        for item in held {
            guard residency.touchHeld(
                pages[item.placed.page], sourceID: item.id, generation: item.generation
            ) else { return false }
        }
        for item in held { touch(SlotKey(pixelsID: item.id, level: item.level)) }
        return true
    }

    public var allShownCurrent: Bool {
        shown.allSatisfy { key in
            guard let slot = slots[key] else { return true }
            return (slot.frameIndex == 0 && !slot.relocate && !slot.animated
                && !playback.isAnimated(key.pixelsID) && slot.livePixels?.generation == slot.generation
                && residency.canHold(pages[slot.page], sourceID: key.pixelsID, generation: slot.generation))
        }
    }

    /// Collect all replacements before writing. An incompatible size or format
    /// abandons the entire refresh so the caller can perform a normal placement pass.
    public mutating func tryRefreshShownInPlace() -> [(id: UInt64, generation: UInt64)]? {
        defer { recordStorage() }
        guard deferredThisFrame.isEmpty, deferredPrevFrame.isEmpty else { return nil }
        let limit = ImageAtlasLimits.maxSide()
        var pending: [(SlotKey, UInt64, SharedRGBABuffer)] = []
        for key in shown {
            guard let slot = slots[key] else { continue }
            guard !slot.relocate, slot.frameIndex == 0, !slot.animated,
                  slot.w > 0, slot.h > 0, slot.w <= limit, slot.h <= limit,
                  !playback.isAnimated(key.pixelsID), pages.indices.contains(slot.page),
                  pages[slot.page].isActive, let pixels = slot.livePixels else { return nil }
            if slot.generation == pixels.generation { continue }
            guard key.level == 0, slot.staticRGBA, slot.generation != 0 else { return nil }
            let snap = pixels.snapshot()
            guard snap.width == slot.w, snap.height == slot.h,
                  let buffer = snap.rgbaBuffer, buffer.gamut == slot.gamut,
                  pixelsRGBAByteLen(slot.w, slot.h) == buffer.bytes.count else { return nil }
            pending.append((key, snap.generation, buffer))
        }
        var result: [(UInt64, UInt64)] = []
        result.reserveCapacity(pending.count)
        for (key, generation, buffer) in pending {
            guard var slot = slots[key] else { continue }
            let changed = buffer.history.rects(since: slot.generation, width: slot.w, height: slot.h)
            markPageDirty(slot.page)
            pages[slot.page].writeRGBA(buffer.bytes, slot: slot.rect, changed: changed)
            slot.generation = generation
            slot.uploadRevision = UploadSerial.next()
            slot.lastFrame = frameCounter
            slots[key] = slot
            copies &+= 1
            result.append((key.pixelsID, generation))
        }
        return result
    }

    public var dirtyImages: DirtyImages {
        if dirtyWhole { return .whole }
        var result: [DirtyAtlasRect] = []
        for index in changedPages {
            guard pages.indices.contains(index),
                  pages[index].appendDamage(at: index, to: &result) else { return .whole }
        }
        return result.isEmpty ? .none : .rects(result)
    }

    public func canCopyRowsOnGrow(at index: Int) -> Bool {
        guard pages.indices.contains(index) else { return false }
        let page = pages[index]
        return page.isActive && page.data.isEmpty && !page.fullUpload && page.resized
    }

    public func hasSlot(_ pixels: Pixels, level: Int = 0) -> Bool {
        slots[SlotKey(pixelsID: pixels.id, level: level)] != nil
    }

    public var slotCount: Int { slots.count }


    private mutating func installPage(_ page: ImagePage) -> Int {
        let index: Int
        var free: Int?
        while let candidate = freePages.popLast() {
            if pages.indices.contains(candidate), !pages[candidate].isActive, !pagePinned(candidate) {
                free = candidate
                break
            }
        }
        if let free {
            index = free
            pages[index] = page
        } else {
            index = pages.count
            pages.append(page)
        }
        markPageDirty(index)
        return index
    }

    private mutating func emptyPage(_ index: Int) {
        guard pages.indices.contains(index), pages[index].isActive else { return }
        if let shared = pages[index].sharedTailRef, sharedTailPages[shared.binding] == index {
            sharedTailPages.removeValue(forKey: shared.binding)
        }
        pages[index].empty()
        dirtyWhole = true
        unmanagedPages.remove(index)
        touchedPages.remove(index)
        shownPages.remove(index)
        markPageDirty(index)
        freePages.append(index)
    }

    private mutating func clearIndex() {
        bySource.removeAll()
        byPage.removeAll()
        unmanaged.removeAll()
        unmanagedPages.removeAll()
        touched.removeAll()
        shown.removeAll()
        touchedPages.removeAll()
        shownPages.removeAll()
        checkLater.removeAll()
        releasedPages.removeAll()
        freePages.removeAll()
        residencyCursor = ImageResidency.coordinator.cursor
        budgetedLastFrame = false
        pagesChanged = true
        accountAll = true
    }

    private mutating func recordTouch(_ key: SlotKey, page: Int) {
        touched.insert(key)
        touchedPages.insert(page)
        pages[page].touched = true
    }

    private mutating func finishVisibility() {
        for key in shown where !touched.contains(key) { slots[key]?.shown = false }
        for key in touched {
            slots[key]?.shown = true
            slots[key]?.touched = false
        }
        swap(&shown, &touched)
        touched.removeAll(keepingCapacity: true)
        for page in shownPages where pages.indices.contains(page) && !touchedPages.contains(page) {
            pages[page].shown = false
        }
        for page in touchedPages where pages.indices.contains(page) {
            pages[page].shown = true
            pages[page].touched = false
        }
        swap(&shownPages, &touchedPages)
        touchedPages.removeAll(keepingCapacity: true)
    }

    private mutating func finishBudgeted(frame: UInt64) {
        let coordinator = ImageResidency.coordinator
        var candidates = Set<SlotKey>()
        swap(&checkLater, &candidates)
        if let events = coordinator.changes(since: &residencyCursor, scope: budgetScope) {
            for event in events {
                switch event {
                case .sourceDropped(let source):
                    if let keys = bySource[source] { candidates.formUnion(keys) }
                case .headEvicted(_, let source, let generation):
                    for key in bySource[source] ?? [] {
                        if let slot = slots[key], slot.generation == generation,
                           pages[slot.page].imageTextureSource != nil { candidates.insert(key) }
                    }
                }
            }
        } else {
            // An inactive atlas can miss the bounded residency journal.
            candidates.formUnion(slots.keys)
        }
        if !budgetedLastFrame, frame != 0 { candidates.formUnion(slots.keys) }
        for key in candidates {
            guard let slot = slots[key] else { continue }
            if slot.touched { checkLater.insert(key); continue }
            if unmanaged.contains(key) { continue }
            if slot.livePixels == nil || !residency.keepAtRest(
                pages[slot.page], id: key.pixelsID, generation: slot.generation, shown: false, unseen: false
            ) {
                removeBudgetSlot(key)
            }
        }
        // Ordinary mutable Pixels keep their old shelf grace rules. Their
        // table is disjoint from thousands of inactive, cache-owned stills.
        var stale: [SlotKey] = []
        for key in unmanaged {
            guard let slot = slots[key], !slot.touched else { continue }
            let recent = slot.page == 0
                ? pages[0].isShelf && frame - min(frame, slot.lastFrame) < PAGE0_UNSHOWN_GRACE_FRAMES
                : pages[slot.page].touched
            if !recent || slot.livePixels == nil { stale.append(key) }
        }
        for key in stale { removeBudgetSlot(key) }
        enforceBounds(unmanagedOnly: true)
        if playback.hasAnimations { playback.retain(Set(unmanaged.map(\.pixelsID))) }
        finishVisibility()
        for i in releasedPages where pages.indices.contains(i) && pages[i].liveSlots == 0 && !pagePinned(i) {
            emptyPage(i)
        }
        releasedPages.removeAll(keepingCapacity: true)
        while pages.last?.isActive == false { pages.removeLast() }
        if pages.isEmpty { freePages.removeAll(keepingCapacity: true) }
        if pagesChanged {
            residency.sync(pages)
            pagesChanged = false
        }
    }

    /// Reclaims dropped images everywhere, images on untouched pages above page 0, and oldest
    /// unshown slots past `IMAGE_ATLAS_MAX_SLOTS` / `IMAGE_ATLAS_MAX_BYTES` / `IMAGE_ATLAS_MAX_PAGES`
    /// (`#2115`, `#2124`, `#2191`, `#28bdf95b2`).
    public mutating func endFrame() {
        defer { recordStorage() }
        let frame = frameCounter
        if frameCounter != .max { frameCounter += 1 }
        if !deferredPrevFrame.isEmpty {
            for item in deferredPrevFrame {
                if pages.indices.contains(item.page) {
                    pages[item.page].freeRect(x: item.x, y: item.y, w: item.w)
                    costChanged.insert(item.page)
                    releasedPages.insert(item.page)
                }
            }
            deferredPrevFrame.removeAll(keepingCapacity: true)
        }
        let budgeted = ImageResidency.gpuBudgetActive()
        if budgeted {
            ImageResidency.finishAtlasFrame(atlasID: atlasID, deferUnpinUntilSubmit: gpuDeviceKey != nil)
            finishBudgeted(frame: frame)
            swap(&deferredPrevFrame, &deferredThisFrame)
            budgetedLastFrame = true
            return
        }
        budgetedLastFrame = false
        let firstKept = pages.first?.isShelf == true
        var toRemove: [SlotKey] = []
        for (key, slot) in slots {
            let recent = slot.page == 0
                ? firstKept && frame - min(frame, slot.lastFrame) < PAGE0_UNSHOWN_GRACE_FRAMES
                : pages[slot.page].touched
            let keep = slot.touched || (slot.livePixels != nil && recent)
            if !keep { toRemove.append(key) }
        }
        for key in toRemove {
            if let slot = removeSlot(key: key) {
                pages[slot.page].freeRect(x: slot.x, y: slot.y, w: slot.w)
            }
        }
        enforceBounds()
        retainPlaybackStarts()
        finishVisibility()
        releasedPages.removeAll(keepingCapacity: true)
        let hasDeferred = !deferredThisFrame.isEmpty
        var lastLivePage = -1
        for i in pages.indices {
            let held = hasDeferred && deferredThisFrame.contains(where: { $0.page == i })
            if pages[i].liveSlots == 0 && !held {
                emptyPage(i)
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
                if let s = slots[key], s.page >= IMAGE_ATLAS_MAX_PAGES,
                   pages[s.page].imageTextureSource == nil && !pages[s.page].isTailPage {
                    slots[key]?.relocate = true
                }
            }
        }
        swap(&deferredPrevFrame, &deferredThisFrame)
    }

    /// At rest, forgets unseen images (including page 0), shrinks shelf pages to their remaining rows,
    /// and empties pages left with zero slots.
    public mutating func rest() { _ = restWithMoves() }

    /// Callers holding emitted image draws can use the returned rectangles
    /// to repair their texel references without a new layout or paint.
    @discardableResult
    public mutating func restWithMoves() -> [RelocatedSlot] {
        rest(critical: false, unseen: false)
    }

    /// Retire all draw references when a window no longer presents.
    public mutating func restUnseen() {
        guard ImageResidency.gpuBudgetActive() else { clear(); return }
        _ = rest(critical: false, unseen: true)
    }

    public mutating func onMemoryPressure(critical: Bool, unseen: Bool) {
        guard ImageResidency.gpuBudgetActive() else { return }
        _ = rest(critical: critical, unseen: unseen)
    }

    private mutating func rest(critical: Bool, unseen: Bool) -> [RelocatedSlot] {
        let budgeted = ImageResidency.gpuBudgetActive()
        defer {
            if budgeted { residency.sync(pages) }
            recordStorage()
        }
        for item in deferredPrevFrame {
            if pages.indices.contains(item.page) { pages[item.page].freeRect(x: item.x, y: item.y, w: item.w) }
        }
        for item in deferredThisFrame {
            if pages.indices.contains(item.page) { pages[item.page].freeRect(x: item.x, y: item.y, w: item.w) }
        }
        deferredPrevFrame.removeAll(keepingCapacity: false)
        deferredThisFrame.removeAll(keepingCapacity: false)

        if budgeted { residency.rest(critical: critical, unseen: unseen) }
        var toRemove: [SlotKey] = []
        for (key, slot) in slots {
            let keep = budgeted ? residency.keepAtRest(
                pages[slot.page], id: key.pixelsID, generation: slot.generation, shown: slot.shown, unseen: unseen
            ) : slot.shown
            if !keep || slot.livePixels == nil { toRemove.append(key) }
        }
        for key in toRemove {
            if let slot = removeSlot(key: key) {
                pages[slot.page].freeRect(x: slot.x, y: slot.y, w: slot.w)
            }
        }
        retainPlaybackStarts()
        var moved: [RelocatedSlot] = []
        let candidates = Set(pages.indices.filter {
            pages[$0].isShelf && pages[$0].liveSlots > 0 && pages[$0].shelves.usedRows > IMAGE_PAGE_START_ROWS
        })
        if !unseen, !candidates.isEmpty {
            var byPage: [Int: [SIMD4<UInt32>]] = [:]
            for slot in slots.values where candidates.contains(slot.page) {
                byPage[slot.page, default: []].append(slot.rect)
            }
            var moves: [Int: [SIMD4<UInt32>: SIMD4<UInt32>]] = [:]
            for page in candidates.sorted() {
                let changes = pages[page].compactShelves(at: page, live: byPage[page] ?? [])
                for change in changes { moves[page, default: [:]][change.old] = change.new }
                if !changes.isEmpty { markPageDirty(page) }
                moved += changes
            }
            if !moved.isEmpty {
                dirtyWhole = true
                layoutGen &+= 1
                for key in Array(slots.keys) {
                    guard var slot = slots[key], let replacement = moves[slot.page]?[slot.rect] else { continue }
                    slot.uploadRevision = UploadSerial.next()
                    slot.x = replacement.x
                    slot.y = replacement.y
                    if slot.page < IMAGE_ATLAS_MAX_PAGES { slot.relocate = false }
                    slots[key] = slot
                }
            }
        }
        var lastLivePage = -1
        for i in pages.indices {
            if pages[i].liveSlots == 0 {
                emptyPage(i)
            } else {
                let height = pages[i].height
                pages[i].shrinkToFitRows()
                if height != pages[i].height { markPageDirty(i) }
                lastLivePage = i
            }
        }
        let keepCount = lastLivePage + 1
        if keepCount < pages.count {
            pages.removeLast(pages.count - keepCount)
        }
        shrinkSparseTables()
        return moved
    }

    /// Reclaim idle slots while the renderer is active. Keep dependent GPU
    /// patches resident until their uploads have completed.
    public mutating func trimUnused() {
        let budgeted = ImageResidency.gpuBudgetActive()
        defer {
            if budgeted { residency.sync(pages) }
            recordStorage()
        }
        var lostOwners: Set<Int> = []
        for (key, slot) in slots {
            let managed = budgeted && slot.livePixels != nil && residency.keepAtRest(
                pages[slot.page], id: key.pixelsID, generation: slot.generation, shown: false, unseen: false
            )
            if !slot.shown && !slot.touched && !managed {
                removeSlot(key: key)
                pages[slot.page].freeRect(x: slot.x, y: slot.y, w: slot.w)
            } else if slot.livePixels == nil {
                lostOwners.insert(slot.page)
            }
        }
        if playback.hasAnimations {
            playback.retain(Set(slots.keys.map(\.pixelsID)), trimStreams: false)
        }
        let deferred = Set(deferredPrevFrame.map(\.page) + deferredThisFrame.map(\.page))
        var count = 0
        for index in pages.indices {
            if pages[index].liveSlots == 0 && !deferred.contains(index) {
                emptyPage(index)
            } else {
                count = index + 1
                let needsTexture = pages[index].data.isEmpty && (lostOwners.contains(index)
                    || pages[index].pending.contains(where: \.isPatch))
                if !deferred.contains(index) && !needsTexture {
                    let height = pages[index].height
                    pages[index].shrinkIfOversized()
                    if height != pages[index].height { markPageDirty(index) }
                }
            }
        }
        if count < pages.count { pages.removeLast(pages.count - count) }
        flagSparseHighSlots(deferred: deferred)
        shrinkSparseTables()
    }

    private mutating func flagSparseHighSlots(deferred: Set<Int>) {
        let candidates = pages.indices.prefix(IMAGE_ATLAS_MAX_PAGES).filter {
            pages[$0].isShelf && pages[$0].height >= IMAGE_PAGE_START_ROWS * 2 && pages[$0].liveSlots > 0 && !deferred.contains($0)
        }
        guard !candidates.isEmpty else { return }
        var area = [UInt64](repeating: 0, count: pages.count)
        for slot in slots.values { area[slot.page] += slot.area }
        var cutoffs = [UInt32](repeating: 0, count: pages.count)
        for index in candidates {
            let page = pages[index]
            let used = UInt64(page.shelves.usedRows) * UInt64(page.width)
            let half = page.height / 2
            let live = page.shelves.liveRows
            if used > 0 && area[index] * 4 < used {
                let rows = UInt32(min(UInt64(half), area[index] * 2 / UInt64(page.width)))
                cutoffs[index] = ImagePage.shelfHeight(for: rows)
            } else if page.shelves.usedRows > half, live > 0, live <= half {
                cutoffs[index] = ImagePage.shelfHeight(for: live)
            }
        }
        for (key, slot) in slots {
            let cut = cutoffs[slot.page]
            if cut > 0, slot.y > 0, slot.y + slot.h > cut, slot.livePixels != nil,
               pages[slot.page].shelves.canFit(w: slot.w, h: slot.h, below: min(pages[slot.page].height / 2, slot.y)) {
                slots[key]?.relocate = true
            }
        }
    }

    private mutating func shrinkSparseTables() {
        if pages.capacity > max(4, pages.count * 2) { pages = pages.map { $0 } }
        slots.shrink()
        if deferredPrevFrame.capacity > max(32, deferredPrevFrame.count * 2) {
            deferredPrevFrame = deferredPrevFrame.map { $0 }
        }
        if deferredThisFrame.capacity > max(32, deferredThisFrame.count * 2) {
            deferredThisFrame = deferredThisFrame.map { $0 }
        }
    }

    @discardableResult
    public mutating func clear() -> Bool {
        defer { recordStorage() }
        let had = !pages.isEmpty || !slots.isEmpty
        if had { dirtyWhole = true }
        residency.clear()
        imageUploadReceipt = 0
        playback.clearAll()
        pages.removeAll()
        slots.removeAll()
        sharedTailPages.removeAll()
        clearIndex()
        invalidateUploadEpoch()
        deferredThisFrame.removeAll()
        deferredPrevFrame.removeAll()
        return had
    }

    /// Switches how the atlas stages pixel data (`.gpu` releases all `ImagePage.data` shadow buffers, `#2688`).
    public mutating func setBacking(_ newBacking: Backing) {
        defer { recordStorage() }
        if backing != newBacking { accountAll = true }
        backing = newBacking
        switch newBacking {
        case .gpu:
            for i in pages.indices { releaseCPUPage(i) }
        case .cpu:
            for i in pages.indices where pages[i].isActive && pages[i].data.isEmpty {
                if case .block = pages[i].tailMeta {
                    // Native block slots keep aligned compressed copies. A
                    // fallback reader inflates the current tiles on demand.
                    continue
                }
                if let texture = pages[i].imageTextureSource, !texture.hasCPU {
                    requestTextureReload(i)
                } else {
                    pages[i].data = readPageRGBA(at: i)
                }
            }
        }
    }

    /// Releases all retained `ImagePage.data` CPU shadow buffers and switches to `.gpu` backing (`#2688`).
    public mutating func releaseCpuPages() {
        setBacking(.gpu)
    }

    /// On an established GPU atlas only the pages visited by this upload
    /// can have new CPU copies or receipts. The initial transition still
    /// releases every backing page, including pages absent from the frame.
    public mutating func releaseCpuPages(afterUpload visited: [Int]) {
        guard backing == .gpu else { setBacking(.gpu); return }
        guard !visited.isEmpty else { return }
        for i in visited where pages.indices.contains(i) {
            releaseCPUPage(i)
            costChanged.insert(i)
        }
        recordStorage()
    }

    private mutating func releaseCPUPage(_ i: Int) {
        if pages[i].isActive && pages[i].dirty == nil {
            acknowledgeCPUUploads(page: i)
            if let texture = pages[i].imageTextureSource, texture.isUploaded { texture.markUploaded() }
        }
        if !pages[i].data.isEmpty {
            if pages[i].dirty != nil { pages[i].fullUpload = true }
            pages[i].dropCpuData()
        }
    }

    /// Total CPU heap bytes currently retained in `ImagePage.data` across all pages.
    public func cpuBytes() -> Int {
        pages.reduce(0) { $0 + $1.cpuBytes }
    }

    /// Total logical texture RGBA8 bytes across all active pages.
    public func totalPixelBytes() -> Int {
        pages.reduce(0) { $0 + $1.pixelBytes }
    }

    public func pageNeedsUpload(_ index: Int) -> Bool {
        guard pages.indices.contains(index), pages[index].isActive else { return false }
        let page = pages[index]
        return page.dirty != nil || page.fullUpload || page.resized || !page.pending.isEmpty
    }

    private func canPatch(_ index: Int) -> Bool {
        guard pages.indices.contains(index) else { return false }
        let page = pages[index]
        return page.isActive && page.data.isEmpty && !page.fullUpload && !page.resized && !page.pending.isEmpty
    }

    /// The GPU can keep sampling previously drawn slots during these writes.
    public func pageWritesAllDisjoint(_ index: Int) -> Bool {
        canPatch(index) && pages[index].pending.allSatisfy(\.disjoint)
    }

    /// Inspect without draining. A false result requires replaying the page.
    public func peekPendingWriteRects(_ index: Int, _ out: inout [SIMD4<UInt32>]) -> Bool {
        out.removeAll(keepingCapacity: true)
        guard canPatch(index) else { return false }
        out.append(contentsOf: pages[index].pending.lazy.map(\.rect))
        return true
    }

    /// The page index already excludes unrelated budgeted and unmanaged slots.
    public func pageSlotsCoveredBy(_ index: Int, _ rects: [SIMD4<UInt32>]) -> Bool {
        guard pages.indices.contains(index), pages[index].isActive, !rects.isEmpty else { return false }
        let bounds = SIMD4<UInt32>(0, 0, pages[index].width, pages[index].height)
        for key in byPage[index] ?? [] {
            guard let slot = slots[key], ImageDirtyHistory.contains(bounds, slot.rect) else { continue }
            if !rects.contains(where: { ImageDirtyHistory.contains($0, slot.rect) }) { return false }
        }
        return true
    }

    public func pageUsedRows(_ index: Int) -> UInt32 {
        guard pages.indices.contains(index) else { return 0 }
        return min(pages[index].height, pages[index].shelves.usedRows)
    }

    /// Clears pending upload state on an inactive or oversized page.
    public mutating func clearPageUploads(at index: Int) {
        defer { recordStorage(page: index) }
        guard pages.indices.contains(index) else { return }
        pages[index].clearUploadState()
        pages[index].imageTextureSource?.invalidate()
        for key in byPage[index] ?? [] {
            slots[key]?.release = nil
            slots[key]?.uploaded = false
        }
    }

    /// Drains upload rectangles for active page `index` directly to GPU without requiring a retained CPU shadow buffer.
    public mutating func drainPageUploads(
        at index: Int,
        forceFull: Bool = false,
        upload: (_ x: UInt32, _ y: UInt32, _ width: UInt32, _ height: UInt32, _ rgba: [UInt8]) -> Void
    ) {
        defer { recordStorage(page: index) }
        guard pages.indices.contains(index) else { return }
        if !pages[index].isActive {
            clearPageUploads(at: index)
            return
        }
        let pageW = pages[index].width
        let pageH = pages[index].height
        if pages[index].isTailPage {
            _ = drainTailUploads(at: index, forceFull: forceFull, nativeOK: false, upload)
            return
        }
        if let texture = pages[index].imageTextureSource {
            guard forceFull || pages[index].fullUpload || pages[index].dirty != nil else { return }
            guard texture.hasCPU else { requestTextureReload(index); return }
            let bytes = texture.readRGBA(nativeTransfer: true)
            guard UInt64(bytes.count) == UInt64(pageW) * UInt64(pageH) * 4 else { return }
            upload(0, 0, pageW, pageH, bytes)
            pages[index].clearUploadState()
            if backing == .cpu { texture.noteHandoverUpload() } else { texture.markUploaded() }
            return
        }
        if !pages[index].data.isEmpty {
            let rows: Range<UInt32>?
            if forceFull || pages[index].fullUpload || pages[index].resized {
                pages[index].dirty = nil
                rows = 0..<pageH
            } else {
                rows = pages[index].dirty
                pages[index].dirty = nil
            }
            pages[index].clearUploadState()
            if let rows {
                let rowBytes = Int(pageW) * 4
                let maxY = UInt32(pages[index].data.count / max(1, rowBytes))
                let y0 = rows.lowerBound
                let y1 = min(min(rows.upperBound, pageH), maxY)
                if y1 > y0 {
                    let slice = Array(pages[index].data[(Int(y0) * rowBytes)..<(Int(y1) * rowBytes)])
                    upload(0, y0, pageW, y1 - y0, slice)
                    acknowledgeCPUUploads(page: index, rows: y0..<y1)
                }
            }
            return
        }

        let needFull = forceFull || pages[index].fullUpload || (pages[index].dirty != nil && pages[index].pending.isEmpty)
        let pending = pages[index].pending
        pages[index].clearUploadState()
        var completed: Set<SIMD4<UInt32>> = []

        if needFull {
            for key in byPage[index] ?? [] {
                guard var slot = slots[key],
                      slot.page == index,
                      slot.x + slot.w <= pageW,
                      slot.y + slot.h <= pageH else { continue }
                if pending.contains(where: { $0.x == slot.x && $0.y == slot.y && $0.w == slot.w && $0.h == slot.h }) {
                    continue
                }
                if let (bytes, updatedFrame) = readLiveSlot(slot: slot, level: key.level, notifyFallback: true) {
                    upload(slot.x, slot.y, slot.w, slot.h, bytes)
                    if slot.release != nil { completed.insert(slot.rect) }
                    if let updatedFrame, updatedFrame != slot.frameIndex {
                        slot.uploadRevision = UploadSerial.next()
                        slot.frameIndex = updatedFrame
                        slots[key] = slot
                    }
                } else if let owner = slot.livePixels?.snapshot().gpuOnly, owner.snapshot == nil {
                    slots[key]?.generation = 0
                    owner.requestReload()
                }
            }
        }
        let tracking = !pending.isEmpty && (byPage[index]?.contains { slots[$0]?.release != nil } == true)
        for p in pending {
            if needFull && p.isPatch && !pending.contains(where: { !$0.isPatch && $0.slot == p.slot }) {
                continue
            }
            if p.x + p.w <= pageW && p.y + p.h <= pageH && p.bytes.count == Int(p.w) * Int(p.h) * 4 {
                upload(p.x, p.y, p.w, p.h, p.bytes)
                if tracking && !p.isPatch { completed.insert(p.slot) }
            }
        }
        if !completed.isEmpty { acknowledgeCPUUploads(page: index, finished: completed) }
    }

    /// Acknowledge a complete page that the renderer adopted or uploaded
    /// directly. Only the generation represented by the page can retire.
    public mutating func finishTailUpload(at index: Int, nativeOK: Bool = false) {
        guard pages.indices.contains(index), let meta = pages[index].tailMeta else { return }
        if case .block = meta, !nativeOK {
            let covered = pages[index].tailTiles.values.compactMap {
                $0.canUpload(meta, nativeOK: false) ? $0.rect : nil
            }
            acknowledgeCPUUploads(page: index, finished: Set(covered))
        } else {
            acknowledgeCPUUploads(page: index, rows: 0..<pages[index].height)
        }
    }

    /// Upload aligned ASTC or BC7 tiles, or tightly packed fallback RGBA texels.
    @discardableResult
    public mutating func drainBlockTailUploads(
        at index: Int, forceFull: Bool, nativeOK: Bool,
        _ writeRect: (UInt32, UInt32, UInt32, UInt32, [UInt8]) -> Void
    ) -> Bool {
        guard pages.indices.contains(index), case .block = pages[index].tailMeta else { return false }
        defer { recordStorage(page: index) }
        return drainTailUploads(at: index, forceFull: forceFull, nativeOK: nativeOK, writeRect)
    }

    private mutating func drainTailUploads(
        at index: Int, forceFull: Bool, nativeOK: Bool,
        _ writeRect: (UInt32, UInt32, UInt32, UInt32, [UInt8]) -> Void
    ) -> Bool {
        guard let meta = pages[index].tailMeta else { return false }
        let everything = forceFull || pages[index].fullUpload
        let changes = pages[index].pending
        if !everything && changes.isEmpty && pages[index].dirty == nil { return false }
        let dirty = pages[index].dirty
        var uploaded: Set<SIMD4<UInt32>> = []
        for tile in pages[index].tailTiles.values {
            let r = tile.rect
            if !everything {
                if !changes.isEmpty {
                    guard changes.contains(where: { $0.rect == r }) else { continue }
                } else {
                    guard let dirty, dirty.overlaps(r.y..<(r.y + r.w)) else { continue }
                }
            }
            if nativeOK {
                let native = tile.native(meta)
                writeRect(native.x, native.y, native.width, native.height, native.bytes)
            } else {
                guard let bytes = tile.rgba(meta, nativeTransfer: true) else { continue }
                writeRect(r.x, r.y, r.z, r.w, bytes)
            }
            uploaded.insert(r)
        }
        pages[index].clearUploadState()
        if !uploaded.isEmpty { acknowledgeCPUUploads(page: index, finished: uploaded) }
        return !uploaded.isEmpty
    }

    /// Reconstructs a full tightly packed RGBA8 buffer for active page `index` from live slots & pending writes.
    public func readPageRGBA(at index: Int) -> [UInt8] {
        guard pages.indices.contains(index), pages[index].isActive else { return [] }
        if !pages[index].data.isEmpty { return pages[index].data }
        if let tail = pages[index].readTailRGBA() { return tail }
        if let texture = pages[index].imageTextureSource { return texture.readRGBA(nativeTransfer: false) }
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
        for key in byPage[index] ?? [] {
            guard let slot = slots[key], slot.x + slot.w <= page.width && slot.y + slot.h <= page.height else { continue }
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
        if snap.mips == nil && !notifyFallback { snap.gpuOnly?.requestReload() }
        if let decoded = snap.mips {
            if let stream = decoded.streamMotion {
                if slot.frameIndex == 0 {
                    if let mip = decoded.primaryMips.level(level), mip.width == slot.w, mip.height == slot.h, mip.rgba.count == need {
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
                    let source = mips.map { ImageMipChain(eager: $0, verifiedOpaque: false) } ?? decoded.primaryMips
                    if let mip = source.level(level), mip.width == slot.w, mip.height == slot.h, mip.rgba.count == need {
                        if notifyFallback { stream.notifyAll() }
                        return (Array(mip.rgba), actualFrame)
                    }
                }
                return nil
            } else {
                if let mip = decoded.chain(forFrame: slot.frameIndex)?.level(level), mip.width == slot.w, mip.height == slot.h, mip.rgba.count == need {
                    return (Array(mip.rgba), nil)
                }
                return nil
            }
        } else if let buf = snap.rgbaBuffer, snap.width == slot.w, snap.height == slot.h, buf.bytes.count == need {
            return (buf.bytes, nil)
        }
        return nil
    }

    private mutating func acknowledgeCPUUploads(
        page index: Int, rows: Range<UInt32>? = nil, finished: Set<SIMD4<UInt32>> = []
    ) {
        let keys = byPage[index] ?? []
        for key in keys {
            guard let slot = slots[key], let receipt = slot.release else { continue }
            let covered = rows.map { $0.lowerBound <= slot.y && slot.y + slot.h <= $0.upperBound } ?? false
            guard slot.uploaded || covered || finished.contains(slot.rect) else { continue }
            slots[key]?.uploaded = true
            if backing == .gpu {
                slots[key]?.release = nil
                receipt.owner.releaseCPU(receipt.snapshot)
            }
        }
    }

    mutating func requestTextureReload(_ index: Int) {
        guard pages.indices.contains(index), let source = pages[index].imageTextureSource,
              !source.hasCPU else { return }
        let key = SlotKey(pixelsID: source.sourceId, level: source.level)
        guard let slot = slots[key], slot.page == index else { return }
        slots[key]?.generation = 0
        if let device = gpuDeviceKey { slot.livePixels?.imageState?.gpu.notePendingReload(device) }
        source.invalidate()
        source.requestReload()
    }

    public mutating func invalidate() {
        if !changedPages.isEmpty || pages.contains(where: \.isActive) { dirtyWhole = true }
        invalidateUploadEpoch()
        for key in slots.keys where slots[key]?.uploaded == true { slots[key]?.uploaded = false }
        for i in pages.indices where pages[i].isActive && !pages[i].isSharedTailPage {
            markPageDirty(i)
            pages[i].imageTextureSource?.invalidate()
            pages[i].resized = false
            pages[i].dirtyRects.removeAll(keepingCapacity: true)
            pages[i].dirtyOverflow = false
            pages[i].fullUpload = true
            pages[i].dirty = 0..<pages[i].height
        }
    }

    /// Identifies the exact placement and decoded frame, without relocking Pixels.
    /// A zero revision is never a valid texture binding.
    public func placedVersion(_ pixels: Pixels, _ placed: PlacedImage) -> SIMD2<UInt64> {
        for level in 0..<16 {
            if let slot = slots[SlotKey(pixelsID: pixels.id, level: level)],
               slot.page == placed.page, slot.rect == placed.rect {
                return SIMD2(pixels.id, slot.uploadRevision)
            }
        }
        return SIMD2(pixels.id, 0)
    }

    private func hasUploadTag(_ slot: Slot) -> Bool {
        guard slot.generation != 0, slot.uploadRevision != 0,
              pages.indices.contains(slot.page), pages[slot.page].isActive else { return false }
        let page = pages[slot.page]
        return UInt64(slot.x) + UInt64(slot.w) <= UInt64(page.width) &&
            UInt64(slot.y) + UInt64(slot.h) <= UInt64(page.height)
    }

    public func collectPageSlotTags(_ page: Int, _ out: inout [SIMD2<UInt64>]) {
        out.removeAll(keepingCapacity: true)
        guard pages.indices.contains(page), pages[page].isActive else { return }
        for key in byPage[page] ?? [] {
            guard let slot = slots[key], hasUploadTag(slot) else { continue }
            out.append(SIMD2(key.pixelsID, slot.uploadRevision))
        }
    }

    /// Walk the table once even when a frame has many dedicated texture pages.
    internal func uploadedSlotTagsByPage() -> [Set<SIMD2<UInt64>>] {
        var result = [Set<SIMD2<UInt64>>](repeating: [], count: pages.count)
        for (key, slot) in slots where hasUploadTag(slot) {
            result[slot.page].insert(SIMD2(key.pixelsID, slot.uploadRevision))
        }
        return result
    }

    private mutating func insertSlot(key: SlotKey, slot: Slot) {
        var slot = slot
        if slot.generation != 0 { slot.uploadRevision = UploadSerial.next() }
        if slots[key] != nil { removeSlot(key: key) }
        pages[slot.page].liveSlots += 1
        slots[key] = slot
        bySource[key.pixelsID, default: []].insert(key)
        byPage[slot.page, default: []].insert(key)
        if !pages[slot.page].isTailPage, pages[slot.page].imageTextureSource == nil {
            unmanaged.insert(key)
            unmanagedPages.insert(slot.page)
        }
        markPageDirty(slot.page)
    }

    @discardableResult
    private mutating func removeSlot(key: SlotKey) -> Slot? {
        guard let old = slots.removeValue(forKey: key) else { return nil }
        pages[old.page].liveSlots -= 1
        if pages[old.page].liveSlots == 0 { releasedPages.insert(old.page) }
        bySource[key.pixelsID]?.remove(key)
        if bySource[key.pixelsID]?.isEmpty == true { bySource.removeValue(forKey: key.pixelsID) }
        byPage[old.page]?.remove(key)
        if byPage[old.page]?.isEmpty == true { byPage.removeValue(forKey: old.page) }
        unmanaged.remove(key)
        touched.remove(key)
        shown.remove(key)
        checkLater.remove(key)
        markPageDirty(old.page)
        return old
    }

    private mutating func dropPageSlots(_ pageIdx: Int) {
        dirtyWhole = true
        for key in byPage[pageIdx] ?? [] { removeSlot(key: key) }
    }

    private mutating func retainPlaybackStarts() {
        guard playback.hasAnimations else { return }
        let liveIDs = Set(bySource.keys)
        playback.retain(liveIDs)
    }

    private func pagePinned(_ page: Int) -> Bool {
        deferredThisFrame.contains { $0.page == page }
    }

    private mutating func enforceBounds(unmanagedOnly: Bool = false) {
        func included(_ page: ImagePage) -> Bool {
            !unmanagedOnly || (page.imageTextureSource == nil && !page.isTailPage)
        }
        var bytes = 0
        var active = 0
        if unmanagedOnly {
            for index in unmanagedPages where pages.indices.contains(index) && pages[index].isActive {
                bytes += pages[index].pixelBytes
                active += 1
            }
        } else {
            for page in pages where page.isActive { bytes += page.pixelBytes; active += 1 }
        }
        var count = unmanagedOnly ? unmanaged.count : slots.count
        func over() -> Bool {
            count > IMAGE_ATLAS_MAX_SLOTS || bytes > IMAGE_ATLAS_MAX_BYTES || active > IMAGE_ATLAS_MAX_PAGES
        }
        guard over() else { return }
        let candidates = unmanagedOnly ? Array(unmanaged) : Array(slots.keys)
        let evictable = candidates.filter { slots[$0]?.touched == false }.sorted { a, b in
            let first = slots[a]!.lastFrame, second = slots[b]!.lastFrame
            if first != second { return first < second }
            if a.pixelsID != b.pixelsID { return a.pixelsID < b.pixelsID }
            return a.level < b.level
        }
        for key in evictable {
            guard over() else { break }
            if let s = removeSlot(key: key) {
                count -= 1
                pages[s.page].freeRect(x: s.x, y: s.y, w: s.w)
                if !pagePinned(s.page) && pages[s.page].liveSlots == 0 {
                    bytes -= pages[s.page].pixelBytes
                    active -= pages[s.page].isActive ? 1 : 0
                    emptyPage(s.page)
                }
            }
        }
        if bytes > IMAGE_ATLAS_MAX_BYTES {
            for i in pages.indices where included(pages[i]) {
                let height = pages[i].height
                pages[i].shrinkToFitRows()
                if height != pages[i].height { markPageDirty(i) }
            }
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
        let budgeted = ImageResidency.gpuBudgetActive()
        for i in 0..<limit where !pages[i].shown && !pages[i].touched && !pagePinned(i) {
            if budgeted && (pages[i].isTailPage || pages[i].imageTextureSource != nil) { continue }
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
