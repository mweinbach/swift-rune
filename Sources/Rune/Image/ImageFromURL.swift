import Foundation
import RuneRef
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Image URL Fetch, Selection, SVG Rasterization & Single-Flight Cache (`rune::image::from_url`, `rune-image/src/lib.rs`)

/// Decoded or rasterizable image payload returned by a URL loader (`from_url::Fetched`).
public enum FetchedImage: Sendable, Equatable {
    case rgba(width: UInt32, height: UInt32, data: Data)
    case svg(Data)
}

/// Error from URL image validation, fetching, or decoding, always prefixed with the URL (`from_url::ImageError`).
public struct ImageLoadError: Error, Equatable, CustomStringConvertible, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Shared decode state retained by both `CachedImage` and its `Pixels` (`rune::image::State`).
public final class CachedImageState: @unchecked Sendable {
    public let id: ImageId
    private let lock = NSCondition()
    private var settled = false
    private var decodedImage: DecodedImage?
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

    var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return settled
    }

    var decoded: DecodedImage? {
        lock.lock()
        defer { lock.unlock() }
        return decodedImage
    }

    /// Publishes decoded pixels BEFORE setting `settled` / waking `wait()` so neither `wait()`
    /// nor `isReady` can observe empty pixels (`#1741`), and wakes subscribers after publishing.
    func resolve(with result: Result<DecodedImage, DecodeFailure>, into pixels: Pixels) {
        var didStoreMips = false
        if case .success(let decoded) = result {
            pixels.storeDecodedWithoutNotifying(decoded)
            didStoreMips = true
        }
        var shouldNotify = false
        lock.lock()
        if !settled {
            switch result {
            case .success(let decoded):
                decodedImage = decoded
                shouldNotify = didStoreMips
            case .failure(let err):
                failure = err
            }
            settled = true
            lock.broadcast()
        }
        lock.unlock()
        if shouldNotify {
            pixels.notifyAll()
        }
    }

    func resolve(with result: Result<DecodedImage, ImageLoadError>, into pixels: Pixels) {
        resolve(with: result.mapError { DecodeFailure($0, isNotFound: false) }, into: pixels)
    }

    /// Hot-reloads decoded pixels in-place, bypassing the one-shot `settled` latch.
    /// On failure, preserves the previously rendered pixels so the UI never flickers blank.
    func reload(with result: Result<DecodedImage, DecodeFailure>, into pixels: Pixels) {
        switch result {
        case .success(let decoded):
            pixels.storeDecodedWithoutNotifying(decoded)
            lock.lock()
            decodedImage = decoded
            failure = nil
            settled = true
            lock.broadcast()
            lock.unlock()
            pixels.notifyAll()
        case .failure(let err):
            lock.lock()
            failure = err
            if !settled {
                settled = true
                lock.broadcast()
            }
            lock.unlock()
        }
    }

    func wait(timeout: TimeInterval) -> Result<(UInt32, UInt32), ImageLoadError> {
        lock.lock()
        defer { lock.unlock() }
        func currentResult() -> Result<(UInt32, UInt32), ImageLoadError>? {
            guard settled else { return nil }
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
            if let res = currentResult() { return res }
            if !lock.wait(until: deadline) {
                return currentResult() ?? .failure(ImageLoadError("timed out waiting for image"))
            }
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
        pixels.cacheRetainOwner = resolvedState
    }

    public var size: (width: UInt32, height: UInt32)? {
        guard let decoded = state.decoded, let mip = decoded.mips.first else {
            let s = pixels.size
            guard s.width > 0, s.height > 0 else { return nil }
            return s
        }
        return (mip.width, mip.height)
    }

    /// Intrinsic logical dimensions in CSS pixels `(width, height)`, independent of raster supersampling (`Image::intrinsic_size`, `#1951`).
    public var intrinsicSize: (width: Float, height: Float)? {
        guard let decoded = state.decoded else { return nil }
        if let intrinsic = decoded.intrinsicSize {
            return intrinsic
        }
        guard let mip = decoded.mips.first else { return nil }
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

    public var error: ImageLoadError? { state.error }

    /// True when this image finished resolving and failed specifically because the requested icon or file was not found (`#1979`).
    public var isNotFound: Bool { state.isNotFound }

    public var isReady: Bool { state.isReady }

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

    private struct CacheKey: Hashable {
        var url: String
        var pixelSize: UInt32
        var srcset: String?
    }

    private struct WeakEntry {
        weak var handle: CachedImage?
        weak var state: CachedImageState?
        weak var pixels: Pixels?
    }

    private let lock = NSLock()
    private var entries: [CacheKey: WeakEntry] = [:]
    private let wake: @Sendable () -> Void
    #if !os(WASI)
    private let session: URLSession?
    #endif
    private let remoteLoader: RemoteLoader?

    /// Number of live (handle or drawn `Pixels` still retained) entries currently tracked (`image.rs:760`).
    public var liveEntryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.filter { $0.state != nil }.count
    }

    /// Hot-reloads any live cached image entries backed by `url` on disk, re-decoding and pushing
    /// updated mipmaps into their `Pixels` handles (automatically invalidating `ImageAtlasPacker`,
    /// cached layers, and GPU atlas uploads). Returns the number of reloaded entries or an error
    /// while preserving previously decoded pixels.
    @discardableResult
    public func reloadFile(_ url: URL) -> Result<Int, HotBuildError> {
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        var matches: [(pixelSize: UInt32, state: CachedImageState, pixels: Pixels)] = []
        lock.lock()
        for (key, entry) in entries {
            guard let state = entry.state, let pixels = entry.pixels else { continue }
            if case .success(let keyPath) = Self.filePath(for: key.url) {
                let normalized = URL(fileURLWithPath: keyPath).standardizedFileURL.resolvingSymlinksInPath().path
                if normalized == targetPath {
                    matches.append((key.pixelSize, state, pixels))
                }
            }
        }
        lock.unlock()

        guard !matches.isEmpty else { return .success(0) }

        var reloadedCount = 0
        var firstError: HotBuildError?
        for match in matches {
            guard let result = Self.decodeLocalFile(url, pixelSize: match.pixelSize, alive: { true }) else {
                continue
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
                return .success(decoded)
            }
        }
        return .success(url)
    }

    /// Validates, decodes/rasterizes, and builds mipmaps for fetched bytes, prefixing any error with `url` (`from_url::land`).
    public static func land(url: String, fetched: FetchedImage, pixelSize: UInt32) -> Result<DecodedImage, ImageLoadError> {
        do {
            switch fetched {
            case .rgba(let width, let height, let data):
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
        return request(key: CacheKey(url: url, pixelSize: px, srcset: nil), id: id, url: url, pixelSize: px, srcset: nil)
    }

    /// Selects the narrowest source `>= ceil(sizePt * scale)` (or the widest), sharing handles by chosen file (`ImageCache::url_set`).
    public func urlSet(_ sources: [(String, UInt32)], sizePt: Float, scale: Float) -> CachedImage {
        let mapped = sources.map { ImageURLSet.Source(url: $0.0, widthPixels: $0.1) }
        guard let selection = ImageURLSet.select(sources: mapped, sizePt: sizePt, scale: scale) else {
            return url("", sizePt: sizePt, scale: scale)
        }
        let px = max(1, selection.selected.widthPixels)
        return request(
            key: CacheKey(url: selection.selected.url, pixelSize: px, srcset: selection.srcset),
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
        let key = CacheKey(url: "rgba:\(width)x\(height):\(Self.hex(id))", pixelSize: max(width, height), srcset: nil)
        return requestDecode(key: key, id: id, input: .rgba(width, height, raw))
    }

    /// Populates an existing `Pixels` handle in place with linear-premultiplied mipmaps from straight RGBA8
    /// (`ImageCache::rgba_into`, `#1907`). Latest-wins ordering per `Pixels` handle.
    public func rgbaInto(_ target: Pixels, width: UInt32, height: UInt32, data: [UInt8]) {
        let (pxCount, ov1) = Int(width).multipliedReportingOverflow(by: Int(height))
        let (expected, ov2) = pxCount.multipliedReportingOverflow(by: 4)
        guard !ov1 && !ov2 && data.count == expected else { return }
        if width == 0 || height == 0 {
            target.set(width: width, height: height, rgba: [])
            return
        }
        guard width <= IMAGE_MAX_SIDE && height <= IMAGE_MAX_SIDE else { return }
        let ticket = target.advanceTicket()
        let raw = Data(data)
        let input = ImageDecodeInput.rgba(width, height, raw)
        #if !os(WASI)
        if UInt64(width) * UInt64(height) <= INLINE_RGBA_PIXELS {
            if case .success(let decoded) = input.decodeCaught(),
               target.storeMipsIfCurrent(ticket: ticket, image: decoded) {
                wake()
            }
            return
        }
        #endif
        ImageDecoderPool.shared.submit(.init(pixels: target, ticket: ticket, input: input, wake: wake))
    }

    /// Encoded image bytes (PNG, JPEG, GIF, WebP, HEIC, AVIF, ... or SVG content, rasterized at
    /// twice its own size), decoded on the decoder threads (`ImageCache::load`).
    public func load(_ bytes: Data) -> CachedImage {
        var payload = Data("rune-encoded\0".utf8)
        payload.append(bytes)
        let id = ImageId.contentHash(payload)
        return requestDecode(key: CacheKey(url: "encoded:\(Self.hex(id))", pixelSize: 0, srcset: nil), id: id, input: .encoded(bytes))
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
            key: CacheKey(url: "encoded-lim:\(Self.hex(id))", pixelSize: 0, srcset: nil),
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
            key: CacheKey(url: "encoded-scaled:\(Self.hex(id))", pixelSize: maxPx, srcset: nil),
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
            key: CacheKey(url: "encoded-scaled-lim:\(Self.hex(id))", pixelSize: maxPx, srcset: nil),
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
            key: CacheKey(url: "svg:\(Self.hex(id))", pixelSize: px, srcset: nil),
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

    /// Loads an image file off-thread, distinguishing missing files via `CachedImage.isNotFound` (`ImageCache::file`).
    public func file(_ path: URL, sizePt: Float, scale: Float) -> CachedImage {
        let px = Self.iconPixels(sizePt: sizePt, scale: scale)
        var payload = Data("rune-file\0".utf8)
        payload.append(Data(path.path.utf8))
        payload.append(0)
        var pxLE = px.littleEndian
        withUnsafeBytes(of: &pxLE) { payload.append(contentsOf: $0) }
        let id = ImageId.contentHash(payload)
        return requestDecode(
            key: CacheKey(url: "file:\(Self.hex(id))", pixelSize: px, srcset: nil),
            id: id,
            input: .file(path, px),
            sourceURL: path.path
        )
    }

    /// Looks up a Linux freedesktop themed icon by fallback `names` (`ImageCache::themed_icon`, `#1979`).
    public func themedIcon(names: [String], theme: String? = nil, sizePt: Float, scale: Float) -> CachedImage {
        let (nominalPx, scaleInt, rasterPx) = FreedesktopIconTheme.dims(sizePt: sizePt, scale: scale)
        let id = Self.themedIconId(names: names, theme: theme, nominalPx: nominalPx, scaleInt: scaleInt, rasterPx: rasterPx)
        return requestDecode(
            key: CacheKey(url: "themed:\(Self.hex(id))", pixelSize: rasterPx, srcset: nil),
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
            key: CacheKey(url: "themed-in:\(Self.hex(id))", pixelSize: rasterPx, srcset: nil),
            id: id,
            input: .themedIcon(names: names, theme: theme, nominalPx: nominalPx, scale: scaleInt, rasterPx: rasterPx, dataDirs: dataDirs)
        )
    }

    /// `ImageCache::request` with an explicit id, for tests that queue a test-only input (`Panic`, `Gated`, `Hook`).
    internal func request(id: ImageId, input: ImageDecodeInput) -> CachedImage {
        requestDecode(key: CacheKey(url: "id:\(Self.hex(id))", pixelSize: 0, srcset: nil), id: id, input: input)
    }

    /// Non-blocking check for tests verifying the cache lock is released before running `wake`.
    internal var isEntriesLockUnlocked: Bool {
        if lock.try() {
            lock.unlock()
            return true
        }
        return false
    }

    private func requestDecode(key: CacheKey, id: ImageId, input: ImageDecodeInput, sourceURL: String? = nil) -> CachedImage {
        lock.lock()
        if let existing = entries[key] {
            if let liveHandle = existing.handle {
                lock.unlock()
                return liveHandle
            }
            if let state = existing.state, let pixels = existing.pixels {
                let reused = CachedImage(id: state.id, pixels: pixels, state: state)
                entries[key] = WeakEntry(handle: reused, state: state, pixels: pixels)
                lock.unlock()
                return reused
            }
        }
        // Small straight RGBA images (<= 64x64) finish synchronously on the caller's thread.
        // Release `lock` BEFORE decoding, resolving, and waking so the cache lock is never held
        // during mip generation or reentrant `wake()` calls (`cache.rs`, upstream `f73a2eaa6`).
        if let count = input.rgbaPixelCount, count <= INLINE_RGBA_PIXELS {
            lock.unlock()
            let pixels = Pixels()
            if let sourceURL { pixels.setSourceURL(sourceURL) }
            let handle = CachedImage(id: id, pixels: pixels)
            if let result = input.decodeCaught() {
                handle.resolveFailure(with: result)
            }
            lock.lock()
            if let existing = entries[key] {
                if let liveHandle = existing.handle {
                    lock.unlock()
                    return liveHandle
                }
                if let state = existing.state, let existingPixels = existing.pixels {
                    let reused = CachedImage(id: state.id, pixels: existingPixels, state: state)
                    entries[key] = WeakEntry(handle: reused, state: state, pixels: existingPixels)
                    lock.unlock()
                    return reused
                }
            }
            entries = entries.filter { $0.value.state != nil }
            entries[key] = WeakEntry(handle: handle, state: handle.state, pixels: pixels)
            lock.unlock()
            wake()
            return handle
        }
        entries = entries.filter { $0.value.state != nil }
        let pixels = Pixels()
        if let sourceURL { pixels.setSourceURL(sourceURL) }
        let handle = CachedImage(id: id, pixels: pixels)
        entries[key] = WeakEntry(handle: handle, state: handle.state, pixels: pixels)
        lock.unlock()
        ImageDecoderPool.shared.submit(.init(image: handle, input: input, wake: wake))
        return handle
    }

    private static func hex(_ id: ImageId) -> String {
        id.bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func appendLimits(_ payload: inout Data, _ limits: ImageLimits) {
        var s = limits.effectiveMaxSide.littleEndian
        var p = min(limits.maxPixels, IMAGE_MAX_PIXELS).littleEndian
        var a = limits.effectiveMaxAlloc.littleEndian
        withUnsafeBytes(of: &s) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &p) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &a) { payload.append(contentsOf: $0) }
        if let stream = limits.streamAnimationsOver {
            payload.append(1)
            var st = min(stream, IMAGE_MAX_ALLOC).littleEndian
            withUnsafeBytes(of: &st) { payload.append(contentsOf: $0) }
        } else {
            payload.append(0)
        }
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
                return try .success(buildMipDecoded(id: "image", width: w, height: h, data: rgba, intrinsicSize: intrinsic))
            }
            let stillOnly = (maxPx != nil && limits.streamAnimationsOver == nil)
            let decoded = try DecodedImage.decode(
                data: bytes,
                id: "image",
                maxDimension: maxPx.map { Int($0) } ?? Int(limits.effectiveMaxSide),
                limits: limits,
                stillOnly: stillOnly
            )
            guard alive() else { return nil }
            guard limits.fits(width: decoded.width, height: decoded.height, bytesPerPixel: 4) else {
                return .failure(DecodeFailure("image dimensions exceed \(limits.effectiveMaxSide)"))
            }
            return .success(decoded)
        } catch let err as ImageLoadError {
            return .failure(DecodeFailure(err, isNotFound: false))
        } catch {
            return .failure(DecodeFailure(String(describing: error), isNotFound: false))
        }
    }

    static func decodeLocalFile(_ url: URL, pixelSize: UInt32, alive: () -> Bool) -> Result<DecodedImage, DecodeFailure>? {
        guard alive() else { return nil }
        let fm = FileManager.default
        let resolved = url.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: resolved.path) else {
            return .failure(.notFound("\(url.path): file not found"))
        }
        do {
            let attrs = try fm.attributesOfItem(atPath: resolved.path)
            guard let fileType = attrs[.type] as? FileAttributeType, fileType == .typeRegular else {
                return .failure(DecodeFailure("\(url.path): not a regular file", isNotFound: false))
            }
            if let fileSize = (attrs[.size] as? NSNumber)?.uint64Value, fileSize > IMAGE_MAX_ALLOC {
                return .failure(DecodeFailure("\(url.path): file is too large", isNotFound: false))
            }
            let data = try Data(contentsOf: resolved)
            guard alive() else { return nil }
            if UInt64(data.count) > IMAGE_MAX_ALLOC {
                return .failure(DecodeFailure("\(url.path): file is too large", isNotFound: false))
            }
            let ext = url.pathExtension.lowercased()
            let resolvedExt = resolved.pathExtension.lowercased()
            if ext == "svg" || ext == "svgz" || resolvedExt == "svg" || resolvedExt == "svgz" || isSVGContent(data) {
                let (w, h, intrinsic, rgba) = try rasterizeSVGWithIntrinsic(data, targetMaxSide: pixelSize, limits: .new())
                guard alive() else { return nil }
                return try .success(buildMipDecoded(id: url.path, width: w, height: h, data: rgba, intrinsicSize: intrinsic))
            }
            return decodeEncoded(data, maxPx: nil, limits: .new(), alive: alive)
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

    /// Feeds already-fetched bytes manually for `url` (`ImageCache::load`).
    public func load(url: String, sizePt: Float = 0, scale: Float = 1, fetched: FetchedImage) -> CachedImage {
        let px = Self.iconPixels(sizePt: sizePt, scale: scale)
        let key = CacheKey(url: url, pixelSize: px, srcset: nil)
        let handle: CachedImage
        lock.lock()
        entries = entries.filter { $0.value.state != nil }
        if let existing = entries[key] {
            if let liveHandle = existing.handle {
                handle = liveHandle
            } else if let state = existing.state, let pixels = existing.pixels {
                handle = CachedImage(id: state.id, pixels: pixels, state: state)
                entries[key] = WeakEntry(handle: handle, state: state, pixels: pixels)
            } else {
                let pixels = Pixels()
                pixels.setSourceURL(url)
                handle = CachedImage(id: ImageId.forURL(url, pixelSize: px), pixels: pixels)
                entries[key] = WeakEntry(handle: handle, state: handle.state, pixels: pixels)
            }
        } else {
            let pixels = Pixels()
            pixels.setSourceURL(url)
            handle = CachedImage(id: ImageId.forURL(url, pixelSize: px), pixels: pixels)
            entries[key] = WeakEntry(handle: handle, state: handle.state, pixels: pixels)
        }
        lock.unlock()
        handle.resolve(with: Self.land(url: url, fetched: fetched, pixelSize: px))
        wake()
        return handle
    }

    private func request(
        key: CacheKey,
        id: ImageId,
        url: String,
        pixelSize: UInt32,
        srcset: String?
    ) -> CachedImage {
        lock.lock()
        entries = entries.filter { $0.value.state != nil }
        if let existing = entries[key] {
            if let liveHandle = existing.handle {
                lock.unlock()
                return liveHandle
            }
            if let state = existing.state, let pixels = existing.pixels {
                let reused = CachedImage(id: state.id, pixels: pixels, state: state)
                entries[key] = WeakEntry(handle: reused, state: state, pixels: pixels)
                lock.unlock()
                return reused
            }
        }
        let pixels = Pixels()
        pixels.setSourceURL(url)
        if let srcset {
            pixels.setSourceSet(srcset)
        }
        let handle = CachedImage(id: id, pixels: pixels)
        entries[key] = WeakEntry(handle: handle, state: handle.state, pixels: pixels)
        lock.unlock()

        let load: @Sendable () -> Void = { [self] in
            executeLoad(url: url, pixelSize: pixelSize, handle: handle)
        }
        #if os(WASI)
        load()
        #else
        ImageDecoderPool.shared.enqueue(load)
        #endif
        return handle
    }

    private func executeLoad(url: String, pixelSize: UInt32, handle: CachedImage) {
        #if os(WASI)
        if BrowserImageCodec.enabled, remoteLoader == nil, !url.lowercased().hasPrefix("file:") {
            BrowserImageCodec.submit(.url(url), name: url, limit: Int(clamping: pixelSize)) { [wake] result in
                handle.resolve(with: result)
                wake()
            }
            return
        }
        #endif
        switch Self.filePath(for: url) {
        case .success(let path):
            do {
                let fm = FileManager.default
                guard fm.fileExists(atPath: path) else {
                    handle.resolveFailure(with: .failure(.notFound("\(url): file not found")))
                    wake()
                    return
                }
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                #if os(WASI)
                if BrowserImageCodec.enabled {
                    BrowserImageCodec.submit(.bytes(data), name: url,
                        limit: Self.isSVGContent(data) ? Int(clamping: pixelSize) : nil) { [wake] result in
                        handle.resolve(with: result)
                        wake()
                    }
                    return
                }
                #endif
                let decoded = try Self.decodeEncodedOrSVG(url: url, data: data, pixelSize: pixelSize)
                handle.resolve(with: .success(decoded))
            } catch let err as ImageLoadError {
                handle.resolve(with: .failure(err))
            } catch {
                handle.resolve(with: .failure(ImageLoadError("\(url): \(error.localizedDescription)")))
            }
            wake()
        case .failure(let nativeError):
            if let remoteLoader {
                Task { [wake] in
                    do {
                        let fetched = try await remoteLoader(url, pixelSize)
                        handle.resolve(with: Self.land(url: url, fetched: fetched, pixelSize: pixelSize))
                    } catch let err as ImageLoadError {
                        handle.resolve(with: .failure(err))
                    } catch {
                        handle.resolve(with: .failure(ImageLoadError("\(url): \(error.localizedDescription)")))
                    }
                    wake()
                }
                return
            }
            #if !os(WASI)
            if let session, let parsedURL = URL(string: url) {
                let task = session.dataTask(with: parsedURL) { [wake] data, response, err in
                    if let err {
                        handle.resolve(with: .failure(ImageLoadError("\(url): \(err.localizedDescription)")))
                    } else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        handle.resolve(with: .failure(ImageLoadError("\(url): HTTP \(http.statusCode)")))
                    } else if let data {
                        do {
                            let decoded = try Self.decodeEncodedOrSVG(url: url, data: data, pixelSize: pixelSize)
                            handle.resolve(with: .success(decoded))
                        } catch let loadErr as ImageLoadError {
                            handle.resolve(with: .failure(loadErr))
                        } catch {
                            handle.resolve(with: .failure(ImageLoadError("\(url): \(error.localizedDescription)")))
                        }
                    } else {
                        handle.resolve(with: .failure(ImageLoadError("\(url): empty response")))
                    }
                    wake()
                }
                task.resume()
                return
            }
            #endif
            handle.resolve(with: .failure(nativeError))
            wake()
        }
    }

    private static func decodeEncodedOrSVG(url: String, data: Data, pixelSize: UInt32) throws -> DecodedImage {
        let pathExtension = (URL(string: url)?.pathExtension ?? "").lowercased()
        if pathExtension == "svg" || pathExtension == "svgz" || isSVGContent(data) {
            switch land(url: url, fetched: .svg(data), pixelSize: pixelSize) {
            case .success(let decoded): return decoded
            case .failure(let err): throw err
            }
        }
        let decoded = try DecodedImage.decode(data: data, id: url, maxDimension: Int(IMAGE_MAX_SIDE))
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
        intrinsicSize: (width: Float, height: Float)? = nil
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
        let mips = DecodedImage.generateMipChain(width: width, height: height, rgba: data)
        return DecodedImage(
            id: id,
            width: width,
            height: height,
            mips: mips,
            frames: [AnimatedImageFrame(width: width, height: height, rgba: data, durationSeconds: 0)],
            loopCount: 0,
            intrinsicSize: intrinsicSize
        )
    }

    /// Media thumbnails use the intrinsic viewport and only shrink it to the requested limit.
    static func decodeSVGThumbnail(_ encoded: Data, id: String, maxDimension: Int?, limits: ImageLimits = .new()) throws -> DecodedImage {
        let limit = maxDimension.flatMap { $0 > 0 ? min($0, Int(IMAGE_MAX_SIDE)) : nil } ?? Int(IMAGE_MAX_SIDE)
        let (w, h, intrinsic, rgba) = try rasterizeSVGWithIntrinsic(encoded, targetMaxSide: 0, intrinsicScale: 1, intrinsicLimit: limit, limits: limits)
        return try buildMipDecoded(id: id, width: w, height: h, data: rgba, intrinsicSize: intrinsic)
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
        var subCount = 0
        let text = try ImageSVGSecurity.prepareSVGText(bytes, maxBytes: ImageSVGSecurity.maxSVGBytes, subDepth: 0, subCount: &subCount)
        guard let rootStart = text.range(of: "<svg"),
              let tagEnd = text[rootStart.upperBound...].firstIndex(of: ">"),
              text[rootStart.lowerBound...tagEnd].hasSuffix("/>") || text[tagEnd...].contains("</svg>") else {
            throw ImageLoadError("malformed SVG document")
        }
        let tag = String(text[rootStart.lowerBound...tagEnd])
        func attribute(_ key: String) -> String? { SVGIconRenderer.attribute(in: tag, named: key) }

        var viewBox: (x: Double, y: Double, width: Double, height: Double)?
        if let raw = attribute("viewBox") {
            let parts = raw.split { $0.isWhitespace || $0 == "," }
            guard parts.count == 4, let x = Double(parts[0]), let y = Double(parts[1]),
                  let w = Double(parts[2]), let h = Double(parts[3]),
                  x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 else {
                throw ImageLoadError("invalid SVG viewBox")
            }
            viewBox = (x, y, w, h)
        }
        var width = svgLength(attribute("width")), height = svgLength(attribute("height"))
        if let viewBox {
            let ratio = viewBox.width / viewBox.height
            if let height, width == nil { width = height * ratio }
            if let width, height == nil { height = width / ratio }
        }
        let viewportWidth = width ?? viewBox?.width ?? 16
        let viewportHeight = height ?? viewBox?.height ?? 16
        guard viewportWidth.isFinite, viewportHeight.isFinite, viewportWidth > 0, viewportHeight > 0 else {
            throw ImageLoadError("invalid SVG dimensions")
        }
        let box = viewBox ?? (0, 0, viewportWidth, viewportHeight)
        let side = Double(px)
        let k = side / min(box.width, box.height)
        let tx = (side - box.width * k) / 2.0 - box.x * k
        let ty = (side - box.height * k) / 2.0 - box.y * k
        let transform = GTransform(xx: Float(k), xy: 0, yx: 0, yy: Float(k), tx: Float(tx), ty: Float(ty))
        guard transform.xx.isFinite, transform.yy.isFinite, transform.tx.isFinite, transform.ty.isFinite else {
            throw ImageLoadError("invalid SVG transform")
        }
        let drawing = SVGIconRenderer.parseBody(String(text[rootStart.lowerBound...]), defaultFill: "black")
        return SVGIconRenderer.rasterize(drawing, width: Int(px), height: Int(px), transform: transform, currentColor: .black)
    }

    internal static func rasterizeSVGWithIntrinsic(
        _ encoded: Data,
        targetMaxSide: UInt32,
        intrinsicScale: Double = 2,
        intrinsicLimit: Int = Int(ImageSVGSecurity.maxSVGSide),
        limits: ImageLimits = .new()
    ) throws -> (UInt32, UInt32, (width: Float, height: Float), Data) {
        var subCount = 0
        let text = try ImageSVGSecurity.prepareSVGText(encoded, maxBytes: ImageSVGSecurity.maxSVGBytes, subDepth: 0, subCount: &subCount)
        guard let rootStart = text.range(of: "<svg"),
              let tagEnd = text[rootStart.upperBound...].firstIndex(of: ">"),
              text[rootStart.lowerBound...tagEnd].hasSuffix("/>") || text[tagEnd...].contains("</svg>") else {
            throw ImageLoadError("malformed SVG document")
        }
        let tag = String(text[rootStart.lowerBound...tagEnd])
        func attribute(_ key: String) -> String? { SVGIconRenderer.attribute(in: tag, named: key) }

        var viewBox: (x: Double, y: Double, width: Double, height: Double)?
        if let raw = attribute("viewBox") {
            let parts = raw.split { $0.isWhitespace || $0 == "," }
            guard parts.count == 4, let x = Double(parts[0]), let y = Double(parts[1]),
                  let w = Double(parts[2]), let h = Double(parts[3]),
                  x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 else {
                throw ImageLoadError("invalid SVG viewBox")
            }
            viewBox = (x, y, w, h)
        }
        var width = svgLength(attribute("width")), height = svgLength(attribute("height"))
        if let viewBox {
            let ratio = viewBox.width / viewBox.height
            if let height, width == nil { width = height * ratio }
            if let width, height == nil { height = width / ratio }
        }
        let viewportWidth = width ?? viewBox?.width ?? 16
        let viewportHeight = height ?? viewBox?.height ?? 16
        guard viewportWidth.isFinite, viewportHeight.isFinite, viewportWidth > 0, viewportHeight > 0 else {
            throw ImageLoadError("invalid SVG dimensions")
        }
        let intrinsic = (Float(viewportWidth), Float(viewportHeight))
        let longest = max(viewportWidth, viewportHeight)
        let cappedTarget = targetMaxSide == 0
            ? min(max((longest * intrinsicScale).rounded(.up), 1), Double(intrinsicLimit))
            : Double(min(targetMaxSide, ImageSVGSecurity.maxSVGSide))
        guard cappedTarget <= Double(IMAGE_MAX_SIDE) else {
            throw ImageLoadError("SVG rasterized size exceeds \(IMAGE_MAX_SIDE)")
        }
        let outW = max(1, Int((viewportWidth / longest * cappedTarget).rounded()))
        let outH = max(1, Int((viewportHeight / longest * cappedTarget).rounded()))
        guard limits.fits(width: UInt32(outW), height: UInt32(outH), bytesPerPixel: 4) else {
            throw ImageLoadError("SVG exceeds decoded pixel budget")
        }
        let box = viewBox ?? (0, 0, viewportWidth, viewportHeight)
        let aspect = (attribute("preserveAspectRatio") ?? "").split(whereSeparator: { $0.isWhitespace })
        let align = aspect.first ?? "xMidYMid"
        var sx = Double(outW) / box.width, sy = Double(outH) / box.height
        var dx = 0.0, dy = 0.0
        if viewBox != nil, align != "none" {
            let scale = aspect.last == "slice" ? max(sx, sy) : min(sx, sy)
            sx = scale
            sy = scale
            let extraX = Double(outW) - box.width * scale
            let extraY = Double(outH) - box.height * scale
            dx = align.hasPrefix("xMin") ? 0 : (align.hasPrefix("xMax") ? extraX : extraX / 2)
            dy = align.hasSuffix("YMin") ? 0 : (align.hasSuffix("YMax") ? extraY : extraY / 2)
        }
        let transform = GTransform(xx: Float(sx), xy: 0, yx: 0, yy: Float(sy),
                                   tx: Float(dx - box.x * sx), ty: Float(dy - box.y * sy))
        guard transform.xx.isFinite, transform.yy.isFinite, transform.tx.isFinite, transform.ty.isFinite else {
            throw ImageLoadError("invalid SVG transform")
        }
        let drawing = SVGIconRenderer.parseBody(String(text[rootStart.lowerBound...]), defaultFill: "black")
        let bytes = SVGIconRenderer.rasterize(drawing, width: outW, height: outH, transform: transform, currentColor: .black)
        return (UInt32(outW), UInt32(outH), intrinsic, Data(bytes))
    }

    private static func svgLength(_ raw: String?) -> Double? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        for (unit, factor) in [("px", 1.0), ("pt", 96 / 72.0), ("pc", 16.0), ("in", 96.0),
                               ("cm", 96 / 2.54), ("mm", 96 / 25.4), ("Q", 96 / 101.6)] where value.hasSuffix(unit) {
            return Double(value.dropLast(unit.count)).map { $0 * factor }
        }
        return Double(value)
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
