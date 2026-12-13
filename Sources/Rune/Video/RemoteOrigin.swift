import Foundation

/// One origin session. Network misses are serialized separately from the
/// transport state so a stalled origin cannot block seeks, cancellation,
/// snapshots or reads of a retained chunk.
internal final class RemoteOrigin: @unchecked Sendable {
    let config: HttpRangeConfig
    let initialURL: ValidatedUrl
    let cache: ChunkCache
    private let fetcher: any RangeFetcher
    private let clock: any RemoteClock
    private let network = NSRecursiveLock()
    private let lock = NSLock()
    private var currentURL: ValidatedUrl
    private var headers: [String: String]
    private var pinned: ResourceValidators
    private var machine: TransportMachine
    private var cancelled = false
    private var epoch: UInt64 = 0
    private var waker: (@Sendable () -> Void)?
    private var notifying = false

    init(_ builder: HttpRangeStreamBuilder) throws {
        config = builder.settings
        try config.validate()
        initialURL = try ValidatedUrl.parse(builder.url, policy: config.urlPolicy)
        currentURL = initialURL
        try RemoteHeaders.validate(builder.fields, custom: true)
        if let etag = builder.expectedTag, !RemoteHeaders.validValue(etag) { throw RemoteError.invalidHeader }
        let tag = builder.expectedTag?.trimmingCharacters(in: .whitespaces)
        pinned = ResourceValidators(etag: tag?.isEmpty == true ? nil : tag)
        headers = builder.fields
        fetcher = builder.fetcher
        clock = builder.time ?? SystemClock()
        machine = TransportMachine(policy: config.reconnect)
        cache = try ChunkCache(config: config.cache, cacheKey: initialURL.asString)
    }

    var validators: ResourceValidators { lock.withLock { pinned } }
    var state: TransportState { lock.withLock { machine.state } }
    var snapshot: TransportSnapshot {
        let now = clock.nowMS()
        return lock.withLock { machine.snapshot(nowMS: now) }
    }
    var effectiveURL: ValidatedUrl { lock.withLock { currentURL } }
    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            epoch &+= 1
        }
        wake()
    }

    func resetCancel() { lock.withLock { cancelled = false } }

    func token() throws -> UInt64 {
        try lock.withLock {
            guard !cancelled else { throw RemoteError.cancelled }
            return epoch
        }
    }

    func check(_ token: UInt64) throws {
        if stopped(token) { throw RemoteError.cancelled }
    }

    private func stopped(_ token: UInt64) -> Bool {
        lock.withLock { cancelled || epoch != token }
    }

    private func wake() {
        let callback: (@Sendable () -> Void)? = lock.withLock {
            guard !notifying, let waker else { return nil }
            notifying = true
            return waker
        }
        guard let callback else { return }
        callback()
        lock.withLock { notifying = false }
    }

    func serialized<T>(_ token: UInt64, _ operation: () throws -> T) throws -> T {
        try network.withLock {
            try check(token)
            do { return try operation() }
            catch {
                let failure = error as? RemoteError ?? .transport
                if failure == .cancelled || failure == .offline { throw failure }
                if failure == .sizeMismatch || failure == .validatorMismatch { cache.invalidateAll() }
                if lock.withLock({ machine.onFatalError(failure) }) { wake() }
                throw failure
            }
        }
    }

    private struct Retry {
        let start: UInt64
        var attempt = 0
    }

    private func transient(
        _ budget: inout Retry, after: TimeInterval?, token: UInt64, probe: Bool
    ) throws {
        try check(token)
        budget.attempt += 1
        let now = clock.nowMS()
        let available = cache.hasCachedChunks
        let decision = lock.withLock {
            machine.onTransientFailure(
                nowMS: now, readStartedMS: budget.start, readAttempt: budget.attempt,
                retryAfter: after, cachedReadsAvailable: available
            )
        }
        wake()
        if probe { return }
        switch decision {
        case .giveUp: throw RemoteError.offline
        case .retry(_, let backoff, _):
            guard clock.sleepCancellable(backoff, cancelled: { self.stopped(token) }) else {
                throw RemoteError.cancelled
            }
        }
    }

    private func success(_ bytes: Int) {
        if lock.withLock({ machine.onSuccess(bytes: UInt64(bytes)) }) { wake() }
    }

    private func request(
        _ range: ByteRange?, retry: inout Retry, token: UInt64, reconnectProbe: Bool = false
    ) throws -> RangeExchange? {
        while true {
            try check(token)
            let now = clock.nowMS()
            let (url, fields, ifRange, changed) = lock.withLock {
                let changed = reconnectProbe ? machine.beginReconnectProbe(nowMS: now) : machine.beginFetch()
                return (currentURL, headers, pinned.ifRangeValue, changed)
            }
            if changed { wake() }
            var retryAfter: TimeInterval?
            do {
                let exchange = try RangeExchange.fetch(
                    fetcher, config: config, url: url, headers: fields, range: range, ifRange: ifRange,
                    cancelled: { self.stopped(token) }
                )
                let response = exchange.response
                if response.status == 501 && range == nil { return exchange }
                if response.status != 429 && !(500...599).contains(response.status) { return exchange }
                retryAfter = response.header("Retry-After").flatMap {
                    parseRetryAfterSecs($0, maxDelay: config.reconnect.maxRetryAfter)
                }
            } catch let error as FetchError {
                if error.kind == .cancelled { throw RemoteError.cancelled }
                guard error.retryable else { throw RemoteError.transport }
            }
            try transient(&retry, after: retryAfter, token: token, probe: reconnectProbe)
            if reconnectProbe { return nil }
        }
    }

    private func verified(_ response: FetchResponse) throws -> ResourceValidators {
        let incoming = response.validators
        guard !config.requireRangeSupport || incoming.acceptRangesBytes != false else {
            throw RemoteError.rangeUnsupported
        }
        var current = validators
        try current.verifyAndMerge(incoming)
        return current
    }

    private func accept(_ exchange: RangeExchange, validators: ResourceValidators) {
        lock.withLock {
            pinned = validators
            if let url = exchange.permanentURL {
                currentURL = url
                headers = exchange.headers
            }
        }
    }

    /// HEAD establishes the media length. Origins without HEAD support receive
    /// a one-byte GET, whose full-body fallback seeds the resident cache.
    func open(_ builder: HttpRangeStreamBuilder) throws -> (length: UInt64, mime: String, ext: String) {
        let length: UInt64
        var contentType: String?
        if let known = builder.expectedLength, !config.probeOnOpen {
            length = known
        } else {
            let probe = try serialized(0) { try initialProbe(expected: builder.expectedLength) }
            length = probe.length
            contentType = probe.contentType
        }
        let hints = inferMediaType(
            mime: builder.mimeHint, ext: builder.extHint, contentType: contentType, path: effectiveURL.path
        )
        lock.withLock { waker = builder.onWake }
        return (length, hints.mime, hints.ext)
    }

    private func initialProbe(expected: UInt64?) throws -> (length: UInt64, contentType: String?) {
        var retry = Retry(start: clock.nowMS())
        guard let head = try request(nil, retry: &retry, token: 0) else { throw RemoteError.offline }
        let response = head.response
        if response.status == 200 || response.status == 206 {
            let validators = try verified(response)
            if let length = try response.contentLength() {
                if let expected, length != expected { throw RemoteError.sizeMismatch }
                accept(head, validators: validators)
                success(0)
                return (length, response.header("Content-Type"))
            }
        } else if response.status != 405 && response.status != 501 {
            throw RemoteError.httpStatus(response.status)
        }
        let first = try ByteRange(start: 0, end: 0)
        retry = Retry(start: clock.nowMS())
        guard let exchange = try request(first, retry: &retry, token: 0) else { throw RemoteError.offline }
        let get = exchange.response
        let validators = try verified(get)
        let total: UInt64
        switch try get.validateRange(first, knownLength: expected, config: config) {
        case .partial(_, let bytes, let length, _):
            guard let size = length ?? expected, !bytes.isEmpty else { throw RemoteError.invalidRange }
            total = size
        case .full(let body):
            total = UInt64(body.count)
            populate(start: 0, bytes: body)
        case .unsatisfiable(let length):
            guard length == 0, get.body.isEmpty else { throw RemoteError.invalidRange }
            if let expected, expected != 0 { throw RemoteError.sizeMismatch }
            total = 0
        }
        accept(exchange, validators: validators)
        success(get.body.count)
        return (total, get.header("Content-Type"))
    }

    func probeReconnect(length: UInt64) throws -> TransportState {
        let token = try token()
        return try serialized(token) {
            let range = length == 0 ? nil : try ByteRange(start: 0, end: 0)
            var retry = Retry(start: clock.nowMS())
            guard let exchange = try request(range, retry: &retry, token: token, reconnectProbe: true) else {
                return state
            }
            let response = exchange.response
            let validators = try verified(response)
            if let range {
                let result = try response.validateRange(range, knownLength: length, config: config)
                if case .unsatisfiable = result { throw RemoteError.invalidRange }
            } else {
                guard response.status == 200 else { throw RemoteError.httpStatus(response.status) }
                if let size = try response.contentLength(), size != length { throw RemoteError.sizeMismatch }
            }
            accept(exchange, validators: validators)
            success(response.body.count)
            return state
        }
    }

    private func populate(start: UInt64, bytes: Data) {
        guard start % UInt64(config.chunkSize) == 0 else { return }
        var index = start / UInt64(config.chunkSize)
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            let end = cursor + min(config.chunkSize, bytes.endIndex - cursor)
            cache.insert(index, data: bytes[cursor..<end])
            cursor = end
            index += 1
        }
    }

    /// Assemble capped 206 segments in order. A truncated segment advances
    /// only by the bytes received and retries the missing suffix with backoff.
    func fetchRange(_ range: ByteRange, length: UInt64, token: UInt64) throws -> (start: UInt64, bytes: Data) {
        guard range.length <= UInt64(config.maxSingleFetchBytes) else { throw RemoteError.payloadTooLarge }
        var bytes = Data()
        var cursor = range.start
        var segments = 0
        var received = 0
        var retry = Retry(start: clock.nowMS())
        let limit = Int(min(256, max(16, range.length / 1_024)))
        while cursor <= range.end {
            let part = try ByteRange(start: cursor, end: range.end)
            guard let exchange = try request(part, retry: &retry, token: token) else { throw RemoteError.offline }
            let validators = try verified(exchange.response)
            let result = try exchange.response.validateRange(part, knownLength: length, config: config)
            accept(exchange, validators: validators)
            switch result {
            case .partial(_, let body, _, let truncated):
                if !body.isEmpty {
                    bytes.append(body)
                    cursor += UInt64(body.count)
                    received += body.count
                    segments += 1
                    if cursor <= range.end, segments >= limit { throw RemoteError.invalidRange }
                }
                if truncated || body.isEmpty {
                    try transient(&retry, after: nil, token: token, probe: false)
                } else {
                    retry.attempt = 0
                    success(received)
                    received = 0
                }
            case .full(let body):
                try check(token)
                populate(start: 0, bytes: body)
                success(body.count)
                return (0, body)
            case .unsatisfiable:
                throw RemoteError.invalidRange
            }
        }
        try check(token)
        populate(start: range.start, bytes: bytes)
        return (range.start, bytes)
    }
}
