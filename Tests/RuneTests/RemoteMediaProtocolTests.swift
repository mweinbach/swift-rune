import Foundation
import Testing
@testable import Rune

@Suite("HTTP media protocol and URL policy")
struct RemoteMediaProtocolTests {
    @Test func byteAndContentRangesAreStrictAndOverflowSafe() throws {
        let range = try ByteRange(offset: 1024, length: 512)
        #expect(range.start == 1024 && range.end == 1535)
        #expect(range.endExclusive == 1536 && range.length == 512)
        #expect(!range.isEmpty && range.headerValue == "bytes=1024-1535")
        #expect(try ByteRange.parse(" BYTES= 1024-1535 ") == range)
        #expect(throws: RemoteError.invalidRange) { try ByteRange(start: 1, end: .max) }
        #expect(throws: RemoteError.invalidRange) { try ByteRange(offset: 0, length: 0) }
        #expect(throws: RemoteError.invalidRange) { try ByteRange(offset: .max, length: 2) }
        for value in ["items=0-10", "bytes=1-0", "bytes=+1-10", "bytes=0-1,10-11"] {
            #expect(throws: RemoteError.invalidRange) { try ByteRange.parse(value) }
        }
        let partial = try ContentRange.parse("bytes 0-1023/4096")
        #expect(partial.rangeLength == 1024 && partial.totalLength == 4096)
        let unknown = try ContentRange.parse("BYTES 100-199/*")
        #expect(unknown.rangeLength == 100 && unknown.totalLength == nil)
        let missing = try ContentRange.parse("bytes */4096")
        #expect(missing.range == nil && missing.totalLength == 4096)
        for value in ["", "items 0-10/20", "bytes 10-5/20", "bytes 0-20/20", "bytes 0-10/0",
                      "bytes 0-10/20 extra", "bytes -10/20", "bytes abc-def/20", "bytes */*"] {
            #expect(throws: RemoteError.invalidRange) { try ContentRange.parse(value) }
        }
    }

    @Test func strongAndWeakValidators() throws {
        let date = "Wed, 21 Oct 2025 07:28:00 GMT"
        let headers = ["ETag": "\"sha256-v1\"", "Last-Modified": date, "Accept-Ranges": "none, bytes"]
        var pinned = ResourceValidators(headers: headers)
        #expect(pinned.isStrongETag)
        #expect(pinned.ifRangeValue == "\"sha256-v1\"")
        #expect(pinned.acceptRangesBytes == true)
        try pinned.verifyAndMerge(.init(headers: headers))
        try pinned.verifyAndMerge(.init(etag: pinned.etag, lastModified: "changed"))
        #expect(throws: RemoteError.validatorMismatch) { try pinned.verifyAndMerge(.init(etag: "\"sha256-v2\"")) }
        #expect(throws: RemoteError.validatorMismatch) { try pinned.verifyAndMerge(.init(lastModified: "changed")) }
        #expect(pinned.lastModified == date)
        let weak = ResourceValidators(headers: ["ETag": " W/\"weak\" ", "Last-Modified": date])
        #expect(!weak.isStrongETag && weak.ifRangeValue == date)
    }

    @Test func headerWhitespaceAndOpaqueValidators() throws {
        let span = try ByteRange(start: 0, end: 5)
        #expect(try ByteRange.parse("\u{2003}bytes=\u{00A0}0-5 ") == span)
        #expect(try ContentRange.parse("\u{00A0}Bytes\r\n0-5/6\u{2003}").range == span)
        #expect(throws: RemoteError.invalidRange) { try ContentRange.parse("bytes\u{000B}0-5/6") }
        #expect(throws: RemoteError.invalidRange) { try ContentRange.parse("bytes 0-5\u{00A0}/6") }
        #expect(throws: RemoteError.invalidRange) { try ByteRange.parse("bytes=0-5\u{200B}") }
        #expect(parseRetryAfterSecs("\u{200B}3", maxDelay: 60) == nil)

        var pinned = ResourceValidators(headers: [("LAST-MODIFIED", "Tuesday"), ("Accept-Ranges", "none")])
        let first = ResourceValidators(headers: [
            ("ETag", "\"\u{00E9}\""), ("etag", "other"), ("Last-Modified", "Wednesday")
        ])
        try pinned.verifyAndMerge(first)
        #expect(pinned.etag == "\"\u{00E9}\"")
        #expect(pinned.lastModified == "Tuesday")
        #expect(pinned.acceptRangesBytes == false)
        let decomposed = ResourceValidators(etag: "\"e\u{0301}\"", lastModified: "Tuesday", acceptRangesBytes: false)
        #expect(pinned != decomposed)
        #expect(throws: RemoteError.validatorMismatch) { try pinned.verifyAndMerge(decomposed) }
        #expect(ResourceValidators(etag: "W/\u{0301}x").ifRangeValue == nil)
    }

    @Test func validatesFullPartialAndUnsatisfiableResponses() throws {
        let config = HttpRangeConfig(maxSingleFetchBytes: 4096, maxFullResponseBytes: 1024)
        let request = try ByteRange(start: 0, end: 99)
        func check(_ response: FetchResponse, _ size: UInt64 = 1000) throws -> ValidatedRangeBody {
            try response.validateRange(request, knownLength: size, config: config)
        }
        let body = Data(repeating: 7, count: 100)
        let ordinary = FetchResponse.partial(request, total: 1000, body: body)
        #expect(try check(ordinary) == .partial(start: 0, bytes: body, totalLength: 1000, truncated: false))
        let short = Data(body.prefix(40))
        #expect(try check(.partial(request, total: 1000, body: short)) ==
                .partial(start: 0, bytes: short, totalLength: 1000, truncated: true))
        #expect(throws: RemoteError.invalidRange) {
            try check(.partial(request, total: 1000, body: Data(count: 101)))
        }
        #expect(throws: RemoteError.invalidRange) {
            try check(ordinary.withHeader("Content-Range", "bytes 10-99/1000"))
        }
        #expect(throws: RemoteError.sizeMismatch) { try check(ordinary, 999) }
        #expect(try check(.ok(body), 100) == .full(body))
        #expect(throws: RemoteError.payloadTooLarge) {
            try check(.ok(body).withHeader("content-length", "50000000"))
        }
        #expect(throws: RemoteError.rangeUnsupported) {
            try FetchResponse.ok(body).validateRange(request, knownLength: 100, config: .init(requireRangeSupport: true))
        }
        #expect(try check(.notSatisfiable(512), 512) == .unsatisfiable(totalLength: 512))
        #expect(throws: RemoteError.validatorMismatch) { try check(FetchResponse(status: 412)) }
    }

    @Test func retryAfterAndMediaHints() {
        #expect(parseRetryAfterSecs("18446744073709551615", maxDelay: .seconds(UInt64.max))
                == .seconds(UInt64.max))
        #expect(parseRetryAfterSecs("1", maxDelay: .milliseconds(250)) == .milliseconds(250))
        #expect(parseRetryAfterSecs("1", maxDelay: .seconds(-1)) == nil)
        #expect(parseRetryAfterSecs(" 3 ", maxDelay: 15) == 3)
        #expect(parseRetryAfterSecs("999999", maxDelay: 15) == 15)
        for value in ["", "-5", "+5", "Wed, 21 Oct 2025", "18446744073709551616"] {
            #expect(parseRetryAfterSecs(value, maxDelay: 15) == nil)
        }
        let movie = inferMediaType(mime: nil, ext: nil, contentType: "video/quicktime; charset=binary", path: "/a/b")
        #expect(movie.mime == "video/quicktime" && movie.ext == "mov")
        let audio = inferMediaType(mime: nil, ext: nil, contentType: nil, path: "/media/track.m4a")
        #expect(audio.mime == "audio/mp4" && audio.ext == "m4a")
        let ogg = inferMediaType(mime: "audio/ogg", ext: ".OGG", contentType: nil, path: "/blob/hash")
        #expect(ogg.mime == "audio/ogg" && ogg.ext == "ogg")
    }

    @Test func mediaHintsUseOnlyTheLastPathComponent() {
        let directory = inferMediaType(mime: nil, ext: nil, contentType: nil, path: "/archive.ogg/")
        #expect(directory.mime == "video/mp4" && directory.ext == "mp4")
        let padded = inferMediaType(mime: nil, ext: nil, contentType: nil, path: "/data/track.FlAc\u{2003}")
        #expect(padded.mime == "audio/flac" && padded.ext == "flac")
        let override = inferMediaType(mime: " Audio/Custom ", ext: " ..M4A ", contentType: "video/webm", path: "/a.ogg")
        #expect(override.mime == "Audio/Custom" && override.ext == "m4a")
        let header = inferMediaType(mime: nil, ext: nil, contentType: "Audio/OGG;\u{0301}p", path: "/a.m4a")
        #expect(header.mime == "audio/ogg" && header.ext == "ogg")
        let opaque = inferMediaType(mime: nil, ext: nil, contentType: "Audio/ÙR", path: "/a.webm")
        #expect(opaque.mime == "audio/Ùr" && opaque.ext == "webm")
    }

    @Test func canonicalURLAndPeerValidation() throws {
        let https = try ValidatedUrl.parse("HTTPS://Media.Example.COM:443/clips/a.mp4?tok=1#t=10")
        #expect(https.scheme == .https && https.effectivePort == 443)
        #expect(https.path == "/clips/a.mp4" && https.pathAndQuery == "/clips/a.mp4?tok=1")
        #expect(https.asString == "https://media.example.com/clips/a.mp4?tok=1")
        #expect(try https.isSameOrigin(.parse("https://media.example.com/other")))
        #expect(try ValidatedUrl.parse("http://93.184.216.34:8080/video.mp4").port == 8080)
        let ipv6 = try ValidatedUrl.parse("https://[2606:2800:220:1:248:1893:25c8:1946]/clip.mp4")
        #expect(ipv6.host == "2606:2800:220:1:248:1893:25c8:1946")
        #expect(try ValidatedUrl.parse("https://[2001:4860:4860:0:0:0:0:8888]/").host == "2001:4860:4860::8888")
        try UrlPolicy.strict().validateIP("93.184.216.34")
        try UrlPolicy.strict().validateIP("2001:4860:4860::8888")
        #expect(throws: RemoteError.blockedHost) { try UrlPolicy.strict().validateIP("169.254.169.254") }
    }

    @Test func localAndObfuscatedAddresses() throws {
        let blocked = [
            "localhost", "sub.localhost", "localhost.", "printer.local", "metadata.google.internal", "metadata.goog",
            "127.0.0.1", "127.255.0.1", "10.0.0.1", "172.16.0.1", "192.168.1.50", "169.254.169.254",
            "0.0.0.0", "100.64.0.1", "[::1]", "[::]", "[fe80::1]", "[fc00::1]", "[fd12:3456::1]",
            "[::ffff:127.0.0.1]", "[::ffff:169.254.169.254]", "[64:ff9b::169.254.169.254]",
            "[2002:7f00:0001::1]", "[2001::1]", "[2001::4136:e378:8000:63bf:5601:5601]",
            "[2001:0:4136:e378:8000:63bf:80ff:fffe]", "2130706433", "0x7f000001", "0177.0.0.1",
        ]
        for host in blocked {
            #expect(throws: RemoteError.blockedHost) { try ValidatedUrl.parse("http://\(host)/clip.mp4") }
        }
        for raw in ["", "media.mp4", "file:///etc/passwd", "ftp://example.org/1", "data:video/mp4;base64,A",
                    "https://x\\@127.0.0.1/", "http://user:password@localhost", "https://ex.org/1\r\nX: h",
                    "http://[::bad::bad]/", "http://example.org:0", "https://example.org:99999"] {
            #expect(throws: RemoteError.self) { try ValidatedUrl.parse(raw, policy: .allowLocalDev) }
        }
        #expect(throws: RemoteError.invalidURL) { try ValidatedUrl.parse("http://a.example", policy: .httpsOnly) }
        _ = try ValidatedUrl.parse("http://127.0.0.1:3000/clip", policy: .allowLocalDev)
        _ = try ValidatedUrl.parse("http://localhost:8080/clip", policy: .allowLocalDev)
        let allow = UrlPolicy.strict().withAllowedHosts([" CDN.EXAMPLE.COM. "])
        _ = try ValidatedUrl.parse("https://cdn.example.com/clip", policy: allow)
        #expect(throws: RemoteError.blockedHost) { try ValidatedUrl.parse("https://other.example.com/", policy: allow) }
    }

    @Test func redirectsTrackOriginLoopAndHopLimit() throws {
        let start = try ValidatedUrl.parse("https://origin.example.com/v1/clip.mp4")
        var redirects = RedirectGuard(start)
        var policy = UrlPolicy.strict()
        policy.maxRedirects = 3
        let first = try redirects.step("/v2/clip.mp4", policy: policy)
        #expect(!first.crossOrigin && !first.stripCredentials && first.hop == 1)
        let next = try redirects.step("//cdn.example.net/blobs/abc", policy: policy)
        #expect(next.crossOrigin && next.stripCredentials && next.hop == 2)
        #expect(throws: RemoteError.redirectRejected) { try redirects.step("http://cdn.example.net/abc", policy: policy) }
        #expect(throws: RemoteError.blockedHost) { try redirects.step("https://169.254.169.254/", policy: policy) }
        #expect(throws: RemoteError.redirectRejected) { try redirects.step(start.asString, policy: policy) }
        let third = try redirects.step("?v=3", policy: policy)
        #expect(third.nextURL.pathAndQuery == "/blobs/abc?v=3")
        #expect(throws: RemoteError.redirectRejected) { try redirects.step("other.mp4", policy: policy) }
        policy.maxRedirects = 999
        #expect(policy.effectiveMaxRedirects == MAX_REDIRECTS_CAP)
    }

    @Test func redirectIdentityPreservesPathBytesAndOriginDots() throws {
        let policy = UrlPolicy.strict().withAllowedHosts(["video_cdn.example"])
        let base = try ValidatedUrl.parse("https://video_cdn.example/v1/caf\u{00E9}.mp4", policy: policy)
        var redirects = RedirectGuard(base)
        let decomposed = try redirects.step("cafe\u{0301}.mp4", policy: policy)
        #expect(!decomposed.crossOrigin)
        #expect(decomposed.nextURL.path.utf8.elementsEqual("/v1/cafe\u{0301}.mp4".utf8))
        #expect(throws: RemoteError.redirectRejected) { try redirects.step("caf\u{00E9}.mp4", policy: policy) }
        let absolute = try redirects.step("//video_cdn.example./clip", policy: policy)
        #expect(absolute.crossOrigin && absolute.stripCredentials)
        #expect(absolute.nextURL.host == "video_cdn.example.")
        #expect(try base.resolveRedirect("../new/代.mp4").pathAndQuery == "/v1/../new/代.mp4")

        let marks = try ValidatedUrl.parse("https://cdn.example/\u{0301}a?\u{0301}q#\u{0301}frag")
        #expect(marks.host == "cdn.example")
        #expect(marks.path == "/\u{0301}a")
        #expect(marks.pathAndQuery == "/\u{0301}a?\u{0301}q")
    }

    @Test func headersRejectInjectionAndDebugHidesCredentials() throws {
        try RemoteHeaders.validate(["X-Client": "abc", "Authorization": "Bearer xyz"], custom: true)
        for key in ["Bad Name", "Host", "Connection", "Transfer-Encoding", "Range", "Accept-Encoding"] {
            #expect(throws: RemoteError.invalidHeader) { try RemoteHeaders.validate([key: "override"], custom: true) }
        }
        #expect(throws: RemoteError.invalidHeader) { try RemoteHeaders.validate(["X": "1\r\nInjected: 1"], custom: true) }
        let url = try ValidatedUrl.parse("https://cdn.example/clip?token=secret")
        let request = FetchRequest(method: .get, url: url, headers: ["Authorization": "Bearer secret"])
        #expect(String(reflecting: request).contains("Authorization"))
        #expect(!String(reflecting: request).contains("secret"))
    }
}
