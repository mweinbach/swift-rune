import Foundation
import Testing
@testable import Rune

@Suite("Remote transport, reconnection and shared reads")
struct RemoteTransportTests: Sendable {
    private final class Clock: RemoteClock, @unchecked Sendable {
        private let lock = NSLock()
        private var elapsed: UInt64 = 0
        private var slept: UInt64 = 0
        var totalSlept: UInt64 { lock.withLock { slept } }
        func nowMS() -> UInt64 { lock.withLock { elapsed } }
        func advance(_ amount: UInt64) { lock.withLock { elapsed += amount } }
        func sleepCancellable(_ duration: TimeInterval, cancelled: @Sendable () -> Bool) -> Bool {
            guard !cancelled() else { return false }
            let ms = UInt64((duration * 1000).rounded())
            lock.withLock {
                elapsed += ms
                slept += ms
            }
            return !cancelled()
        }
    }

    private final class Origin: RangeFetcher, @unchecked Sendable {
        typealias Handler = @Sendable (FetchRequest, Int) throws -> FetchResponse?
        private let lock = NSLock()
        private var history: [FetchRequest] = []
        private var responses: Handler?
        private var observations: [TransportSnapshot] = []
        private weak var stream: HttpRangeStream?
        let data = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let clock = Clock()

        var requests: [FetchRequest] { lock.withLock { history } }
        var wakes: [TransportSnapshot] { lock.withLock { observations } }
        func respond(_ handler: Handler?) { lock.withLock { responses = handler } }
        func inspectStream(_ operation: (HttpRangeStream) -> Void) {
            if let stream = lock.withLock({ stream }) { operation(stream) }
        }

        func fetch(_ request: FetchRequest) throws -> FetchResponse {
            let (current, index) = lock.withLock {
                history.append(request)
                return (responses, history.count)
            }
            if let value = try current?(request, index) { return value }
            if let range = request.range {
                let bytes = data[Int(range.start)..<Int(range.endExclusive)]
                return .partial(range, total: UInt64(data.count), body: bytes).withETag("\"v1\"")
            }
            return .headOK(UInt64(data.count)).withContentType("video/mp4").withETag("\"v1\"")
        }

        func open(_ config: HttpRangeConfig) throws -> HttpRangeStream {
            let stream = try HttpRangeStream.builder("https://origin.example/clip.mp4?private=token", fetcher: self)
                .header("Authorization", "Bearer secret")
                .header("X-Client", "swift")
                .config(config).clock(clock)
                .waker { [weak self] in
                    guard let self else { return }
                    self.inspectStream { stream in
                        let value = stream.transportSnapshot
                        self.lock.withLock { self.observations.append(value) }
                    }
                }
                .open()
            lock.withLock { self.stream = stream }
            return stream
        }
    }

    private var config: HttpRangeConfig {
        HttpRangeConfig(
            cache: .init(chunkSize: 256, maxMemoryBytes: 2048, maxChunks: 16),
            prefetch: .init(lookaheadChunks: 2, maxCoalesceChunks: 4, maxCoalesceGapBytes: 128),
            requestTimeout: 5, maxSingleFetchBytes: 4096, maxFullResponseBytes: 4096
        )
    }

    private func read(_ stream: any ByteStream, _ offset: UInt64, _ count: Int) throws -> Data {
        var data = Data(count: count)
        let size = try data.withUnsafeMutableBytes { try stream.read(at: offset, into: $0) }
        return Data(data.prefix(size))
    }

    @Test func readsAcrossThirtySecondOutageWithDeterministicTime() throws {
        let origin = Origin()
        let stream = try origin.open(config)
        #expect(try read(stream, 0, 256) == origin.data.prefix(256))
        origin.clock.advance(1000)
        origin.respond { [clock = origin.clock] _, _ in
            if (1000..<31_000).contains(clock.nowMS()) { throw FetchError.timeout("outage") }
            return nil
        }
        #expect(try read(stream, 1024, 256) == origin.data[1024..<1280])
        let recovered = stream.transportSnapshot
        #expect(recovered.state.isConnected)
        #expect(recovered.totalReconnects == 1 && recovered.consecutiveFailures == 0)
        #expect(recovered.currentOutageMS == 0 && recovered.totalBytesFetched == 512)
        #expect(origin.clock.totalSlept >= 30_000)
        #expect(origin.wakes.contains { $0.state.isReconnecting })
        #expect(origin.wakes.contains { $0.state.isOffline })
        #expect(origin.wakes.contains { $0.state.isBuffering })
    }

    @Test func retryWindowCapsServerDelayAndOfflineUsesRetainedBytes() throws {
        let origin = Origin()
        var config = config
        config.reconnect = .init(offlineThreshold: 0.2, maxRetryWindow: 2)
        let stream = try origin.open(config)
        _ = try read(stream, 0, 256)
        origin.respond { _, _ in .init(status: 503, headers: ["Retry-After": "900"]) }
        #expect(throws: RemoteError.offline) { try read(stream, 1024, 256) }
        let stopped = stream.transportSnapshot
        #expect(stopped.state.isOffline && stopped.cachedReadsAvailable)
        #expect(stopped.currentOutageMS == 2_000 && origin.clock.totalSlept == 2_000)
        #expect(try read(stream, 64, 128) == origin.data[64..<192])
        #expect(try stream.probeReconnect().isOffline)
        #expect(origin.clock.totalSlept == 2_000)
        origin.respond(nil)
        #expect(try stream.probeReconnect().isConnected)
        #expect(origin.requests.last?.range?.headerValue == "bytes=0-0")
        #expect(try read(stream, 1024, 256) == origin.data[1024..<1280])
    }

    @Test func staleOfflineReadsCanBeDisabled() throws {
        let origin = Origin()
        var config = config
        config.cache.staleWhileOffline = false
        config.reconnect.maxAttemptsPerRead = 1
        let stream = try origin.open(config)
        _ = try read(stream, 0, 64)
        origin.respond { _, _ in throw FetchError.dns("no DNS") }
        #expect(throws: RemoteError.offline) { try read(stream, 1024, 64) }
        #expect(throws: RemoteError.offline) { try read(stream, 0, 64) }
        origin.respond(nil)
        #expect(try read(stream, 0, 64) == origin.data.prefix(64))
        #expect(stream.transportSnapshot.totalReconnects == 1)
    }

    @Test func segmentCapTruncationAndSuffixRetry() throws {
        let origin = Origin()
        let data = origin.data
        origin.respond { request, index in
            guard let range = request.range else { return nil }
            let clipped = try ByteRange(start: range.start, end: min(range.start + 95, range.end))
            let end = index == 2 ? 40 : Int(clipped.endExclusive)
            return .partial(clipped, total: UInt64(data.count), body: data[Int(clipped.start)..<end])
        }
        let stream = try origin.open(config)
        #expect(try read(stream, 0, 256) == origin.data.prefix(256))
        #expect(origin.requests.compactMap(\.range).map(\.headerValue) ==
                ["bytes=0-255", "bytes=40-255", "bytes=136-255", "bytes=232-255"])
        #expect(stream.transportSnapshot.totalBytesFetched == 256)
        #expect(origin.clock.totalSlept == 100)
        origin.respond { request, _ in
            guard let start = request.range?.start else { return nil }
            return .partial(try ByteRange(start: start, end: start), total: UInt64(data.count), body: Data([1]))
        }
        #expect(throws: RemoteError.invalidRange) { try read(stream, 2048, 80) }
        #expect(stream.transportState.isError)
    }

    @Test func permanentRedirectCarriesOnlySafeHeadersIntoFutureReads() throws {
        let origin = Origin()
        origin.respond { request, _ in
            if request.url.host == "origin.example" { return .redirect(308, location: "https://cdn.example/blob") }
            return nil
        }
        let stream = try origin.open(config)
        #expect(stream.validatedURL.host == "origin.example")
        #expect(stream.effectiveURL.host == "cdn.example")
        _ = try read(stream, 3900, 128)
        #expect(origin.requests.count == 3)
        for request in origin.requests.dropFirst() {
            #expect(request.url.host == "cdn.example")
            #expect(request.headers == ["X-Client": "swift"])
        }
        #expect(try read(stream.mediaStream(), 3920, 64) == origin.data[3920..<3984])
        #expect(origin.requests.count == 3)
        #expect(stream.cacheStats.memoryHits >= 1 && stream.cacheStats.diskBytes == 0)
    }

    @Test func staleResponseAndProbeInvalidation() throws {
        let origin = Origin()
        let stream = try origin.open(config)
        _ = try read(stream, 0, 64)
        origin.respond { _, _ in .init(status: 412) }
        #expect(throws: RemoteError.validatorMismatch) { try stream.probeReconnect() }
        #expect(stream.cacheStats.invalidations == 1 && stream.cacheStats.memoryBytes == 0)
        origin.respond { _, _ in throw FetchError.tls("invalid peer") }
        #expect(throws: RemoteError.transport) { try read(stream, 100, 12) }
        #expect(stream.transportSnapshot.lastErrorMessage != nil)
        origin.respond { _, _ in throw FetchError.cancelled() }
        #expect(throws: RemoteError.cancelled) { try read(stream, 100, 12) }
    }

    @Test func prefetchStopsAtASeekAndOnlyReportsOriginBytes() throws {
        let origin = Origin()
        let stream = try origin.open(config)
        origin.respond { [weak origin] request, _ in
            if request.method == .get { origin?.inspectStream { $0.notifySeek(3072) } }
            return nil
        }
        #expect(try stream.prefetchRange(offset: 0, length: 3000) == 1024)
        #expect(origin.requests.count == 2)
        #expect(try stream.prefetchRange(offset: 0, length: 512) == 0)
        #expect(try read(stream, 500, 300) == origin.data[500..<800])
        #expect(origin.requests.count == 2)
    }

    @Test func resetCannotReviveAnInFlightCancelledRequest() throws {
        let origin = Origin()
        let stream = try origin.open(config)
        origin.respond { [weak origin] _, _ in
            origin?.inspectStream { $0.cancel(); $0.resetCancel() }
            return nil
        }
        #expect(throws: RemoteError.cancelled) { try read(stream, 0, 256) }
        #expect(!stream.isCancelled && stream.cacheStats.memoryChunks == 0)
        origin.respond(nil)
        #expect(try read(stream, 0, 256) == origin.data.prefix(256))
        stream.cancel()
        #expect(throws: RemoteError.cancelled) { try read(stream, 0, 10) }
    }

    @Test func explicitLengthCanSkipProbeAndBuilderOverridesCompose() throws {
        let origin = Origin()
        var config = config
        config.probeOnOpen = false
        let stream = try HttpRangeStream.builder("https://origin.example/entry", fetcher: origin)
            .config(config).mime("audio/ogg").ext(".OGG").urlPolicy(.httpsOnly)
            .cacheConfig(config.cache).reconnectPolicy(config.reconnect).prefetchConfig(config.prefetch)
            .totalLength(4096).etag("\"v1\"").waker(Waker()).open()
        #expect(stream.transportState == .idle && origin.requests.isEmpty)
        #expect(stream.ext == "ogg" && stream.mime == "audio/ogg")
        #expect(try read(stream, 4090, 32) == origin.data.suffix(6))
        #expect(origin.requests.first?.ifRange == "\"v1\"")
    }

    @Test func concurrentReadersShareTheSameOriginMiss() async throws {
        let origin = Origin()
        let stream = try origin.open(config)
        let values = try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<12 {
                group.addTask { try read(stream, 3, 32) }
            }
            var output: [Data] = []
            for try await data in group { output.append(data) }
            return output
        }
        #expect(values.count == 12)
        #expect(values.allSatisfy { $0 == origin.data[3..<35] })
        #expect(origin.requests.count == 2)
    }

    @Test func retriesKeepWholeMillisecondsAcrossSecondsConversions() {
        let policy = ReconnectPolicy(initialBackoff: 4.095, maxBackoff: 6.086, offlineThreshold: 4.095,
                                     maxRetryWindow: 8.19, maxRetryAfter: 4.006)
        #expect(policy.backoffForAttempt(1) == 4.095)
        #expect(policy.backoffDuration(forAttempt: 1, retryAfter: .seconds(5)) == .milliseconds(4_095))
        #expect(ReconnectPolicy().backoffDuration(forAttempt: 1, retryAfter: .nanoseconds(100_000_001))
                == .nanoseconds(100_000_001))
        #expect(ReconnectPolicy.milliseconds(4.094_999_999) == 4_094)
        var transport = TransportMachine(policy: policy)
        _ = transport.onTransientFailure(nowMS: 4_095, readStartedMS: 0, readAttempt: 1, cachedReadsAvailable: false)
        #expect(transport.snapshot(nowMS: 4_095).backoffMS == 4_095)
        _ = transport.onTransientFailure(nowMS: 8_189, readStartedMS: 0, readAttempt: 2, cachedReadsAvailable: true)
        #expect(transport.state.isReconnecting)
        #expect(transport.snapshot(nowMS: 8_189).backoffMS == 1)
    }

    @Test func transportReducerTokensAndBounds() throws {
        let policy = ReconnectPolicy()
        #expect(policy.backoffForAttempt(0) == 0.1)
        #expect(policy.backoffForAttempt(4) == 0.8)
        #expect(policy.backoffForAttempt(.max) == 4)
        #expect(policy.backoffForAttempt(.max, retryAfter: 45) == 15)
        #expect(throws: RemoteError.invalidConfig) { try ReconnectPolicy(maxBackoff: 0.01).validate() }
        var machine = TransportMachine(policy: policy)
        let before = machine.snapshot(nowMS: 0)
        let first = machine.beginFetch()
        let repeated = machine.beginFetch()
        #expect(first && !repeated)
        let result = machine.onTransientFailure(nowMS: 25, readStartedMS: 0, readAttempt: 1, cachedReadsAvailable: true)
        let snapshot = machine.snapshot(nowMS: 250)
        #expect(snapshot.currentOutageMS == 225 && snapshot.backoffMS == 100)
        #expect(snapshot.attemptToken > before.attemptToken)
        #expect(result == .retry(attempt: 1, backoff: 0.1, token: snapshot.attemptToken))
        let connected = machine.onSuccess(bytes: .max)
        let stillConnected = machine.onSuccess(bytes: 8)
        #expect(connected && !stillConnected)
        #expect(machine.snapshot(nowMS: 999).totalBytesFetched == UInt64.max)
        #expect(RemoteError.httpStatus(404).ioErrorKind == .notFound)
    }
}
