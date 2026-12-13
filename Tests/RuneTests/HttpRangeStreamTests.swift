import Foundation
import Testing
@testable import Rune

@Suite("Remote media ranges")
struct HttpRangeStreamTests {
    private final class Origin: RangeFetcher, @unchecked Sendable {
        private let lock = NSLock()
        private var history: [FetchRequest] = []
        private var handler: (@Sendable (FetchRequest) throws -> FetchResponse?)?
        let bytes = Data((0..<256).map(UInt8.init))
        var requests: [FetchRequest] { lock.withLock { history } }
        func use(_ callback: (@Sendable (FetchRequest) throws -> FetchResponse?)?) {
            lock.withLock { handler = callback }
        }
        func fetch(_ request: FetchRequest) throws -> FetchResponse {
            let override = lock.withLock { history.append(request); return handler }
            if let response = try override?(request) { return response }
            var headers = ["Content-Length": "256", "ETag": "\"v1\"", "Content-Type": "video/mp4"]
            guard let range = request.range else { return FetchResponse(status: 200, headers: headers) }
            headers["Content-Range"] = "bytes \(range.start)-\(range.end)/256"
            headers["Content-Length"] = String(range.length)
            return FetchResponse(status: 206, headers: headers, body: bytes[Int(range.start)...Int(range.end)])
        }
    }

    private var config: HttpRangeConfig {
        var config = HttpRangeConfig()
        config.chunkSize = 64
        config.maxChunks = 2
        config.maxMemoryBytes = 128
        config.maxAttemptsPerRead = 2
        config.initialBackoff = 0
        config.lookaheadChunks = 0
        return config
    }

    private func open(_ origin: Origin) throws -> HttpRangeStream {
        try HttpRangeStream.builder("https://media.example/a.mp4", fetcher: origin).config(config).open()
    }

    private func read(_ stream: HttpRangeStream, _ start: UInt64, _ length: Int) throws -> Data {
        var result = Data(count: length)
        let count = try result.withUnsafeMutableBytes { try stream.read(at: start, into: $0) }
        return Data(result.prefix(count))
    }

    @Test func alignedReadsAndEviction() throws {
        let origin = Origin()
        let stream = try open(origin)
        #expect(stream.mediaSource().isStream)
        #expect(stream.mime == "video/mp4")
        #expect(try read(stream, 0, 80) == origin.bytes.prefix(80))
        #expect(origin.requests.count == 2)
        #expect(origin.requests[0].maxBodyBytes == 0)
        #expect(origin.requests[1].httpHeaders["Range"] == "bytes=0-127")
        #expect(origin.requests[1].httpHeaders["If-Range"] == "\"v1\"")
        #expect(try read(stream, 15, 4) == origin.bytes[15..<19])
        #expect(origin.requests.count == 2)
        #expect(try read(stream, 253, 12) == origin.bytes.suffix(3))
        #expect(stream.cacheStats.evictions == 1)
        #expect(stream.cacheStats.memoryBytes == 128)
        #expect(try read(stream, .max, 3).isEmpty)
    }

    @Test func probeFallbackAndShortReadRecovery() throws {
        let origin = Origin()
        origin.use { request in
            guard let range = request.range else { return FetchResponse(status: 405) }
            if range.start == 64 {
                return FetchResponse(status: 206, headers: ["Content-Range": "bytes 64-127/256"],
                                     body: Data((64...70).map(UInt8.init)))
            }
            return nil
        }
        let stream = try open(origin)
        #expect(origin.requests[1].range?.headerValue == "bytes=0-0")
        #expect(try read(stream, 68, 10) == origin.bytes[68..<78])
        #expect(origin.requests.last?.range?.headerValue == "bytes=71-127")
    }

    @Test func offlineCacheReconnectAndCancellation() throws {
        let origin = Origin()
        let stream = try open(origin)
        _ = try stream.prefetchRange(offset: 0, length: 64)
        origin.use { _ in throw FetchError.transient }
        #expect(throws: RemoteError.offline) { try read(stream, 160, 4) }
        #expect(stream.transportState == .offline)
        #expect(try read(stream, 2, 2) == Data([2, 3]))
        origin.use(nil)
        #expect(try stream.probeReconnect() == .connected)
        stream.cancel()
        #expect(throws: RemoteError.cancelled) { try read(stream, 1, 2) }
        stream.resetCancel()
        #expect(try read(stream, 160, 4) == origin.bytes[160..<164])
    }

    @Test func validatorAndLengthChangesRejectStaleBytes() throws {
        let origin = Origin()
        let stream = try open(origin)
        _ = try read(stream, 0, 8)
        origin.use { _ in FetchResponse(status: 206, headers: ["ETag": "\"v2\""]) }
        #expect(throws: RemoteError.validatorMismatch) { try read(stream, 65, 1) }
        #expect(stream.cacheStats.chunks == 0)
        origin.use { _ in FetchResponse(status: 200, body: Data(count: 12)) }
        #expect(throws: RemoteError.sizeMismatch) { try read(stream, 2, 1) }
    }

    @Test func redirectsAndHeaderProtection() throws {
        let origin = Origin()
        origin.use { request in
            request.url.host == "media.example" ? FetchResponse(status: 302, headers: ["Location": "https://cdn.example/a"]) : nil
        }
        let builder = HttpRangeStream.builder("https://media.example/a?token=secret", fetcher: origin)
            .header("Authorization", "secret")
        let stream = try builder.open()
        #expect(origin.requests[1].headers.isEmpty)
        #expect(!String(reflecting: origin.requests[0]).contains("secret"))
        #expect(!String(reflecting: builder).contains("secret"))
        origin.use { _ in FetchResponse(status: 302, headers: ["Location": "http://bad.example/"]) }
        #expect(throws: RemoteError.redirectRejected) { try read(stream, 0, 8) }
        for raw in ["https://127.0.0.1/a", "https://169.254.169.254/", "https://[::1]/", "https://0177.0.0.1/",
                    "file:///etc/passwd", "https://metadata.google.internal/", "https://user:password@site.example/"] {
            #expect(throws: RemoteError.self) { try HttpRangeStream.builder(raw, fetcher: origin).open() }
        }
        #expect(throws: RemoteError.invalidHeader) { try builder.header("Range", "override").open() }
        #expect(throws: RemoteError.invalidHeader) { try builder.header("Token", "x\r\nHost: attacker").open() }
    }

    @Test func strictRangesAndFullBodyFallback() throws {
        let origin = Origin()
        var options = config
        options.requireRangeSupport = true
        let strict = try HttpRangeStream.builder("https://media.example/a.mp4", fetcher: origin).config(options).open()
        _ = try read(strict, 29, 1)
        #expect(origin.requests[1].maxBodyBytes == 64)
        origin.use { request in
            guard request.method == .get else { return nil }
            return FetchResponse(status: 200, body: Data((0..<256).map(UInt8.init)))
        }
        options.requireRangeSupport = false
        options.maxChunks = 4
        options.maxMemoryBytes = 256
        let fallback = try HttpRangeStream.builder("https://media.example/a.mp4", fetcher: origin).config(options).open()
        #expect(try read(fallback, 179, 6) == origin.bytes[179..<185])
        #expect(fallback.cacheStats.chunks == 4)
        #expect(try read(fallback, 10, 4) == origin.bytes[10..<14])
        #expect(origin.requests.count == 4)
    }

    @Test func protocolAndPayloadCeilings() throws {
        #expect(try ByteRange.parse("bytes=12-34").length == 23)
        #expect(try ContentRange.parse("bytes */0").totalLength == 0)
        #expect(throws: RemoteError.invalidRange) { try ContentRange.parse("bytes 1-7/7") }
        #expect(throws: RemoteError.invalidRange) { try ByteRange.parse("bytes=0-18446744073709551615") }
        let origin = Origin()
        var options = config
        options.maxFullResponseBytes = 128
        let stream = try HttpRangeStream.builder("https://media.example/a", fetcher: origin).config(options).open()
        origin.use { _ in FetchResponse(status: 200, body: Data(count: 256)) }
        #expect(throws: RemoteError.payloadTooLarge) { try read(stream, 0, 1) }
        origin.use { _ in FetchResponse(status: 206, headers: ["Content-Range": "bytes 1-63/256"], body: Data(count: 63)) }
        #expect(throws: RemoteError.invalidRange) { try read(stream, 0, 1) }
    }
}
