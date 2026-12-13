import Foundation

public enum FetchMethod: String, Sendable { case head = "HEAD", get = "GET" }
public enum FetchErrorKind: Sendable, Equatable {
    case timeout, disconnected, dnsFailure, tlsFailure, cancelled, protocolViolation, other
}

public enum FetchError: Error, Sendable, Equatable, CustomStringConvertible {
    case transient, fatal
    case failure(kind: FetchErrorKind, message: String, retryable: Bool)

    public init(kind: FetchErrorKind, message: String, retryable: Bool) {
        self = .failure(kind: kind, message: message, retryable: retryable)
    }

    public var kind: FetchErrorKind {
        if case .failure(let kind, _, _) = self { return kind }
        return .other
    }

    public var message: String {
        if case .failure(_, let message, _) = self { return message }
        return self == .transient ? "Temporary transport failure" : "Transport failure"
    }

    public var retryable: Bool {
        if case .failure(_, _, let retryable) = self { return retryable }
        return self == .transient
    }

    public var description: String { message }

    public static func timeout(_ message: String) -> Self {
        .failure(kind: .timeout, message: message, retryable: true)
    }
    public static func disconnected(_ message: String) -> Self {
        .failure(kind: .disconnected, message: message, retryable: true)
    }
    public static func dns(_ message: String) -> Self {
        .failure(kind: .dnsFailure, message: message, retryable: true)
    }
    public static func tls(_ message: String) -> Self {
        .failure(kind: .tlsFailure, message: message, retryable: false)
    }
    public static func cancelled() -> Self {
        .failure(kind: .cancelled, message: "Request cancelled", retryable: false)
    }
    public static func protocolError(_ message: String) -> Self {
        .failure(kind: .protocolViolation, message: message, retryable: false)
    }
}

public struct FetchRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let method: FetchMethod
    public let url: URL
    public let range: ByteRange?
    public let headers: [String: String]
    public let ifRange: String?
    public let timeout: TimeInterval
    public let maxBodyBytes: Int
    public let policy: UrlPolicy

    public init(
        method: FetchMethod, url: URL, range: ByteRange? = nil, headers: [String: String] = [:],
        ifRange: String? = nil, timeout: TimeInterval = 10, maxBodyBytes: Int = 4 * 1024 * 1024,
        policy: UrlPolicy = .strict()
    ) {
        self.method = method
        self.url = url
        self.range = range
        self.headers = headers
        self.ifRange = ifRange
        self.timeout = timeout
        self.maxBodyBytes = maxBodyBytes
        self.policy = policy
    }

    public init(
        method: FetchMethod, url: ValidatedUrl, range: ByteRange? = nil, headers: [String: String] = [:],
        ifRange: String? = nil, timeout: TimeInterval = 10, maxBodyBytes: Int = 4 * 1024 * 1024,
        policy: UrlPolicy = .strict()
    ) {
        self.init(method: method, url: url.url, range: range, headers: headers, ifRange: ifRange,
                  timeout: timeout, maxBodyBytes: maxBodyBytes, policy: policy)
    }

    public var description: String { "\(method.rawValue) \(url.host ?? "") \(headers.keys.sorted())" }
    public var debugDescription: String { description }

    public var httpHeaders: [String: String] {
        var fields = headers
        fields["Accept-Encoding"] = "identity"
        if let range {
            fields["Range"] = range.headerValue
            fields["If-Range"] = ifRange
        }
        return fields
    }
}

public struct FetchResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func partial(_ range: ByteRange, total: UInt64, body: Data) -> Self {
        Self(status: 206, headers: [
            "Accept-Ranges": "bytes", "Content-Range": "bytes \(range.start)-\(range.end)/\(total)",
            "Content-Length": String(body.count)
        ], body: body)
    }

    public static func ok(_ body: Data) -> Self {
        Self(status: 200, headers: ["Content-Length": String(body.count)], body: body)
    }

    public static func headOK(_ totalLength: UInt64) -> Self {
        Self(status: 200, headers: ["Accept-Ranges": "bytes", "Content-Length": String(totalLength)])
    }

    public static func redirect(_ status: Int, location: String) -> Self {
        Self(status: status, headers: ["Location": location])
    }

    public static func notSatisfiable(_ total: UInt64) -> Self {
        Self(status: 416, headers: ["Content-Range": "bytes */\(total)"])
    }

    public func withHeader(_ name: String, _ value: String) -> Self {
        var copy = headers.filter { $0.key.caseInsensitiveCompare(name) != .orderedSame }
        copy[name] = value
        return Self(status: status, headers: copy, body: body)
    }

    public func withETag(_ value: String) -> Self { withHeader("ETag", value) }
    public func withLastModified(_ value: String) -> Self { withHeader("Last-Modified", value) }
    public func withAcceptRanges(_ value: String) -> Self { withHeader("Accept-Ranges", value) }
    public func withContentType(_ value: String) -> Self { withHeader("Content-Type", value) }
    public func withRetryAfter(_ seconds: UInt64) -> Self { withHeader("Retry-After", String(seconds)) }

    public func header(_ name: String) -> String? {
        guard let field = headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame }) else {
            return nil
        }
        return String(trimmedMediaField(field.value))
    }
}

/// Supply one synchronous HTTP exchange. Return redirects without following them, honor the
/// timeout and body limit, and check resolved IPs against request.policy before connecting.
public protocol RangeFetcher: Sendable {
    func fetch(_ request: FetchRequest) throws -> FetchResponse
}

public struct HttpRangeConfig: Sendable, Equatable {
    public var urlPolicy: UrlPolicy
    public var cache: ChunkCacheConfig
    public var reconnect: ReconnectPolicy
    public var prefetch: PrefetchConfig
    public var requestTimeout: TimeInterval
    public var maxSingleFetchBytes: Int
    public var maxFullResponseBytes: Int
    public var requireRangeSupport: Bool
    public var probeOnOpen: Bool

    public init(
        urlPolicy: UrlPolicy = .strict(), cache: ChunkCacheConfig = .init(),
        reconnect: ReconnectPolicy = .init(), prefetch: PrefetchConfig = .init(),
        requestTimeout: TimeInterval = 10, maxSingleFetchBytes: Int = 4 * 1024 * 1024,
        maxFullResponseBytes: Int = 8 * 1024 * 1024, requireRangeSupport: Bool = false, probeOnOpen: Bool = true
    ) {
        self.urlPolicy = urlPolicy
        self.cache = cache
        self.reconnect = reconnect
        self.prefetch = prefetch
        self.requestTimeout = requestTimeout
        self.maxSingleFetchBytes = maxSingleFetchBytes
        self.maxFullResponseBytes = maxFullResponseBytes
        self.requireRangeSupport = requireRangeSupport
        self.probeOnOpen = probeOnOpen
    }

    // Keep Swift's original flat configuration as writable projections.
    public var chunkSize: Int {
        get { cache.chunkSize }
        set { cache.chunkSize = newValue }
    }
    public var maxMemoryBytes: Int {
        get { cache.maxMemoryBytes }
        set { cache.maxMemoryBytes = newValue }
    }
    public var maxChunks: Int {
        get { cache.maxChunks }
        set { cache.maxChunks = newValue }
    }
    public var lookaheadChunks: Int {
        get { prefetch.lookaheadChunks }
        set { prefetch.lookaheadChunks = newValue }
    }
    public var maxCoalesceChunks: Int {
        get { prefetch.maxCoalesceChunks }
        set { prefetch.maxCoalesceChunks = newValue }
    }
    public var maxAttemptsPerRead: Int {
        get { reconnect.maxAttemptsPerRead }
        set { reconnect.maxAttemptsPerRead = newValue }
    }
    public var maxRetryWindow: TimeInterval {
        get { reconnect.maxRetryWindow }
        set { reconnect.maxRetryWindow = newValue }
    }
    public var initialBackoff: TimeInterval {
        get { reconnect.initialBackoff }
        set { reconnect.initialBackoff = newValue }
    }

    public func validate() throws {
        try cache.validate()
        try reconnect.validate()
        try prefetch.validate()
        guard maxSingleFetchBytes >= cache.chunkSize, maxFullResponseBytes > 0,
              requestTimeout.isFinite, requestTimeout > 0,
              urlPolicy.maxRedirects >= 0, urlPolicy.maxURLBytes > 0 else { throw RemoteError.invalidConfig }
    }
}

internal enum RemoteHeaders {
    private static let reserved: Set<String> = [
        "range", "if-range", "host", "content-length", "transfer-encoding", "connection",
        "keep-alive", "upgrade", "te", "accept-encoding", "trailer", "proxy-connection",
    ]
    private static let sensitive: Set<String> = [
        "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "x-auth-token",
        "x-media-token",
    ]

    static func validValue(_ value: String) -> Bool {
        value.utf8.allSatisfy { ($0 >= 32 && $0 != 127) || $0 == 9 }
    }

    static func validate(_ headers: [String: String], custom: Bool) throws {
        var seen: Set<String> = []
        for (key, value) in headers {
            let name = key.lowercased()
            guard !key.isEmpty, !custom || !reserved.contains(name), seen.insert(name).inserted,
                  validValue(value),
                  key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "!#$%&'*+-.^_\u{60}|~".contains($0)) })
            else { throw RemoteError.invalidHeader }
        }
    }

    static func excludingCredentials(_ headers: [String: String]) -> [String: String] {
        headers.filter { !sensitive.contains($0.key.lowercased()) }
    }
}

internal struct RangeExchange {
    let response: FetchResponse
    let permanentURL: ValidatedUrl?
    let headers: [String: String]

    /// Follow a single bounded chain. A permanent hop is remembered together
    /// with its effective headers so a later read cannot restore credentials.
    static func fetch(
        _ fetcher: any RangeFetcher, config: HttpRangeConfig, url: ValidatedUrl,
        headers: [String: String], range: ByteRange?, ifRange: String?, cancelled: () -> Bool
    ) throws -> Self {
        let cap = range.map { bytes in
            let partial = min(Int(clamping: bytes.length), config.maxSingleFetchBytes)
            return config.requireRangeSupport ? partial : max(partial, config.maxFullResponseBytes)
        } ?? 0
        var redirects = RedirectGuard(url)
        var active = headers
        var permanent = false
        while true {
            guard !cancelled() else { throw RemoteError.cancelled }
            let request = FetchRequest(
                method: range == nil ? .head : .get, url: redirects.current,
                range: range, headers: active, ifRange: range == nil ? nil : ifRange,
                timeout: config.requestTimeout, maxBodyBytes: cap, policy: config.urlPolicy
            )
            let response = try fetcher.fetch(request)
            guard !cancelled() else { throw RemoteError.cancelled }
            guard response.body.count <= cap else { throw RemoteError.payloadTooLarge }
            try RemoteHeaders.validate(response.headers, custom: false)
            guard [301, 302, 303, 307, 308].contains(response.status) else {
                guard (response.header("Content-Encoding") ?? "identity").lowercased() == "identity" else {
                    throw RemoteError.invalidHeader
                }
                return Self(response: response, permanentURL: permanent ? redirects.current : nil, headers: active)
            }
            guard let location = response.header("Location") else { throw RemoteError.redirectRejected }
            let step = try redirects.step(location, policy: config.urlPolicy)
            if step.stripCredentials { active = RemoteHeaders.excludingCredentials(active) }
            permanent = permanent || response.status == 301 || response.status == 308
        }
    }
}
