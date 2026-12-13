import Foundation
import RuneRef
import RunePerf
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Image URL Fetch, Selection, SVG Rasterization & Single-Flight Cache (`rune::image::from_url`, `rune-image/src/lib.rs`)

/// Decoded or rasterizable image payload returned by a URL loader (`from_url::Fetched`).
public enum FetchedImage: Sendable, Equatable {
    case rgba(width: UInt32, height: UInt32, data: Data)
    case svg(Data)
}

/// Invalid straight RGBA8 input leaves the existing picture and outstanding decode ticket alone.
public enum RgbaError: Error, Equatable, CustomStringConvertible {
    case dimensionsTooLarge(width: UInt32, height: UInt32, maxSide: UInt32)
    case byteLengthMismatch(expected: Int, actual: Int)
    case workerStopped

    public var description: String {
        switch self {
        case let .dimensionsTooLarge(width, height, maxSide):
            return "RGBA dimensions \(width)x\(height) exceed maximum side of \(maxSide) px"
        case let .byteLengthMismatch(expected, actual):
            return "RGBA byte length \(actual) does not match expected \(expected) bytes"
        case .workerStopped:
            return "image worker stopped"
        }
    }
}

/// Error from URL image validation, fetching, or decoding, always prefixed with the URL (`from_url::ImageError`).
public struct ImageLoadError: Error, Equatable, CustomStringConvertible, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public init(_ error: RgbaError) {
        self.message = error.description
    }

    public var description: String { message }
}

/// Shared decode state retained by both `CachedImage` and its `Pixels` (`rune::image::State`).
public final class CachedImageState: @unchecked Sendable {
    public let id: ImageId
    private let lock = NSCondition()
    // CPU completion can precede display readiness by an entire device lifetime.
    private var settled = false
    private var ready = false
    private var publishingTail = false
    private var tailParked = false

    /// A CPU waiter can clear the budget immediately after returning. Do
    /// not release it until that operation can find this weak upload ticket.
    func didParkTail() {
        lock.withLock {
            tailParked = true
            lock.broadcast()
        }
    }
    private struct Follower { weak var pixels: Pixels? }
    private var followers: [Follower] = []
    private var following: CachedImage?
    private var decodedImage: DecodedImage?
    private var releasable: GpuOnlyImage?
    private var reloadSource: ImageDecodeInput?
    private var uploadWake: @Sendable () -> Void = {}
    let gpu = GpuResidentSlot()

    func configureUpload(input: ImageDecodeInput?, wake: @escaping @Sendable () -> Void) {
        lock.withLock {
            uploadWake = wake
            reloadSource = input?.gpuReloadSource
        }
    }

    func notifyUploader() {
        let wake = lock.withLock { uploadWake }
        wake()
    }

    var gpuOnly: GpuOnlyImage? { lock.withLock { releasable } }

    func uploadSnapshot() -> (DecodedImage?, GpuOnlyImage?) {
        lock.withLock { (decodedImage ?? releasable?.snapshot, releasable) }
    }
    private var failure: DecodeFailure?

    init(id: ImageId) {
        self.id = id
    }

    var error: ImageLoadError? {
        lock.lock()
        defer { lock.unlock() }
        return failure?.error
    }

    var isNotFound: Bool {
        lock.lock()
        defer { lock.unlock() }
        return failure?.isNotFound ?? false
    }

    var isReady: Bool { lock.withLock { ready } }
    var isDecoded: Bool { lock.withLock { settled } }

    var decoded: DecodedImage? {
        lock.lock()
        defer { lock.unlock() }
        return decodedImage ?? releasable?.snapshot
    }

    private var cancelPending: (@Sendable () -> Void)?

    deinit { cancelPending?() }

    /// Install a cancellation callback only while the decode is wanted. Cancellation
    /// can synchronously finish a URL task, so it always happens outside the state lock.
    func onAbandon(_ cancel: @escaping @Sendable () -> Void) {
        lock.lock()
        let ready = settled
        if !ready { cancelPending = cancel }
        lock.unlock()
        if ready { cancel() }
    }

    /// Publish mip zero before settling the image. A stale completion racing a
    /// hot reload must not change the backing pixels or signal another redraw.
    @discardableResult
    func resolve(with result: Result<DecodedImage, DecodeFailure>, into pixels: Pixels) -> Bool {
        publish(result, into: pixels, reload: false)
    }

    @discardableResult
    func resolve(with result: Result<DecodedImage, ImageLoadError>, into pixels: Pixels) -> Bool {
        resolve(with: result.mapError { DecodeFailure($0) }, into: pixels)
    }

    /// On reload failure, keep the old pixels visible.
    func reload(with result: Result<DecodedImage, DecodeFailure>, into pixels: Pixels) {
        _ = publish(result, into: pixels, reload: true)
    }

    /// A worker upgrades a weak reference for publication only. Callers
    /// waiting for readiness may immediately release the last mounted copy.
    func resolveFromWorker(_ result: Result<DecodedImage, DecodeFailure>, into pixels: consuming Pixels) -> Bool {
        publish(result, into: consume pixels, reload: false, onWorker: true)
    }

    /// A budgeted inline decode must first win cache insertion. Its uploader
    /// is scheduled after that admission and never runs on the calling thread.
    func resolveForCache(_ result: Result<DecodedImage, DecodeFailure>, into pixels: Pixels) -> Bool {
        publish(result, into: pixels, reload: false, cache: true)
    }

    private func publish(_ result: Result<DecodedImage, DecodeFailure>, into pixels: consuming Pixels,
                         reload: Bool, onWorker: Bool = false, cache: Bool = false) -> Bool {
        lock.lock()
        guard !publishingTail, reload || (!settled && following == nil) else {
            lock.unlock()
            return false
        }
        let cancel = cancelPending
        cancelPending = nil
        let previous = (decodedImage, releasable, following)
        following = nil
        switch result {
        case .success(let decoded):
            if let reloadSource, !decoded.isAnimated, decoded.mipCount > 0 {
                let owner = GpuOnlyImage(decoded: decoded, source: reloadSource, state: self,
                                          pixels: copy pixels, wake: uploadWake)
                releasable = owner
                decodedImage = nil
                pixels.storeDecodedWithoutNotifying(decoded, gpuOnly: owner)
            } else {
                releasable = nil
                decodedImage = decoded
                pixels.storeDecodedWithoutNotifying(decoded)
            }
            failure = nil
        case .failure(let err):
            failure = err
        }
        var deferTail = false
        #if !os(WASI)
        if (onWorker || cache), case .success(let decoded) = result,
           !decoded.isAnimated, decoded.mipCount > 0 {
            deferTail = ImageResidency.gpuBudgetActive()
        }
        #endif
        let notifications: (() -> Void)?
        if case .success = result, !deferTail { notifications = pixels.completionNotifications() }
        else { notifications = nil }
        weak let uploadTarget = copy pixels
        let attached = followers
        if !deferTail { followers = [] }
        // Drop the worker's pixel lease before releasing any caller waiting
        // for the CPU result. A wake can synchronously tear down the window.
        _ = consume pixels
        settled = true
        ready = !deferTail
        lock.broadcast()
        lock.unlock()
        if reload { cancel?() }
        withExtendedLifetime((cancel, previous)) {}
        for item in attached { copyToFollower(item) }
        if deferTail {
            if onWorker, let uploadTarget {
                ImageUploaders.shared.publishOnWorker(consume uploadTarget)
            }
            return false
        }
        notifications?()
        if case .success = result, gpu.warmRequested, let uploadTarget {
            dispatchGpuUpload(pixels: uploadTarget, targetDevice: nil)
        }
        return true
    }

    /// Called from a decoder turn, or directly when the budget is removed.
    /// False means the bytes are ready but no device accepted the tail yet.
    func publishPendingTail(into pixels: consuming Pixels, forceCPU: Bool) -> Bool {
        lock.lock()
        guard settled, !ready, !publishingTail else {
            lock.unlock()
            return true
        }
        publishingTail = true
        let owner = releasable
        let decoded = decodedImage ?? owner?.snapshot
        lock.unlock()
        let pending = !forceCPU && ImageResidency.gpuBudgetActive()
        var plan: BudgetDecodePlan?
        if pending, let decoded {
            plan = BudgetDecodePlan(state: self, pixels: copy pixels, decoded: decoded, gpuOnly: owner)
        }
        lock.lock()
        publishingTail = false
        if pending && plan == nil && decoded != nil && ImageResidency.gpuBudgetActive() {
            lock.unlock()
            return false
        }
        let attached = followers
        followers = []
        let notifications = pixels.completionNotifications()
        weak let target = copy pixels
        _ = consume pixels
        ready = true
        lock.broadcast()
        lock.unlock()
        notifications?()
        if let plan { plan.enqueueHeads() }
        else if gpu.warmRequested, let target { dispatchGpuUpload(pixels: target, targetDevice: nil) }
        for item in attached { copyToFollower(item) }
        notifyUploader()
        return true
    }

    /// Followers hold their canonical handle, while the reverse edge is weak.
    /// This preserves the mip alias when only a late request remains mounted.
    fileprivate func attach(_ follower: CachedImage, to owner: CachedImage) {
        let admitted = follower.state.lock.withLock {
            guard !follower.state.settled, follower.state.following == nil else { return false }
            follower.state.following = owner
            return true
        }
        guard admitted else { return }
        let entry = Follower(pixels: follower.pixels)
        let decoded = lock.withLock {
            if !ready { followers.append(entry) }
            return settled
        }
        if decoded { copyToFollower(entry) }
    }

    private func copyToFollower(_ entry: Follower) {
        guard let target = entry.pixels, let state = target.imageState else { return }
        let (image, owner, error, usable) = lock.withLock {
            (decodedImage, releasable, failure, ready)
        }
        let tails = usable ? gpu.liveTails() : []
        state.lock.lock()
        guard state.following?.state === self && !state.ready else {
            state.lock.unlock()
            return
        }
        let newlyDecoded = !state.settled
        if newlyDecoded {
            if let owner {
                owner.attachFollower(target)
            } else if let image {
                target.storeDecodedWithoutNotifying(image)
            }
            state.decodedImage = image
            state.releasable = owner
            state.failure = error
            state.reloadSource = nil
            state.settled = true
        }
        if usable {
            for tail in tails {
                if let shared = tail.copy(generation: target.generation) {
                    _ = state.gpu.published.publish(shared)
                }
            }
            state.ready = true
        }
        state.lock.broadcast()
        state.lock.unlock()
        guard usable else {
            if newlyDecoded && error == nil && ImageUploaders.shared.live(device: nil).isEmpty {
                target.notifyAll()
            }
            return
        }
        if error == nil {
            target.notifyAll()
            if state.gpu.warmRequested { state.dispatchGpuUpload(pixels: target, targetDevice: nil) }
        }
        state.notifyUploader()
    }

    func wait(timeout: TimeInterval) -> Result<(UInt32, UInt32), ImageLoadError> {
        lock.lock()
        defer { lock.unlock() }
        func currentResult() -> Result<(UInt32, UInt32), ImageLoadError>? {
            guard settled else { return nil }
            if let size = releasable?.meta.size { return .success((size.x, size.y)) }
            if let decoded = decodedImage {
                return .success((decoded.width, decoded.height))
            }
            if let failure {
                return .failure(failure.error)
            }
            return .failure(ImageLoadError("image decode failed"))
        }
        #if os(WASI)
        // A synchronous wait would prevent the reactor from delivering the image.
        return currentResult() ?? .failure(ImageLoadError("image is pending on the browser event loop"))
        #else
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if ready, let result = currentResult() { return result }
            if settled {
                // CPU-only clients can read the decoded bytes before a device
                // exists. While a device is live, wait for actual publication.
                lock.unlock()
                let live = !ImageUploaders.shared.live(device: nil).isEmpty
                lock.lock()
                if ready || (!live && (tailParked || following != nil)), let result = currentResult() { return result }
            }
            let now = Date()
            guard now < deadline else { return .failure(ImageLoadError("timed out waiting for image")) }
            _ = lock.wait(until: settled ? min(deadline, now.addingTimeInterval(0.005)) : deadline)
        }
        #endif
    }
}

/// Shared handle to an asynchronous or immediate cached image load (`rune::Image`).
public final class CachedImage: @unchecked Sendable {
    public let id: ImageId
    public let pixels: Pixels
    public let state: CachedImageState

    init(id: ImageId, pixels: Pixels, state: CachedImageState? = nil) {
        self.id = id
        self.pixels = pixels
        let resolvedState = state ?? CachedImageState(id: id)
        self.state = resolvedState
        if state == nil { pixels.cacheRetainOwner = resolvedState }
    }

    public var size: (width: UInt32, height: UInt32)? {
        if let owner = state.gpuOnly {
            let size = owner.meta.size
            return (size.x, size.y)
        }
        if let decoded = state.decoded, decoded.mipCount > 0 {
            return (decoded.width, decoded.height)
        }
        let size = pixels.size
        guard size.width > 0, size.height > 0 else { return nil }
        return size
    }

    /// Intrinsic logical dimensions in CSS pixels `(width, height)`, independent of raster supersampling (`Image::intrinsic_size`, `#1951`).
    public var intrinsicSize: (width: Float, height: Float)? {
        if let meta = state.gpuOnly?.meta {
            return meta.intrinsicSize ?? (Float(meta.size.x), Float(meta.size.y))
        }
        guard let decoded = state.decoded else { return nil }
        if decoded.isBlocks { return (Float(decoded.width), Float(decoded.height)) }
        if let intrinsic = decoded.intrinsicSize {
            return intrinsic
        }
        guard let mip = decoded.primaryMips.first else { return nil }
        return (Float(mip.width), Float(mip.height))
    }

    /// CPU bytes retained by this decoded image (mip chains + animation frames, `0` while pending or failed, `#2785`).
    public var decodedBytes: Int {
        state.decoded?.decodedBytes ?? 0
    }

    /// True when this image finished decoding as an animation with more than one frame (`#2785`).
    public var isAnimated: Bool {
        state.decoded?.isAnimated ?? false
    }

    /// The number of playable frames, including a still image as one frame.
    public var frameCount: Int {
        if state.gpuOnly != nil { return 1 }
        guard let decoded = state.decoded else { return 0 }
        return decoded.effectiveFrameEnds?.count ?? (decoded.mipCount == 0 ? 0 : 1)
    }

    /// End times in seconds for one play, truncated if a streamed decoder discovers an invalid tail.
    public var frameEnds: [Double]? { state.decoded?.effectiveFrameEnds }
    public var duration: Double? { frameEnds?.last }
    public var gamut: ColorGamut { state.decoded?.gamut ?? state.gpuOnly?.meta.gamut ?? .srgb }

    public var blockInfo: BlockUploadInfo? { state.decoded?.blockInfo ?? state.gpuOnly?.meta.block }
    public var isBlocks: Bool { blockInfo != nil }

    public var error: ImageLoadError? { state.error }

    /// True when this image finished resolving and failed specifically because the requested icon or file was not found (`#1979`).
    public var isNotFound: Bool { state.isNotFound }

    /// True after decode and, under a GPU budget, after publication of the
    /// first displayable tail. A failure is also a terminal result.
    public var isReady: Bool { state.isReady }

    func attachFollower(_ follower: CachedImage) { state.attach(follower, to: self) }

    /// Reads the decoded image back as straight-alpha sRGB RGBA8 (`Image::to_rgba`, `#2315`).
    public func toRGBA() -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        state.decoded?.toRGBA()
    }

    /// Borrows mip-0 bytes (or straight RGBA for 2× SVGs downsampled to intrinsic size) for clipboard copy (`Image::with_copy_pixels`).
    public func withCopyPixels<R>(_ body: (CopyPixels) -> R) -> R? {
        state.decoded?.withCopyPixels(body)
    }

    internal func resolve(with result: Result<DecodedImage, ImageLoadError>) {
        state.resolve(with: result, into: pixels)
    }

    internal func resolveFailure(with result: Result<DecodedImage, DecodeFailure>) {
        state.resolve(with: result, into: pixels)
    }

    /// Waits for the image or its timeout. In a browser, a pending handle returns
    /// immediately so the event loop can deliver the result and call the cache's wake closure.
    @discardableResult
    public func wait(timeout: TimeInterval = 5.0) -> Result<(UInt32, UInt32), ImageLoadError> {
        state.wait(timeout: timeout)
    }
}

/// URL, responsive `srcset`, local file, scaled, limited, themed-icon, and HTTP/`URLProtocol` image cache (`rune::ImageCache`).
public final class ImageCache: @unchecked Sendable {
    public typealias RemoteLoader = @Sendable (String, UInt32) async throws -> FetchedImage

    private struct ReloadSource {
        let url: String
        let pixelSize: UInt32
        var scaledLimits: ImageLimits? = nil
        var limits: ImageLimits? = nil
    }

    private struct WeakEntry {
        weak var handle: CachedImage?
        weak var state: CachedImageState?
        weak var pixels: Pixels?
        let source: ReloadSource?
        var live: Bool { state != nil && pixels != nil }
    }

    static let memoryGauge = MemoryGauge.heap("rune.image.caches")
    private let lease = MemoryLease.empty(gauge: ImageCache.memoryGauge)
    private let lock = NSLock()
    private var entries: [ImageId: WeakEntry] = [:]

    /// Level keys may alias a width-keyed request if the worker discovered
    /// a KTX2 header after the cold probe. Keep only identities here, so
    /// these hints never prolong an image's lifetime or duplicate a reload.
    private struct TextureHeaders {
        var header: KTX2Codec.FileHeader
        // Several mounted requests can converge on one mip after a file
        // replacement. Preserve the other live aliases if the first is freed.
        var owners: [ImageId: [ImageId]] = [:]
    }
    private var textureHeaders: [Data: TextureHeaders] = [:]

    private func updateCacheGaugeLocked() {
        let stride = MemoryLayout<(ImageId, WeakEntry)>.stride + 1
        let extra = MemoryLayout<(Data, TextureHeaders)>.stride + 1
        lease.set(Int64(entries.capacity) * Int64(stride) + Int64(textureHeaders.capacity) * Int64(extra))
    }

    private func cachedHeaderLocked(for path: Data) -> KTX2Codec.FileHeader? {
        guard let texture = textureHeaders[path] else { return nil }
        if texture.owners.values.joined().contains(where: { entries[$0]?.live == true }) {
            return texture.header
        }
        textureHeaders.removeValue(forKey: path)
        return nil
    }

    private func rememberHeaderLocked(
        _ header: KTX2Codec.FileHeader, for path: Data, level: ImageId, owner: ImageId,
        replacing: Bool = false
    ) {
        guard entries[owner]?.live == true else { return }
        if textureHeaders[path] == nil { textureHeaders[path] = TextureHeaders(header: header) }
        textureHeaders[path]?.header = header
        // A hot reload preserves a mounted image's identity and requested
        // width. A different base size can move that width to another mip.
        if replacing, let levels = textureHeaders[path]?.owners {
            for (old, owners) in levels where old != level && owners.contains(owner) {
                let others = owners.filter { $0 != owner }
                textureHeaders[path]?.owners[old] = others.isEmpty ? nil : others
            }
        }
        if textureHeaders[path]?.owners[level]?.contains(owner) != true {
            textureHeaders[path]?.owners[level, default: []].append(owner)
        }
        updateCacheGaugeLocked()
    }

    private func registrar(
        path: Data, limits: ImageLimits, state: CachedImageState, probe: ImageId? = nil
    ) -> KTX2Codec.Registrar {
        { [weak self, weak state] header, selected, stage in
            // Startup aliases must exist before the body is read. A failed hot
            // reload, on the other hand, leaves every mounted alias untouched.
            guard let self, let state, (stage == .header) == (probe != nil) else { return nil }
            let level = Self.fileScaledID(path, px: 0, level: selected, limits: limits)
            return self.lock.withLock {
                guard self.entries[state.id]?.state === state else { return nil }
                if probe != nil, let aliases = self.textureHeaders[path]?.owners[level] {
                    for owner in aliases where owner != state.id {
                        if let existing = self.cachedLocked(owner), let follower = self.cachedLocked(state.id) {
                            return KTX2Codec.Follow(canonical: existing, follower: follower)
                        }
                    }
                }
                self.rememberHeaderLocked(header, for: path, level: level, owner: state.id,
                                          replacing: probe != level)
                return nil
            }
        }
    }
    private var insertsSinceSweep = 0
    private var sweeps = 0

    internal var cacheStats: (count: Int, capacity: Int, sweeps: Int, gaugeBytes: Int64) {
        lock.withLock { (entries.count, entries.capacity, sweeps, lease.bytes) }
    }

    private func cachedLocked(_ id: ImageId) -> CachedImage? {
        guard let entry = entries[id] else { return nil }
        if let handle = entry.handle { return handle }
        guard let state = entry.state, let pixels = entry.pixels else { return nil }
        let handle = CachedImage(id: id, pixels: pixels, state: state)
        entries[id]?.handle = handle
        return handle
    }

    /// Amortize dead-key cleanup over admissions. A live hit never scans the
    /// table, and a large live set costs at most one sweep per eighth of it.
    private func insertLocked(_ image: CachedImage, source: ReloadSource?) {
        insertsSinceSweep += 1
        if insertsSinceSweep >= max(64, entries.count / 8) {
            let dead = entries.compactMap { $0.value.live ? nil : $0.key }
            for id in dead { entries.removeValue(forKey: id) }
            for path in Array(textureHeaders.keys) {
                guard let owners = textureHeaders[path]?.owners else { continue }
                let live = owners.compactMapValues { ids -> [ImageId]? in
                    let alive = ids.filter { entries[$0]?.live == true }
                    return alive.isEmpty ? nil : alive
                }
                if live.isEmpty { textureHeaders.removeValue(forKey: path) }
                else { textureHeaders[path]?.owners = live }
            }
            if textureHeaders.count * 4 < textureHeaders.capacity {
                textureHeaders = Dictionary(uniqueKeysWithValues: textureHeaders.map { ($0.key, $0.value) })
            }
            if entries.capacity > max(256, entries.count * 4) {
                var smaller = Dictionary<ImageId, WeakEntry>(minimumCapacity: max(64, entries.count * 2))
                for (id, entry) in entries { smaller[id] = entry }
                entries = smaller
            }
            insertsSinceSweep = 0
            sweeps &+= 1
        }
        entries[image.id] = WeakEntry(handle: image, state: image.state, pixels: image.pixels, source: source)
        updateCacheGaugeLocked()
    }

    private let wake: @Sendable () -> Void
    #if !os(WASI)
    private let session: URLSession?
    #endif
    private let remoteLoader: RemoteLoader?

    /// Number of live (handle or drawn `Pixels` still retained) entries currently tracked (`image.rs:760`).
    public var liveEntryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.lazy.filter { $0.live }.count
    }

    /// Hot-reloads any live cached image entries backed by `url` on disk, re-decoding and pushing
    /// updated mipmaps into their `Pixels` handles (automatically invalidating `ImageAtlasPacker`,
    /// cached layers, and GPU atlas uploads). Returns the number of reloaded entries or an error
    /// while preserving previously decoded pixels.
    @discardableResult
    public func reloadFile(_ url: URL) -> Result<Int, HotBuildError> {
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        let candidates = lock.withLock {
            entries.values.compactMap { entry -> (key: ReloadSource, state: CachedImageState, pixels: Pixels)? in
                guard let key = entry.source, let state = entry.state, let pixels = entry.pixels else { return nil }
                return (key, state, pixels)
            }
        }
        var reloadedCount = 0
        var firstError: HotBuildError?
        for match in candidates {
            guard case .success(let keyPath) = Self.filePath(for: match.key.url) else { continue }
            let normalized = URL(fileURLWithPath: keyPath).standardizedFileURL.resolvingSymlinksInPath().path
            guard normalized == targetPath else { continue }
            let registration = match.key.scaledLimits.map {
                registrar(path: Data(match.key.url.utf8), limits: $0, state: match.state)
            }
            guard let result = Self.decodeLocalFile(
                url, pixelSize: match.key.pixelSize, scaledLimits: match.key.scaledLimits,
                limits: match.key.limits, register: registration, alive: { true }
            ) else { continue }
            if case .success(let decoded) = result, registration != nil, decoded.blocks == nil {
                // Replacement by a regular raster or vector restores width keys.
                lock.withLock { _ = textureHeaders.removeValue(forKey: Data(match.key.url.utf8)) }
            }
            match.state.reload(with: result, into: match.pixels)
            switch result {
            case .success:
                reloadedCount += 1
            case .failure(let fail):
                if firstError == nil {
                    firstError = HotBuildError(source: "image", file: url.path, message: fail.error.message)
                }
            }
        }

        if reloadedCount > 0 {
            wake()
        }
        if let firstError, reloadedCount == 0 {
            return .failure(firstError)
        }
        return .success(reloadedCount)
    }

    #if os(WASI)
    public init(wake: @escaping @Sendable () -> Void = {}, remoteLoader: RemoteLoader? = nil) {
        self.wake = wake
        self.remoteLoader = remoteLoader
    }
    #else
    /// Creates an image cache with an optional redraw `wake` closure, `URLSession` (for custom
    /// `URLProtocol` testing/HTTP), or injectable `remoteLoader`.
    public init(
        wake: @escaping @Sendable () -> Void = {},
        session: URLSession? = nil,
        remoteLoader: RemoteLoader? = nil
    ) {
        self.wake = wake
        self.session = session
        self.remoteLoader = remoteLoader
    }
    #endif

    /// Parses a native path or `file:` URL, rejecting `http:`/`https:`/`data:` and invalid escapes (`from_url::file_path`).
    public static func filePath(for url: String) -> Result<String, ImageLoadError> {
        let unsafe = ImageLoadError("\(url): UNC and device paths are disallowed")
        guard !url.utf8.contains(0) else { return .failure(unsafe) }
        if let colon = url.firstIndex(of: ":") {
            let prefix = String(url[..<colon])
            let isScheme = prefix.count > 1
                && (prefix.first?.isASCII == true && prefix.first?.isLetter == true)
                && prefix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }
            if isScheme {
                let unsupported = ImageLoadError("\(url): only web or URLSession fetches URLs; on native fetch the bytes and call ImageCache::load")
                guard prefix.lowercased() == "file" else {
                    return .failure(unsupported)
                }
                let restIdx = url.index(after: colon)
                let rest = String(url[restIdx...])
                let rawPath: String
                if rest.hasPrefix("//") {
                    let afterSlashes = String(rest.dropFirst(2))
                    if afterSlashes.lowercased().hasPrefix("localhost/") {
                        rawPath = String(afterSlashes.dropFirst("localhost".count))
                    } else if afterSlashes.lowercased() == "localhost" {
                        rawPath = ""
                    } else {
                        rawPath = afterSlashes
                    }
                } else {
                    rawPath = rest
                }
                guard rawPath.hasPrefix("/") else {
                    return .failure(unsupported)
                }
                guard let decoded = percentDecodeUTF8(rawPath) else {
                    return .failure(ImageLoadError("\(url): not a valid file URL"))
                }
                guard !decoded.utf8.contains(0), !isUNCOrDevicePath(decoded) else { return .failure(unsafe) }
                #if os(Windows)
                let start = Array(decoded.utf8.prefix(3))
                if start.count == 3 && start[0] == 47 && start[2] == 58 &&
                   ((65...90).contains(start[1]) || (97...122).contains(start[1])) {
                    let path = String(decoded.dropFirst())
                    guard !isUNCOrDevicePath(path) else { return .failure(unsafe) }
                    return .success(path)
                }
                #endif
                return .success(decoded)
            }
        }
        guard !isUNCOrDevicePath(url) else { return .failure(unsafe) }
        return .success(url)
    }

    /// Validates, decodes/rasterizes, and builds mipmaps for fetched bytes, prefixing any error with `url` (`from_url::land`).
    public static func land(url: String, fetched: FetchedImage, pixelSize: UInt32) -> Result<DecodedImage, ImageLoadError> {
        landScaled(url: url, fetched: fetched, pixelSize: pixelSize, maxRasterPx: nil)
    }

    /// SVG is rasterized to the requested size. Only the raster payload is downsampled.
    static func landScaled(
        url: String, fetched: FetchedImage, pixelSize: UInt32, maxRasterPx: UInt32?
    ) -> Result<DecodedImage, ImageLoadError> {
        do {
            switch fetched {
            case .rgba(let width, let height, let data):
                if let maxRasterPx, max(width, height) > maxRasterPx {
                    let (w, h, bytes) = try LinearMipGenerator.maybeDownsampleRGBA(
                        width: width, height: height, bytes: Array(data), maxPx: maxRasterPx
                    )
                    return try .success(buildMipDecoded(id: url, width: w, height: h, data: Data(bytes)))
                }
                return try .success(buildMipDecoded(id: url, width: width, height: height, data: data))
            case .svg(let svgData):
                let (w, h, intrinsic, rgba) = try rasterizeSVGWithIntrinsic(svgData, targetMaxSide: max(1, pixelSize), limits: .new())
                return try .success(buildMipDecoded(id: url, width: w, height: h, data: rgba, intrinsicSize: intrinsic))
            }
        } catch let err as ImageLoadError {
            if err.message.hasPrefix("\(url): ") {
                return .failure(err)
            }
            return .failure(ImageLoadError("\(url): \(err.message)"))
        } catch {
            return .failure(ImageLoadError("\(url): \(error.localizedDescription)"))
        }
    }

    /// Returns a shared handle for `(url, sizePt, scale)` (`ImageCache::url`).
    public func url(_ url: String, sizePt: Float, scale: Float) -> CachedImage {
        let px = Self.iconPixels(sizePt: sizePt, scale: scale)
        let id = ImageId.forURL(url, pixelSize: px)
        return request(id: id, url: url, pixelSize: px, srcset: nil)
    }

    /// Selects the narrowest source `>= ceil(sizePt * scale)` (or the widest), sharing handles by chosen file (`ImageCache::url_set`).
    public func urlSet(_ sources: [(String, UInt32)], sizePt: Float, scale: Float) -> CachedImage {
        let mapped = sources.map { ImageURLSet.Source(url: $0.0, widthPixels: $0.1) }
        guard let selection = ImageURLSet.select(sources: mapped, sizePt: sizePt, scale: scale) else {
            return url("", sizePt: sizePt, scale: scale)
        }
        let px = max(1, selection.selected.widthPixels)
        return request(
            id: selection.id,
            url: selection.selected.url,
            pixelSize: px,
            srcset: selection.srcset
        )
    }

    /// Straight-alpha sRGB RGBA8, without a `sourceURLString` (`ImageCache::rgba`).
    public func rgba(width: UInt32, height: UInt32, data: [UInt8]) -> CachedImage {
        let raw = Data(data)
        var payload = Data("rune-rgba8\0".utf8)
        var wLE = width.littleEndian, hLE = height.littleEndian
        withUnsafeBytes(of: &wLE) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &hLE) { payload.append(contentsOf: $0) }
        payload.append(raw)
        let id = ImageId.contentHash(payload)
        return requestDecode(id: id, input: .rgba(width, height, raw))
    }

    /// Populates an existing `Pixels` handle in place with linear-premultiplied mipmaps from straight RGBA8
    /// (`ImageCache::rgba_into`, `#1907`). Latest-wins ordering per `Pixels` handle.
    public func rgbaInto(_ target: Pixels, width: UInt32, height: UInt32, data: [UInt8]) {
        try? tryRGBAInto(target, width: width, height: height, data: data)
    }

    /// Reports validation errors synchronously, before taking a latest-wins ticket.
    public func tryRGBAInto(_ target: Pixels, width: UInt32, height: UInt32, data: [UInt8]) throws(RgbaError) {
        guard width <= IMAGE_MAX_SIDE, height <= IMAGE_MAX_SIDE,
              let expected = pixelsRGBAByteLen(width, height) else {
            throw .dimensionsTooLarge(width: width, height: height, maxSide: IMAGE_MAX_SIDE)
        }
        guard data.count == expected else {
            throw .byteLengthMismatch(expected: expected, actual: data.count)
        }
        if width == 0 || height == 0 {
            target.set(width: width, height: height, rgba: [])
            return
        }
        let ticket = target.advanceTicket()
        let raw = Data(data)
        let input = ImageDecodeInput.rgba(width, height, raw)
        #if !os(WASI)
        if UInt64(width) * UInt64(height) <= INLINE_RGBA_PIXELS {
            ImageDecoderPool.WeakPixelsTarget(target).finish(input.decodeCaught(), ticket: ticket, wake: wake)
            return
        }
        #endif
        let job = ImageDecoderPool.Job(pixels: target, ticket: ticket, input: input, wake: wake)
        #if os(WASI)
        ImageDecoderPool.shared.submit(job)
        #else
        guard ImageDecoderPool.shared.submit(job) else { throw .workerStopped }
        #endif
    }

    /// Encoded image bytes (PNG, JPEG, GIF, WebP, HEIC, AVIF, ... or SVG content, rasterized at
    /// twice its own size), decoded on the decoder threads (`ImageCache::load`).
    public func load(_ bytes: Data) -> CachedImage {
        var payload = Data("rune-encoded\0".utf8)
        payload.append(bytes)
        let id = ImageId.contentHash(payload)
        return requestDecode(id: id, input: .encoded(bytes))
    }

    /// A caller-provided content identity avoids hashing large payloads on each lookup.
    /// Change the key whenever the encoded bytes change. A live hit never evaluates `bytes`.
    public func loadKeyed(_ key: ImageId, bytes: @autoclosure () -> Data) -> CachedImage {
        loadKeyedWithLimits(key, bytes: bytes(), limits: .new())
    }

    public func loadKeyedWithLimits(
        _ key: ImageId, bytes: @autoclosure () -> Data, limits: ImageLimits
    ) -> CachedImage {
        var payload = Data((limits.isDefault ? "rune-keyed\0" : "rune-keyed-limited\0").utf8)
        if !limits.isDefault { Self.appendLimits(&payload, limits) }
        payload.append(contentsOf: key.bytes)
        let id = ImageId.contentHash(payload)
        return requestDecode(id: id, rgbaPixelCount: nil) {
            limits.isDefault ? .encoded(bytes()) : .encodedLimited(bytes(), limits)
        }
    }

    /// Like `load(_:)`, enforcing caller-supplied per-load `ImageLimits` (`ImageCache::load_with_limits`, `#2641`).
    public func loadWithLimits(_ bytes: Data, limits: ImageLimits) -> CachedImage {
        if limits.isDefault {
            return load(bytes)
        }
        var payload = Data("rune-encoded-limited\0".utf8)
        Self.appendLimits(&payload, limits)
        payload.append(bytes)
        let id = ImageId.contentHash(payload)
        return requestDecode(
            id: id,
            input: .encodedLimited(bytes, limits)
        )
    }

    /// Like `load(_:)`, downsampling raster images to fit `sizePt * scale` square (first frame only for animations)
    /// and rasterizing SVGs directly to the target pixel size while preserving `intrinsicSize` (`ImageCache::load_scaled`, `#1951`).
    public func loadScaled(_ bytes: Data, sizePt: Float, scale: Float) -> CachedImage {
        let maxPx = Self.scaledPixels(sizePt: sizePt, scale: scale)
        var payload = Data("rune-encoded-scaled\0".utf8)
        var pxLE = maxPx.littleEndian
        withUnsafeBytes(of: &pxLE) { payload.append(contentsOf: $0) }
        payload.append(bytes)
        let id = ImageId.contentHash(payload)
        return requestDecode(
            id: id,
            input: .encodedScaled(bytes, maxPx)
        )
    }

    /// Like `loadScaled`, enforcing caller-supplied per-load `ImageLimits` (including opt-in `streamAnimationsOver`, `#2641`, `#2789`).
    public func loadScaledWithLimits(_ bytes: Data, sizePt: Float, scale: Float, limits: ImageLimits) -> CachedImage {
        if limits.isDefault {
            return loadScaled(bytes, sizePt: sizePt, scale: scale)
        }
        let maxPx = Self.scaledPixels(sizePt: sizePt, scale: scale)
        var payload = Data("rune-encoded-scaled-limited\0".utf8)
        var pxLE = maxPx.littleEndian
        withUnsafeBytes(of: &pxLE) { payload.append(contentsOf: $0) }
        Self.appendLimits(&payload, limits)
        payload.append(bytes)
        let id = ImageId.contentHash(payload)
        return requestDecode(
            id: id,
            input: .encodedScaledLimited(bytes, maxPx, limits)
        )
    }

    /// SVG or SVGZ bytes rasterized to fit `sizePt` points square at `scale` (`ImageCache::svg`).
    public func svg(_ bytes: Data, sizePt: Float, scale: Float) -> CachedImage {
        let px = Self.iconPixels(sizePt: sizePt, scale: scale)
        var payload = Data("rune-svg\0".utf8)
        var pxLE = px.littleEndian
        withUnsafeBytes(of: &pxLE) { payload.append(contentsOf: $0) }
        payload.append(bytes)
        let id = ImageId.contentHash(payload)
        return requestDecode(
            id: id,
            input: .svg(bytes, px)
        )
    }

    /// Bytes with a MIME type: `image/svg+xml` rasterizes like `svg`, anything else decodes like `load` (`ImageCache::load_mime`).
    public func loadMime(_ bytes: Data, mime: String, sizePt: Float, scale: Float) -> CachedImage {
        let essence = mime.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
        if essence.caseInsensitiveCompare("image/svg+xml") == .orderedSame {
            return svg(bytes, sizePt: sizePt, scale: scale)
        }
        return load(bytes)
    }

    /// Local files keep their existing path identity. Browser-side file APIs also
    /// accept URLs, whose authority, query and escaped bytes are part of the fetch.
    static func fileSource(_ url: URL) -> String {
        url.isFileURL ? url.path : url.absoluteString
    }

    /// Loads an image file off-thread, distinguishing missing files via `CachedImage.isNotFound` (`ImageCache::file`).
    public func file(_ path: URL, sizePt: Float, scale: Float) -> CachedImage {
        let px = Self.iconPixels(sizePt: sizePt, scale: scale)
        var payload = Data("rune-file\0".utf8)
        payload.append(Data(Self.fileSource(path).utf8))
        payload.append(0)
        var pxLE = px.littleEndian
        withUnsafeBytes(of: &pxLE) { payload.append(contentsOf: $0) }
        let id = ImageId.contentHash(payload)
        return requestDecode(
            id: id,
            input: .file(path, px)
        )
    }

    /// Decode raster files at native size and SVG at the requested pixel side.
    public func fileWithLimits(_ path: URL, sizePt: Float, scale: Float, limits: ImageLimits) -> CachedImage {
        if limits.isDefault { return file(path, sizePt: sizePt, scale: scale) }
        let px = Self.iconPixels(sizePt: sizePt, scale: scale)
        var payload = Data("rune-file-limited\0".utf8)
        payload.append(contentsOf: Self.fileSource(path).utf8)
        payload.append(0)
        withUnsafeBytes(of: px.littleEndian) { payload.append(contentsOf: $0) }
        Self.appendLimits(&payload, limits)
        return requestDecode(id: ImageId.contentHash(payload), input: .fileLimited(path, px, limits))
    }

    /// Fit a raster file inside the requested pixel box, or render SVG directly at that size.
    public func fileScaled(_ path: URL, sizePt: Float, scale: Float) -> CachedImage {
        fileScaledWithLimits(path, sizePt: sizePt, scale: scale, limits: .new())
    }

    /// Scaled files retain their source and output limits for cache lookup and hot reload.
    public func fileScaledWithLimits(_ path: URL, sizePt: Float, scale: Float, limits: ImageLimits) -> CachedImage {
        let px = Self.scaledPixels(sizePt: sizePt, scale: scale)
        let effective: ImageLimits = limits.isDefault ? .new() : limits
        let source = Data(Self.fileSource(path).utf8)
        var header: KTX2Codec.FileHeader?
        #if !os(WASI)
        if path.isFileURL {
            header = lock.withLock { cachedHeaderLocked(for: source) }
        }
        #endif
        let id = Self.fileScaledID(source, px: px, level: header?.startLevel(for: px), limits: effective)
        return requestDecode(id: id, input: .fileScaled(path, px, effective), header: header)
    }

    private static func fileScaledID(_ path: Data, px: UInt32, level: Int?, limits: ImageLimits) -> ImageId {
        let domain: String
        if level != nil {
            domain = limits.isDefault ? "rune-file-scaled-level\0" : "rune-file-scaled-limited-level\0"
        } else {
            domain = limits.isDefault ? "rune-file-scaled\0" : "rune-file-scaled-limited\0"
        }
        var payload = Data(domain.utf8)
        payload.append(path)
        payload.append(0)
        let value = level.map { UInt32($0) } ?? px
        withUnsafeBytes(of: value.littleEndian) { payload.append(contentsOf: $0) }
        if !limits.isDefault { Self.appendLimits(&payload, limits) }
        return ImageId.contentHash(payload)
    }

    /// Looks up a Linux freedesktop themed icon by fallback `names` (`ImageCache::themed_icon`, `#1979`).
    public func themedIcon(names: [String], theme: String? = nil, sizePt: Float, scale: Float) -> CachedImage {
        let (nominalPx, scaleInt, rasterPx) = FreedesktopIconTheme.dims(sizePt: sizePt, scale: scale)
        let id = Self.themedIconId(names: names, theme: theme, nominalPx: nominalPx, scaleInt: scaleInt, rasterPx: rasterPx)
        return requestDecode(
            id: id,
            input: .themedIcon(names: names, theme: theme, nominalPx: nominalPx, scale: scaleInt, rasterPx: rasterPx, dataDirs: nil)
        )
    }

    /// Test helper: `themedIcon` with injected `dataDirs` so freedesktop theme resolution is testable on macOS/Windows.
    internal func themedIconIn(names: [String], theme: String?, sizePt: Float, scale: Float, dataDirs: [URL]) -> CachedImage {
        let (nominalPx, scaleInt, rasterPx) = FreedesktopIconTheme.dims(sizePt: sizePt, scale: scale)
        var payload = Data(Self.themedIconId(names: names, theme: theme, nominalPx: nominalPx, scaleInt: scaleInt, rasterPx: rasterPx).bytes)
        payload.append(Data("\0dirs\0".utf8))
        for d in dataDirs {
            payload.append(Data(d.path.utf8))
            payload.append(0)
        }
        let id = ImageId.contentHash(payload)
        return requestDecode(
            id: id,
            input: .themedIcon(names: names, theme: theme, nominalPx: nominalPx, scale: scaleInt, rasterPx: rasterPx, dataDirs: dataDirs)
        )
    }

    /// Schedule a domain-separated request that has no reloadable file source.
    /// Use caller-keyed precompressed texture levels without decoding RGBA on the UI thread.
    /// The same key identifies the same payload for the lifetime of any returned handle.
    public func blocks(_ key: ImageId, blocks: Blocks) -> CachedImage {
        var payload = Data("rune-blocks\0".utf8)
        payload.append(contentsOf: key.bytes)
        return requestDecode(id: ImageId.contentHash(payload), input: .blocks(blocks))
    }

    public func blocks(_ key: ImageId, _ blocks: Blocks) -> CachedImage {
        self.blocks(key, blocks: blocks)
    }

    internal func request(id: ImageId, input: ImageDecodeInput) -> CachedImage {
        requestDecode(id: id, input: input)
    }

    /// Non-blocking check for tests verifying the cache lock is released before running `wake`.
    internal var isEntriesLockUnlocked: Bool {
        if lock.try() {
            lock.unlock()
            return true
        }
        return false
    }

    private func requestDecode(id: ImageId, input: ImageDecodeInput, header: KTX2Codec.FileHeader? = nil) -> CachedImage {
        let source: ReloadSource?
        switch input {
        case .file(let path, let px):
            source = ReloadSource(url: Self.fileSource(path), pixelSize: px)
        case .fileLimited(let path, let px, let limits):
            source = ReloadSource(url: Self.fileSource(path), pixelSize: px, limits: limits)
        case .blocks:
            return requestDecode(id: id, rgbaPixelCount: nil, immediate: true) { input }
        case .fileScaled(let path, let px, let limits):
            source = ReloadSource(url: Self.fileSource(path), pixelSize: px, scaledLimits: limits)
        default:
            source = nil
        }
        return requestDecode(id: id, source: source, rgbaPixelCount: input.rgbaPixelCount, header: header) { input }
    }

    private func requestDecode(
        id requestedID: ImageId, source: ReloadSource? = nil, rgbaPixelCount: UInt64?, immediate: Bool = false,
        header: KTX2Codec.FileHeader? = nil, makeInput: () -> ImageDecodeInput
    ) -> CachedImage {
        let scaledPath: Data? = source.flatMap { $0.scaledLimits == nil ? nil : Data($0.url.utf8) }
        lock.lock()
        var id = requestedID
        if let scaledPath, header != nil {
            if let aliases = textureHeaders[scaledPath]?.owners[requestedID] {
                for owner in aliases {
                    if let hit = cachedLocked(owner) {
                        lock.unlock()
                        return hit
                    }
                }
            }
            // Never overwrite the live owner of another mip after a reload.
            // Non-colliding requests keep their original level-key identity.
            while entries[id]?.live == true {
                var alternate = Data("rune-file-scaled-level-reload\0".utf8)
                alternate.append(contentsOf: id.bytes)
                id = ImageId.contentHash(alternate)
            }
        } else if let existing = cachedLocked(id) {
            lock.unlock()
            return existing
        }
        let pixels = Pixels()
        if let source { pixels.setSourceURL(source.url) }
        let handle = CachedImage(id: id, pixels: pixels)
        if immediate || rgbaPixelCount.map({ $0 <= INLINE_RGBA_PIXELS }) == true {
            handle.state.configureUpload(input: nil, wake: wake)
            lock.unlock()
            let completed = makeInput().decodeCaught().map { handle.state.resolveForCache($0, into: pixels) } ?? true
            // A concurrent caller may have published the same image while we built its mips.
            lock.lock()
            if let existing = cachedLocked(id) {
                lock.unlock()
                return existing
            }
            insertLocked(handle, source: source)
            lock.unlock()
            if completed { wake() }
            else { ImageUploaders.shared.schedule(pixels) }
            return handle
        }
        insertLocked(handle, source: source)
        if let header, let scaledPath {
            rememberHeaderLocked(header, for: scaledPath, level: requestedID, owner: id)
        }
        lock.unlock()
        var job = ImageDecoderPool.Job(image: handle, input: makeInput(), wake: wake)
        if let scaledPath, let limits = source?.scaledLimits {
            job.register = registrar(path: scaledPath, limits: limits, state: handle.state, probe: requestedID)
        }
        ImageDecoderPool.shared.submit(job)
        return handle
    }

    private static func appendLimits(_ payload: inout Data, _ limits: ImageLimits) {
        var s = limits.effectiveMaxSide.littleEndian
        var p = min(limits.maxPixels, IMAGE_MAX_PIXELS).littleEndian
        var a = limits.effectiveMaxAlloc.littleEndian
        withUnsafeBytes(of: &s) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &p) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &a) { payload.append(contentsOf: $0) }
        var sourceSide = limits.maxSourceSide.littleEndian
        var sourcePixels = limits.maxSourcePixels.littleEndian
        var sourceAlloc = limits.maxSourceAlloc.littleEndian
        withUnsafeBytes(of: &sourceSide) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &sourcePixels) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &sourceAlloc) { payload.append(contentsOf: $0) }
        if let stream = limits.streamAnimationsOver {
            payload.append(1)
            var st = min(stream, IMAGE_MAX_ALLOC).littleEndian
            withUnsafeBytes(of: &st) { payload.append(contentsOf: $0) }
        } else {
            payload.append(0)
        }
        payload.append(limits.firstFrameOnly ? 1 : 0)
        payload.append(limits.mips ? 1 : 0)
        payload.append(limits.gpuOnly ? 1 : 0)
    }

    private static func themedIconId(names: [String], theme: String?, nominalPx: UInt32, scaleInt: UInt32, rasterPx: UInt32) -> ImageId {
        var payload = Data("rune-themed-icon\0".utf8)
        var count = UInt64(names.count).littleEndian
        withUnsafeBytes(of: &count) { payload.append(contentsOf: $0) }
        for n in names {
            payload.append(Data(n.utf8)); payload.append(0)
        }
        if let theme {
            payload.append(1); payload.append(Data(theme.utf8)); payload.append(0)
        } else {
            payload.append(0)
        }
        var nLE = nominalPx.littleEndian, sLE = scaleInt.littleEndian, rLE = rasterPx.littleEndian
        withUnsafeBytes(of: &nLE) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &sLE) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &rLE) { payload.append(contentsOf: $0) }
        return ImageId.contentHash(payload)
    }

    /// Decodes `ImageCache.load*` bytes with optional `maxPx`, `ImageLimits`, and cancellation check.
    static func decodeEncoded(
        _ bytes: Data,
        maxPx: UInt32? = nil,
        limits: ImageLimits = .new(),
        alive: () -> Bool = { true }
    ) -> Result<DecodedImage, DecodeFailure>? {
        guard alive() else { return nil }
        do {
            if isSVGContent(bytes) {
                let (w, h, intrinsic, rgba) = try rasterizeSVGWithIntrinsic(bytes, targetMaxSide: maxPx ?? 0, limits: limits)
                guard alive() else { return nil }
                return try .success(buildMipDecoded(id: "image", width: w, height: h, data: rgba, intrinsicSize: intrinsic, generateMips: limits.mips))
            }
            let stillOnly = (maxPx != nil && limits.streamAnimationsOver == nil)
            let decoded = try DecodedImage.decodeCheckingLiveness(
                data: bytes, id: "image", maxDimension: maxPx.map(Int.init),
                limits: limits, stillOnly: stillOnly, alive: alive
            )
            guard alive() else { return nil }
            guard decoded.isBlocks || limits.fits(width: decoded.width, height: decoded.height, bytesPerPixel: 4) else {
                return .failure(DecodeFailure("image dimensions exceed \(limits.effectiveMaxSide)"))
            }
            return .success(decoded)
        } catch let err as ImageLoadError {
            guard alive() else { return nil }
            return .failure(DecodeFailure(err, isNotFound: false))
        } catch {
            guard alive() else { return nil }
            return .failure(DecodeFailure(String(describing: error), isNotFound: false))
        }
    }

    static func decodeLocalFile(
        _ url: URL, pixelSize: UInt32, scaledLimits: ImageLimits? = nil,
        limits: ImageLimits? = nil, register: KTX2Codec.Registrar? = nil, alive: () -> Bool
    ) -> Result<DecodedImage, DecodeFailure>? {
        guard alive() else { return nil }
        let resolved = url.resolvingSymlinksInPath()
        let budget = scaledLimits ?? limits ?? .new()
        do {
            let maxBytes = max(IMAGE_MAX_ALLOC, scaledLimits?.maxSourceAlloc ?? 0)
            guard let source = try readRegularFileOrTexture(
                url, maxBytes: maxBytes, limits: budget, maxPx: scaledLimits == nil ? nil : pixelSize,
                register: register, alive: alive
            ) else { return nil }
            guard alive() else { return nil }
            let data: Data
            switch source {
            case .image(let decoded): return .success(decoded)
            case .bytes(let bytes): data = bytes
            }
            let ext = url.pathExtension.lowercased()
            let resolvedExt = resolved.pathExtension.lowercased()
            if ext == "svg" || ext == "svgz" || resolvedExt == "svg" || resolvedExt == "svgz" || isSVGContent(data) {
                let (w, h, intrinsic, rgba) = try rasterizeSVGWithIntrinsic(data, targetMaxSide: pixelSize, limits: budget)
                guard alive() else { return nil }
                return try .success(buildMipDecoded(id: url.path, width: w, height: h, data: rgba, intrinsicSize: intrinsic, generateMips: budget.mips))
            }
            return decodeEncoded(data, maxPx: scaledLimits == nil ? nil : pixelSize, limits: budget, alive: alive)
        } catch let failure as DecodeFailure {
            return alive() ? .failure(failure) : nil
        } catch let err as ImageLoadError {
            return .failure(DecodeFailure(err, isNotFound: false))
        } catch {
            return .failure(DecodeFailure("\(url.path): \(error.localizedDescription)", isNotFound: false))
        }
    }

    /// Gzip (SVGZ), or markup after an optional BOM and whitespace (`image.rs` `is_svg`).
    static func isSVGContent(_ bytes: Data) -> Bool {
        if bytes.starts(with: [0x1f, 0x8b]) { return true }
        // Wide XML also belongs to the SVG parser, which accepts UTF-8. It must never
        // fall through to a platform codec with different resource-loading behavior.
        if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) ||
           bytes.starts(with: [0, 0, 0xfe, 0xff]) { return true }
        var body = bytes[...]
        if body.starts(with: [0xef, 0xbb, 0xbf]) { body = body.dropFirst(3) }
        let whitespace: Set<UInt8> = [0x20, 0x09, 0x0a, 0x0c, 0x0d]
        let start = body.drop(while: { whitespace.contains($0) })
        if start.first == UInt8(ascii: "<") { return true }
        guard start.first == 0, let angle = start.firstIndex(where: { $0 != 0 && !whitespace.contains($0) }),
              start[angle] == UInt8(ascii: "<") else { return false }
        return start[start.index(after: angle)...].first == 0
    }

    /// Feeds already-fetched bytes manually for a URL, replacing any pending fetch.
    public func load(url: String, sizePt: Float = 0, scale: Float = 1, fetched: FetchedImage) -> CachedImage {
        let px = Self.iconPixels(sizePt: sizePt, scale: scale)
        let id = ImageId.forURL(url, pixelSize: px)
        let (handle, _) = admitURL(id: id, url: url, pixelSize: px, srcset: nil)
        let decoded = Self.land(url: url, fetched: fetched, pixelSize: px)
        handle.state.reload(with: decoded.mapError { DecodeFailure($0) }, into: handle.pixels)
        wake()
        return handle
    }

    private func admitURL(id: ImageId, url: String, pixelSize: UInt32, srcset: String?) -> (CachedImage, Bool) {
        lock.withLock {
            if let handle = cachedLocked(id) { return (handle, false) }
            let pixels = Pixels()
            pixels.setSourceURL(url)
            if let srcset { pixels.setSourceSet(srcset) }
            let handle = CachedImage(id: id, pixels: pixels)
            handle.state.configureUpload(input: nil, wake: wake)
            insertLocked(handle, source: .init(url: url, pixelSize: pixelSize))
            return (handle, true)
        }
    }

    private func request(id: ImageId, url: String, pixelSize: UInt32, srcset: String?) -> CachedImage {
        let (handle, inserted) = admitURL(id: id, url: url, pixelSize: pixelSize, srcset: srcset)
        guard inserted else { return handle }
        let target = ImageDecoderPool.WeakState(state: handle.state, pixels: handle.pixels)
        let load: @Sendable () -> Void = { [self] in
            guard target.isWanted else { return }
            executeLoad(url: url, pixelSize: pixelSize, target: target)
        }
        #if os(WASI)
        load()
        #else
        ImageDecoderPool.shared.enqueue(load, unavailable: { [wake] in
            if target.isWanted { target.finish(.failure(DecodeFailure("image worker stopped")), wake: wake) }
        })
        #endif
        return handle
    }

    private func executeLoad(url: String, pixelSize: UInt32, target: ImageDecoderPool.WeakState) {
        let finish: @Sendable (Result<DecodedImage, ImageLoadError>) -> Void = { [wake] result in
            target.finish(result.mapError { DecodeFailure($0) }, wake: wake)
        }
        #if os(WASI)
        if BrowserImageCodec.enabled, remoteLoader == nil, !url.lowercased().hasPrefix("file:") {
            BrowserImageCodec.submit(.url(url), name: url, limit: Int(clamping: pixelSize), owner: target, completion: finish)
            return
        }
        #endif
        switch Self.filePath(for: url) {
        case .success(let path):
            let pathURL = URL(fileURLWithPath: path)
            #if os(WASI)
            if BrowserImageCodec.enabled {
                do {
                    let data = try Self.readRegularFile(pathURL)
                    BrowserImageCodec.submit(.bytes(data), name: url,
                        limit: Self.isSVGContent(data) ? Int(clamping: pixelSize) : nil, owner: target, completion: finish)
                } catch {
                    target.finish(.failure(error), wake: wake)
                }
                return
            }
            #endif
            if let decoded = Self.decodeLocalFile(pathURL, pixelSize: pixelSize, alive: { target.isWanted }) {
                target.finish(decoded, wake: wake)
            }
        case .failure(let nativeError):
            // Rejected local files must not fall through to a URLSession or remote loader.
            if url.lowercased().hasPrefix("file:") || url.utf8.contains(0) ||
               ((URL(string: url)?.scheme?.count ?? 0) <= 1 && Self.isUNCOrDevicePath(url)) {
                finish(.failure(nativeError))
                return
            }
            if let remoteLoader {
                let task = Task {
                    do {
                        let fetched = try await remoteLoader(url, pixelSize)
                        guard target.isWanted else { return }
                        finish(Self.land(url: url, fetched: fetched, pixelSize: pixelSize))
                    } catch let err as ImageLoadError {
                        finish(.failure(err))
                    } catch {
                        finish(.failure(ImageLoadError("\(url): \(error.localizedDescription)")))
                    }
                }
                if let state = target.state {
                    state.onAbandon { task.cancel() }
                } else {
                    task.cancel()
                }
                return
            }
            #if !os(WASI)
            if let session, let parsedURL = URL(string: url), let state = target.state {
                let task = session.dataTask(with: parsedURL) { data, response, err in
                    guard target.isWanted else { return }
                    if let err {
                        finish(.failure(ImageLoadError("\(url): \(err.localizedDescription)")))
                    } else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        finish(.failure(ImageLoadError("\(url): HTTP \(http.statusCode)")))
                    } else if let data {
                        do {
                            let decoded = try Self.decodeEncodedOrSVG(url: url, data: data, pixelSize: pixelSize)
                            finish(.success(decoded))
                        } catch let loadErr as ImageLoadError {
                            finish(.failure(loadErr))
                        } catch {
                            finish(.failure(ImageLoadError("\(url): \(error.localizedDescription)")))
                        }
                    } else {
                        finish(.failure(ImageLoadError("\(url): empty response")))
                    }
                }
                state.onAbandon { task.cancel() }
                task.resume()
                return
            }
            #endif
            finish(.failure(nativeError))
        }
    }

    private static func decodeEncodedOrSVG(url: String, data: Data, pixelSize: UInt32) throws -> DecodedImage {
        if data.starts(with: KTX2Codec.signature) {
            do { return try KTX2Codec.decode(data, id: url, maxPx: nil, limits: .new(), alive: { true }) }
            catch { throw ImageLoadError("\(url): \(error)") }
        }
        let pathExtension = (URL(string: url)?.pathExtension ?? "").lowercased()
        if pathExtension == "svg" || pathExtension == "svgz" || isSVGContent(data) {
            switch land(url: url, fetched: .svg(data), pixelSize: pixelSize) {
            case .success(let decoded): return decoded
            case .failure(let err): throw err
            }
        }
        let decoded = try DecodedImage.decode(data: data, id: url, maxDimension: nil)
        guard decoded.width <= IMAGE_MAX_SIDE, decoded.height <= IMAGE_MAX_SIDE else {
            throw ImageLoadError("\(url): image dimensions exceed \(IMAGE_MAX_SIDE)")
        }
        return decoded
    }

    internal static func buildMipDecoded(
        id: String,
        width: UInt32,
        height: UInt32,
        data: Data,
        intrinsicSize: (width: Float, height: Float)? = nil,
        generateMips: Bool = true
    ) throws -> DecodedImage {
        guard width > 0, height > 0 else {
            throw ImageLoadError("image dimensions must be non-zero")
        }
        guard width <= IMAGE_MAX_SIDE, height <= IMAGE_MAX_SIDE else {
            throw ImageLoadError("image side \(max(width, height)) exceeds max \(IMAGE_MAX_SIDE)")
        }
        let needed = Int(width) * Int(height) * 4
        guard data.count == needed else {
            throw ImageLoadError("expected \(needed) RGBA bytes for \(width)x\(height), got \(data.count)")
        }
        return DecodedImage(
            id: id,
            width: width,
            height: height,
            mips: [],
            frames: [AnimatedImageFrame(width: width, height: height, rgba: data, durationSeconds: 0)],
            loopCount: 0,
            intrinsicSize: intrinsicSize,
            generateMips: generateMips
        )
    }

    /// Media thumbnails use the intrinsic viewport and only shrink it to the requested limit.
    static func decodeSVGThumbnail(_ encoded: Data, id: String, maxDimension: Int?, limits: ImageLimits = .new()) throws -> DecodedImage {
        let limit = maxDimension.flatMap { $0 > 0 ? min($0, Int(IMAGE_MAX_SIDE)) : nil } ?? Int(IMAGE_MAX_SIDE)
        let (w, h, intrinsic, rgba) = try rasterizeSVGWithIntrinsic(encoded, targetMaxSide: 0, intrinsicScale: 1, intrinsicLimit: limit, limits: limits)
        return try buildMipDecoded(id: id, width: w, height: h, data: rgba, intrinsicSize: intrinsic, generateMips: limits.mips)
    }

    /// Rasterizes an SVG scaled to fit `px` square (`rune_image::svg_rgba`).
    public static func svgRgba(_ bytes: Data, px: UInt32) throws -> (width: UInt32, height: UInt32, rgba: [UInt8]) {
        let (w, h, _, data) = try rasterizeSVGWithIntrinsic(bytes, targetMaxSide: px, limits: .new())
        return (w, h, Array(data))
    }

    /// Rasterizes an SVG centre-cropped to fill a `px × px` square (`object-fit: cover`),
    /// returning straight-alpha sRGB RGBA8 bytes (`rune::image::svg_rgba_cover`, `#1162`).
    public static func svgRgbaCover(_ bytes: Data, px: UInt32) throws -> [UInt8] {
        guard px >= 1 && px <= ImageSVGSecurity.maxSVGSide else {
            throw ImageLoadError("invalid SVG raster size")
        }
        let root = try SVGRootViewport(bytes)
        let edge = Float(px)
        let scale = edge / min(root.intrinsic.x, root.intrinsic.y)
        let shift = (SIMD2(repeating: edge) - root.intrinsic * scale) / 2
        return try SVGImageRenderer.rasterize(
            root.document, width: Int(px), height: Int(px),
            transform: root.transform(scale: scale, shift: shift), limits: .new()
        )
    }

    /// Compute the same pixel bounds as rasterization without allocating an image.
    internal static func svgPreflightDimensions(_ data: Data, limits: ImageLimits) throws -> (UInt32, UInt32) {
        let bounds = try svgLayout(data, targetMaxSide: 0, limits: limits)
        try SVGImageRenderer.preflight(
            bounds.root.document, width: bounds.width, height: bounds.height, transform: bounds.transform, limits: limits
        )
        return (UInt32(bounds.width), UInt32(bounds.height))
    }

    static func svgLayout(
        _ encoded: Data,
        targetMaxSide: UInt32,
        intrinsicScale: Double = 2,
        intrinsicLimit: Int = Int(ImageSVGSecurity.maxSVGSide),
        limits: ImageLimits = .new()
    ) throws -> (width: Int, height: Int, root: SVGRootViewport, transform: GTransform) {
        let root = try SVGRootViewport(encoded)
        let plan = try svgRasterPlan(
            root.intrinsic, targetMaxSide: targetMaxSide, intrinsicScale: intrinsicScale,
            intrinsicLimit: intrinsicLimit, limits: limits
        )
        return (plan.width, plan.height, root, try root.transform(scale: plan.scale))
    }

    static func svgRasterPlan(
        _ size: SIMD2<Float>,
        targetMaxSide: UInt32,
        intrinsicScale: Double = 2,
        intrinsicLimit: Int = Int(ImageSVGSecurity.maxSVGSide),
        limits: ImageLimits
    ) throws -> (width: Int, height: Int, scale: Float) {
        guard size.x > 0, size.y > 0, size.x.isFinite, size.y.isFinite else {
            throw ImageLoadError("invalid SVG dimensions")
        }
        let longest = max(size.x, size.y)
        let edge = targetMaxSide == 0
            ? min(max((longest * Float(intrinsicScale)).rounded(.up), 1), Float(intrinsicLimit))
            : Float(min(targetMaxSide, ImageSVGSecurity.maxSVGSide))
        let scale = edge / longest
        guard scale.isFinite, edge >= 1, edge <= Float(IMAGE_MAX_SIDE) else {
            throw ImageLoadError("invalid SVG raster size")
        }
        let width = Int(min(edge, max(1, (size.x * scale).rounded())))
        let height = Int(min(edge, max(1, (size.y * scale).rounded())))
        guard limits.fits(width: UInt32(width), height: UInt32(height), bytesPerPixel: 4) else {
            throw ImageLoadError("SVG exceeds decoded pixel budget")
        }
        return (width, height, scale)
    }

    internal static func rasterizeSVGWithIntrinsic(
        _ encoded: Data,
        targetMaxSide: UInt32,
        intrinsicScale: Double = 2,
        intrinsicLimit: Int = Int(ImageSVGSecurity.maxSVGSide),
        limits: ImageLimits = .new()
    ) throws -> (UInt32, UInt32, (width: Float, height: Float), Data) {
        let (outW, outH, root, transform) = try svgLayout(
            encoded, targetMaxSide: targetMaxSide, intrinsicScale: intrinsicScale,
            intrinsicLimit: intrinsicLimit, limits: limits
        )
        let bytes = try SVGImageRenderer.rasterize(
            root.document, width: outW, height: outH, transform: transform, limits: limits
        )
        return (UInt32(outW), UInt32(outH), (root.intrinsic.x, root.intrinsic.y), Data(bytes))
    }

    private static func pxCapped(sizePt: Float, scale: Float, max cap: UInt32) -> UInt32 {
        let px = (sizePt * scale).rounded(.up)
        guard px.isFinite else { return 1 }
        return UInt32(min(max(px, 1.0), Float(cap)))
    }

    private static func iconPixels(sizePt: Float, scale: Float) -> UInt32 {
        pxCapped(sizePt: sizePt, scale: scale, max: 1024)
    }

    private static func scaledPixels(sizePt: Float, scale: Float) -> UInt32 {
        pxCapped(sizePt: sizePt, scale: scale, max: IMAGE_MAX_SIDE)
    }

    private static func percentDecodeUTF8(_ input: String) -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(input.utf8.count)
        let utf8 = Array(input.utf8)
        var i = 0
        while i < utf8.count {
            let b = utf8[i]
            if b == 0x25 {
                guard i + 2 < utf8.count,
                      let hi = hexVal(utf8[i + 1]),
                      let lo = hexVal(utf8[i + 2]) else {
                    return nil
                }
                bytes.append((hi << 4) | lo)
                i += 3
            } else {
                bytes.append(b)
                i += 1
            }
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func hexVal(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30
        case 0x41...0x46: return b - 0x41 + 10
        case 0x61...0x66: return b - 0x61 + 10
        default: return nil
        }
    }
}
