import Foundation

public enum RemoteError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidURL, blockedHost, redirectRejected, invalidHeader, invalidConfig, invalidRange
    case payloadTooLarge, validatorMismatch, sizeMismatch, rangeUnsupported
    case httpStatus(Int), offline, transport, cancelled, diskCache

    public enum IOErrorKind: Sendable, Equatable {
        case interrupted, timedOut, permissionDenied, invalidInput, invalidData, unsupported, notFound, other
    }

    public var ioErrorKind: IOErrorKind {
        switch self {
        case .cancelled: .interrupted
        case .offline: .timedOut
        case .blockedHost, .redirectRejected, .httpStatus(401), .httpStatus(403): .permissionDenied
        case .invalidURL, .invalidHeader, .invalidConfig: .invalidInput
        case .invalidRange, .payloadTooLarge, .validatorMismatch, .sizeMismatch: .invalidData
        case .rangeUnsupported: .unsupported
        case .httpStatus(404), .httpStatus(410): .notFound
        case .httpStatus, .transport, .diskCache: .other
        }
    }

    public var description: String {
        switch self {
        case .invalidURL: "Invalid remote media URL"
        case .blockedHost: "Remote host blocked by URL policy"
        case .redirectRejected: "Remote redirect rejected"
        case .invalidHeader: "Invalid HTTP header"
        case .invalidConfig: "Invalid remote stream configuration"
        case .invalidRange: "Invalid HTTP byte range"
        case .payloadTooLarge: "Remote response too large"
        case .validatorMismatch: "Remote resource changed mid-stream"
        case .sizeMismatch: "Remote stream size changed"
        case .rangeUnsupported: "HTTP byte ranges unsupported"
        case .httpStatus(let status): "Remote server returned HTTP \(status)"
        case .offline: "Remote stream offline"
        case .transport: "Remote transport error"
        case .cancelled: "Remote media stream cancelled"
        case .diskCache: "Remote disk cache error"
        }
    }
}

/// Trim Unicode White_Space at field boundaries. Foundation character sets also trim
/// formatting characters such as zero-width spaces that are significant in validators.
internal func trimmedMediaField(_ value: String) -> Substring {
    let scalars = value.unicodeScalars
    var start = scalars.startIndex
    var end = scalars.endIndex
    while start != end && scalars[start].properties.isWhitespace { scalars.formIndex(after: &start) }
    while start != end {
        let last = scalars.index(before: end)
        guard scalars[last].properties.isWhitespace else { break }
        end = last
    }
    return value[start..<end]
}

/// A closed byte range. The exclusive upper bound is always representable.
public struct ByteRange: Sendable, Hashable, CustomStringConvertible {
    public let start: UInt64
    public let end: UInt64
    public var endExclusive: UInt64 { end + 1 }
    public var length: UInt64 { endExclusive - start }
    public var isEmpty: Bool { false }
    public var headerValue: String { "bytes=\(start)-\(end)" }
    public var description: String { headerValue }

    public init(start: UInt64, end: UInt64) throws {
        guard start <= end, end != .max else { throw RemoteError.invalidRange }
        self.start = start
        self.end = end
    }

    public init(offset: UInt64, length: UInt64) throws {
        guard length > 0, length <= UInt64.max - offset else { throw RemoteError.invalidRange }
        try self.init(start: offset, end: offset + length - 1)
    }

    public static func parse(_ value: String) throws -> ByteRange {
        let trimmed = trimmedMediaField(value)
        guard trimmed.prefix(6).lowercased() == "bytes=" else { throw RemoteError.invalidRange }
        return try parseSpan(trimmedMediaField(String(trimmed.dropFirst(6))))
    }

    fileprivate static func parseSpan(_ spec: Substring) throws -> ByteRange {
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw RemoteError.invalidRange }
        return try ByteRange(start: number(parts[0]), end: number(parts[1]))
    }

    internal static func number<S: StringProtocol>(_ value: S) throws -> UInt64 {
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }), let n = UInt64(value) else {
            throw RemoteError.invalidRange
        }
        return n
    }
}

public struct ContentRange: Sendable, Equatable {
    public let range: ByteRange?
    public let totalLength: UInt64?
    public var rangeLength: UInt64? { range?.length }

    public static func parse(_ value: String) throws -> Self {
        let tokens = trimmedMediaField(value).utf8.split(maxSplits: 2) {
            $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0C || $0 == 0x0D
        }
        guard tokens.count == 2, String(decoding: tokens[0], as: UTF8.self).lowercased() == "bytes" else {
            throw RemoteError.invalidRange
        }
        let spec = String(decoding: tokens[1], as: UTF8.self)
        let parts = spec.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw RemoteError.invalidRange }
        let total = parts[1] == "*" ? nil : try ByteRange.number(parts[1])
        if parts[0] == "*" {
            guard total != nil else { throw RemoteError.invalidRange }
            return Self(range: nil, totalLength: total)
        }
        let range = try ByteRange.parseSpan(parts[0])
        if let total, range.end >= total { throw RemoteError.invalidRange }
        return Self(range: range, totalLength: total)
    }
}

/// The identity of a byte resource across probe, range and reconnect requests.
public struct ResourceValidators: Sendable, Equatable {
    public var etag: String?
    public var lastModified: String?
    public var acceptRangesBytes: Bool?

    public init(etag: String? = nil, lastModified: String? = nil, acceptRangesBytes: Bool? = nil) {
        self.etag = etag
        self.lastModified = lastModified
        self.acceptRangesBytes = acceptRangesBytes
    }

    public init(headers: [String: String]) {
        self.init(lookup: { name in headers.first { $0.key.lowercased() == name }?.value })
    }

    /// Retain wire order for repeated fields, using the first occurrence of each validator.
    public init(headers: [(String, String)]) {
        self.init(lookup: { name in headers.first { $0.0.lowercased() == name }?.1 })
    }

    private init(lookup: (String) -> String?) {
        func value(_ name: String) -> String? {
            guard let field = lookup(name).map(trimmedMediaField), !field.isEmpty else { return nil }
            return String(field)
        }
        etag = value("etag")
        lastModified = value("last-modified")
        let units = value("accept-ranges")?.lowercased().split(separator: ",")
            .map { trimmedMediaField(String($0)) } ?? []
        acceptRangesBytes = units.contains("bytes") ? true : units.contains("none") ? false : nil
    }

    // Validator text is opaque on the wire. Canonically equivalent Unicode strings
    // can designate distinct resources and must never share cached chunks.
    private static func sameBytes(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (.some(let a), .some(let b)): return a.utf8.elementsEqual(b.utf8)
        case (nil, nil): return true
        default: return false
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        sameBytes(lhs.etag, rhs.etag) && sameBytes(lhs.lastModified, rhs.lastModified)
            && lhs.acceptRangesBytes == rhs.acceptRangesBytes
    }

    public var isStrongETag: Bool {
        guard let etag else { return false }
        return !etag.utf8.starts(with: "W/".utf8) && !etag.utf8.starts(with: "w/".utf8)
    }
    public var ifRangeValue: String? { isStrongETag ? etag : lastModified }

    public mutating func verifyAndMerge(_ incoming: Self) throws {
        if let tag = incoming.etag {
            if let etag, !Self.sameBytes(tag, etag) { throw RemoteError.validatorMismatch }
            if etag == nil { etag = tag }
        }
        if let date = incoming.lastModified, let lastModified, incoming.etag == nil,
           !Self.sameBytes(date, lastModified) { throw RemoteError.validatorMismatch }
        if lastModified == nil { lastModified = incoming.lastModified }
        if acceptRangesBytes == nil { acceptRangesBytes = incoming.acceptRangesBytes }
    }
}

public func parseRetryAfterSecs(_ field: String, maxDelay: TimeInterval) -> TimeInterval? {
    let value = trimmedMediaField(field)
    guard let seconds = try? ByteRange.number(value), maxDelay >= 0 else { return nil }
    return min(Double(seconds), maxDelay)
}

/// Parse a decimal Retry-After value without passing whole seconds through Double.
public func parseRetryAfterSecs(_ field: String, maxDelay: Duration) -> Duration? {
    let value = trimmedMediaField(field)
    guard let seconds = try? ByteRange.number(value), maxDelay >= .zero else { return nil }
    return min(.seconds(seconds), maxDelay)
}

internal enum ValidatedRangeBody: Sendable, Equatable {
    case partial(start: UInt64, bytes: Data, totalLength: UInt64?, truncated: Bool)
    case full(Data)
    case unsatisfiable(totalLength: UInt64?)
}

extension FetchResponse {
    var validators: ResourceValidators { ResourceValidators(headers: headers) }
    func contentLength() throws -> UInt64? {
        try header("Content-Length").map { try ByteRange.number($0) }
    }

    func validateRange(
        _ requested: ByteRange, knownLength: UInt64?, config: HttpRangeConfig
    ) throws -> ValidatedRangeBody {
        let bytes = UInt64(body.count)
        switch status {
        case 206:
            let content = try ContentRange.parse(header("Content-Range") ?? "")
            guard let range = content.range, range.start == requested.start, range.end <= requested.end else {
                throw RemoteError.invalidRange
            }
            if let expected = knownLength, let actual = content.totalLength, expected != actual {
                throw RemoteError.sizeMismatch
            }
            if let knownLength, range.end >= knownLength { throw RemoteError.invalidRange }
            let advertised = try contentLength()
            guard max(bytes, advertised ?? 0, range.length) <= UInt64(clamping: config.maxSingleFetchBytes) else {
                throw RemoteError.payloadTooLarge
            }
            guard bytes <= range.length, advertised.map({ (bytes...range.length).contains($0) }) != false else {
                throw RemoteError.invalidRange
            }
            return .partial(start: range.start, bytes: body, totalLength: content.totalLength, truncated: bytes < range.length)
        case 200:
            guard !config.requireRangeSupport else { throw RemoteError.rangeUnsupported }
            let advertised = try contentLength()
            guard max(bytes, advertised ?? 0) <= UInt64(clamping: config.maxFullResponseBytes) else {
                throw RemoteError.payloadTooLarge
            }
            if let advertised, advertised != bytes { throw RemoteError.sizeMismatch }
            if let knownLength, bytes != knownLength { throw RemoteError.sizeMismatch }
            return .full(body)
        case 416:
            let total = try? ContentRange.parse(header("Content-Range") ?? "").totalLength
            return .unsatisfiable(totalLength: total)
        case 412: throw RemoteError.validatorMismatch
        default: throw RemoteError.httpStatus(status)
        }
    }
}

internal func inferMediaType(
    mime: String?, ext: String?, contentType: String?, path: String
) -> (mime: String, ext: String) {
    func clean(_ raw: String?) -> String? {
        guard let value = raw.map(trimmedMediaField), !value.isEmpty else { return nil }
        return String(value)
    }
    func lowerASCII(_ text: String) -> String {
        String(decoding: text.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }
    func extensionForMime(_ type: String) -> String? {
        switch type {
        case "video/mp4", "application/mp4": "mp4"
        case "video/quicktime": "mov"
        case "video/webm", "audio/webm": "webm"
        case "video/x-matroska", "audio/x-matroska": "mkv"
        case "audio/mp4", "audio/x-m4a": "m4a"
        case "audio/mpeg": "mp3"
        case "audio/ogg", "application/ogg": "ogg"
        case "audio/wav", "audio/x-wav", "audio/wave": "wav"
        case "audio/flac": "flac"
        default: nil
        }
    }
    func mimeForExtension(_ ext: String) -> String {
        switch ext {
        case "mov": "video/quicktime"
        case "webm": "video/webm"
        case "mkv": "video/x-matroska"
        case "m4a": "audio/mp4"
        case "mp3": "audio/mpeg"
        case "ogg", "opus": "audio/ogg"
        case "wav": "audio/wav"
        case "flac": "audio/flac"
        default: "video/mp4"
        }
    }
    func pathExtension() -> String? {
        // A suffix containing a slash belongs to an earlier directory.
        let bytes = path.utf8
        guard let dot = bytes.lastIndex(of: 0x2E) else { return nil }
        let suffix = trimmedMediaField(String(decoding: bytes[bytes.index(after: dot)...], as: UTF8.self))
        guard !suffix.isEmpty, suffix.utf8.count <= 12,
              suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return suffix.lowercased()
    }
    let header = clean(contentType.map { String(decoding: $0.utf8.prefix { $0 != 0x3B }, as: UTF8.self) })
        .map(lowerASCII)
    let hint = clean(ext).flatMap { value -> String? in
        let suffix = value.utf8.drop { $0 == 0x2E }
        return suffix.isEmpty ? nil : lowerASCII(String(decoding: suffix, as: UTF8.self))
    }
    let result = hint ?? header.flatMap(extensionForMime) ?? pathExtension() ?? "mp4"
    return (clean(mime) ?? header ?? mimeForExtension(result), result)
}
