import Foundation

public struct HttpRangeStreamBuilder: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let url: String
    let fetcher: any RangeFetcher
    var fields: [String: String] = [:]
    var settings = HttpRangeConfig()
    var expectedLength: UInt64?
    var expectedTag: String?
    var mimeHint: String?
    var extHint: String?
    var time: (any RemoteClock)?
    var onWake: (@Sendable () -> Void)?

    public var description: String { "HttpRangeStreamBuilder(headers: \(fields.keys.sorted()))" }
    public var debugDescription: String { description }

    private func setting<T>(_ keyPath: WritableKeyPath<Self, T>, _ value: T) -> Self {
        var copy = self
        copy[keyPath: keyPath] = value
        return copy
    }

    public func config(_ value: HttpRangeConfig) -> Self { setting(\.settings, value) }
    public func urlPolicy(_ value: UrlPolicy) -> Self { setting(\.settings.urlPolicy, value) }
    public func cacheConfig(_ value: ChunkCacheConfig) -> Self { setting(\.settings.cache, value) }
    public func reconnectPolicy(_ value: ReconnectPolicy) -> Self { setting(\.settings.reconnect, value) }
    public func prefetchConfig(_ value: PrefetchConfig) -> Self { setting(\.settings.prefetch, value) }
    public func clock(_ value: any RemoteClock) -> Self { setting(\.time, value) }
    public func waker(_ wake: @escaping @Sendable () -> Void) -> Self { setting(\.onWake, wake) }
    public func waker(_ wake: Waker) -> Self { waker { wake.wake() } }
    public func mime(_ value: String) -> Self { setting(\.mimeHint, value) }
    public func ext(_ value: String) -> Self { setting(\.extHint, value) }
    public func totalLength(_ value: UInt64) -> Self { setting(\.expectedLength, value) }
    public func etag(_ value: String) -> Self { setting(\.expectedTag, value) }

    public func header(_ name: String, _ value: String) -> Self {
        var copy = self
        copy.fields = fields.filter { $0.key.caseInsensitiveCompare(name) != .orderedSame }
        copy.fields[name] = value
        return copy
    }

    public func open() throws -> HttpRangeStream { try HttpRangeStream(self) }
}

/// Synchronous, random-access remote media. Concurrent decoders share one
/// bounded cache and one origin session. A read copies directly from its
/// fetched span, even if inserting that span evicted its first chunks.
public final class HttpRangeStream: ByteStream, @unchecked Sendable, CustomStringConvertible {
    public let length: UInt64
    public let mime: String
    public let ext: String
    public var url: URL { origin.initialURL.url }
    public var validatedURL: ValidatedUrl { origin.initialURL }
    public var effectiveURL: ValidatedUrl { origin.effectiveURL }
    public var description: String { "HttpRangeStream(host: \(validatedURL.host), length: \(length))" }

    public static func builder(_ url: String, fetcher: any RangeFetcher) -> HttpRangeStreamBuilder {
        HttpRangeStreamBuilder(url: url, fetcher: fetcher)
    }

    private let origin: RemoteOrigin
    private let planner = NSLock()
    private var coalescer: SeekCoalescer

    fileprivate init(_ builder: HttpRangeStreamBuilder) throws {
        origin = try RemoteOrigin(builder)
        let metadata = try origin.open(builder)
        length = metadata.length
        mime = metadata.mime
        ext = metadata.ext
        coalescer = SeekCoalescer(config: builder.settings.prefetch)
    }

    public var transportState: TransportState { origin.state }
    public var transportSnapshot: TransportSnapshot { origin.snapshot }
    public var cacheStats: ChunkCacheStats { origin.cache.stats }
    public var validators: ResourceValidators { origin.validators }
    public var isCancelled: Bool { origin.isCancelled }
    public func cancel() { origin.cancel() }
    public func resetCancel() { origin.resetCancel() }
    public func clearCache() {
        origin.cache.invalidateAll()
        _ = notifySeek(0)
    }

    @discardableResult
    public func notifySeek(_ byteOffset: UInt64) -> UInt64 {
        planner.withLock { coalescer.notifySeek(byteOffset) }
    }

    public func mediaStream() -> MediaStream { MediaStream(self) }
    public func mediaSource() -> MediaSource { .stream(mediaStream()) }
    public func videoPlayer() -> Player { .stream(mediaStream()) }
    public func audioPlayer() -> Player { .audioStream(mediaStream()) }
    public func thumbnails() -> ThumbnailRequest { .new(mediaSource()) }

    @discardableResult
    public func probeReconnect() throws -> TransportState {
        try origin.probeReconnect(length: length)
    }

    private var canUseCache: Bool {
        origin.config.cache.staleWhileOffline || !origin.state.isOffline
    }

    private func plan(_ offset: UInt64, length requested: Int) -> PrefetchPlan {
        let config = origin.config
        let allowed = canUseCache
        return planner.withLock {
            coalescer.planRead(
                offset: offset, length: requested, totalLength: length, chunkSize: config.chunkSize,
                maxSingleFetchBytes: config.maxSingleFetchBytes, isCached: { allowed && origin.cache.contains($0) }
            )
        }
    }

    private func cached(_ offset: UInt64, count: Int) -> (start: UInt64, bytes: Data)? {
        let size = origin.config.chunkSize
        let index = offset / UInt64(size)
        let start = index * UInt64(size)
        guard canUseCache, let data = origin.cache.get(index) else { return nil }
        let take = min(count, data.count - Int(offset - start))
        planner.withLock { coalescer.recordCacheHit(offset: offset, length: take, chunkSize: size) }
        return (start, data)
    }

    private func span(at offset: UInt64, count: Int, token: UInt64) throws -> (start: UInt64, bytes: Data) {
        let chunk = UInt64(origin.config.chunkSize)
        let index = offset / chunk
        if origin.cache.contains(index), let hit = cached(offset, count: count) { return hit }
        return try origin.serialized(token) {
            // A competing reader may have installed the missing chunk while
            // this request waited for the origin.
            if let hit = cached(offset, count: count) { return hit }
            let request = plan(offset, length: min(count, origin.config.chunkSize * 16))
            let range: ByteRange
            if let planned = request.fetchRanges.first, planned.start <= offset, planned.end >= offset {
                range = planned
            } else {
                let start = index * chunk
                range = try ByteRange(offset: start, length: min(chunk, length - start))
            }
            return try origin.fetchRange(range, length: length, token: token)
        }
    }

    public func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) throws -> Int {
        let token = try origin.token()
        guard offset < length, !destination.isEmpty else { return 0 }
        let count = min(destination.count, Int(clamping: length - offset))
        var written = 0
        while written < count {
            try origin.check(token)
            let position = offset + UInt64(written)
            let source = try span(at: position, count: count - written, token: token)
            try origin.check(token)
            guard source.start <= position, let relative = Int(exactly: position - source.start),
                  relative < source.bytes.count else { throw RemoteError.invalidRange }
            let take = min(count - written, source.bytes.count - relative)
            let start = source.bytes.startIndex + relative
            _ = source.bytes.copyBytes(
                to: UnsafeMutableRawBufferPointer(rebasing: destination[written..<(written + take)]),
                from: start..<(start + take)
            )
            written += take
        }
        return written
    }

    /// Returns the number of bytes fetched, including any sequential
    /// lookahead. Cached spans contribute zero.
    @discardableResult
    public func prefetchRange(offset: UInt64, length requested: Int) throws -> Int {
        guard offset < length, requested > 0 else { return 0 }
        let token = try origin.token()
        var remaining = min(requested, Int(clamping: length - offset))
        var position = offset
        var fetched = 0
        var generation: UInt64?
        while remaining > 0 {
            // Limit the temporary plan even for very long caller-supplied ranges.
            let size = min(remaining, origin.config.chunkSize * 16)
            let request = plan(position, length: size)
            if let generation, request.generation != generation { break }
            generation = request.generation
            for range in request.fetchRanges {
                guard planner.withLock({ coalescer.generation == request.generation }) else { return fetched }
                let bytes = try origin.serialized(token) {
                    guard planner.withLock({ coalescer.generation == request.generation }) else { return 0 }
                    return try origin.fetchRange(range, length: length, token: token).bytes.count
                }
                fetched += min(Int.max - fetched, bytes)
            }
            position += UInt64(size)
            remaining -= size
        }
        return fetched
    }
}
