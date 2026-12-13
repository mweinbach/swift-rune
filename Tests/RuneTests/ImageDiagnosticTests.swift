import Foundation
import Testing
@testable import Rune

@Suite("Image decode diagnostics and worker recovery")
struct ImageDiagnosticTests {
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Diagnostic] = []
        private var completed: [String] = []

        var messages: [Diagnostic] { lock.withLock { entries } }
        var order: [String] { lock.withLock { completed } }

        func record(_ event: String) { lock.withLock { completed.append(event) } }

        func listen(threadOnly: Bool = true) -> DiagnosticGuard {
            let target = ObjectIdentifier(Thread.current)
            return tapDiagnostics { [self] event in
                guard event.subsystem == .image, !threadOnly || ObjectIdentifier(Thread.current) == target else { return }
                lock.withLock { entries.append(event) }
            }
        }
    }

    @Test func decoderPanicProducesOneStructuredDiagnostic() throws {
        let events = Events()
        let tap = events.listen()
        defer { tap.cancel() }
        let result = try #require(ImageDecodeInput.panic.decodeCaught())
        guard case .failure(let failure) = result else {
            Issue.record("Expected decoder failure")
            return
        }
        let message = try #require(events.messages.first)
        #expect(events.messages.count == 1)
        #expect(message.code == .imageDecodePanic && message.severity == .error)
        #expect(message.window == nil)
        #expect(message.message == failure.error.description)
        #expect(message.message.contains("decoder bug"))
        _ = ImageDecodeInput.encoded(Data([1, 2, 3])).decodeCaught()
        #expect(events.messages.count == 1)
    }

    @Test func pixelFailureDoesNotWakeOrReplaceThePreviousFrame() throws {
        let events = Events()
        let tap = events.listen()
        defer { tap.cancel() }
        let pixels = Pixels()
        pixels.set(width: 1, height: 1, rgba: [11, 22, 33, 255])
        let weak = ImageDecoderPool.WeakPixelsTarget(pixels)
        let old = pixels.advanceTicket()
        let ticket = pixels.advanceTicket()
        weak.finish(.failure(DecodeFailure("obsolete")), ticket: old, wake: { events.record("obsolete") })
        weak.finish(nil, ticket: ticket, wake: { events.record("cancelled") })
        #expect(events.messages.isEmpty)
        weak.finish(.failure(DecodeFailure("bad pixels")), ticket: ticket, wake: { events.record("current") })
        #expect(events.order.isEmpty)
        #expect(pixels.rgbaBytes() == [11, 22, 33, 255])
        let failure = try #require(events.messages.first)
        #expect(failure.code == .imagePixelUpdateDropped && failure.severity == .error)
        #expect(failure.message.contains("bad pixels"))
        #expect(events.messages.count == 1)
    }

    #if !os(WASI)
    private enum Fault: Error { case thread, decode }

    /// Delay the first successful drain so a second spawn or replacement
    /// can fail deterministically while the original worker owns a slot.
    private final class Staged: @unchecked Sendable {
        private let lock = NSLock()
        private var task: (@Sendable () -> Void)?

        func start(_ name: String, _ work: @escaping @Sendable () -> Void) throws {
            try lock.withLock {
                guard task == nil else { throw Fault.thread }
                task = work
            }
        }

        func drain() {
            let run = lock.withLock { task }
            run?()
            lock.withLock { task = nil }
        }
    }

    @Test func lastWorkerStartFailureSettlesPendingImages() throws {
        let events = Events()
        let tap = events.listen()
        defer { tap.cancel() }
        let workers = ImageWorkerQueue(spawn: { _, _ in throw Fault.thread })
        let pool = ImageDecoderPool(workers: workers)
        let image = CachedImage(id: ImageId(bytes: [UInt8](repeating: 7, count: 32)), pixels: Pixels())
        let started = pool.submit(.init(
            image: image,
            input: .hook {
                events.record("decoded")
                return .failure(DecodeFailure("unexpected"))
            },
            wake: { events.record("wake") }
        ))
        #expect(!started)
        #expect(events.order == ["wake"])
        #expect(image.error == ImageLoadError("image worker stopped"))
        #expect(workers.activeCount == 0)
        let message = try #require(events.messages.first)
        #expect(message.code == .imageWorkerUnavailable && message.severity == .error)
        #expect(message.message.contains("could not start"))
    }

    @Test func remainingWorkerDrainsJobsAfterAdditionalStartFailure() throws {
        let staged = Staged()
        let events = Events()
        let tap = events.listen()
        defer { tap.cancel() }
        let workers = ImageWorkerQueue(capacity: 2, spawn: staged.start)
        let first = workers.enqueue { events.record("first") }
        let second = workers.enqueue({ events.record("second") }, unavailable: { events.record("abandoned") })
        #expect(first && second)
        #expect(workers.activeCount == 1)
        staged.drain()
        #expect(events.order == ["first", "second"])
        #expect(workers.activeCount == 0)
        let message = try #require(events.messages.first)
        #expect(message.code == .imageWorkerUnavailable && message.severity == .degraded)
    }

    @Test func failedReplacementReleasesEveryPendingTicketAndAllowsRetry() throws {
        let staged = Staged()
        let events = Events()
        let tap = events.listen()
        defer { tap.cancel() }
        let workers = ImageWorkerQueue(capacity: 1, spawn: staged.start)
        workers.enqueue { throw Fault.decode }
        workers.enqueue({ events.record("ran") }, unavailable: { events.record("a") })
        workers.enqueue({ events.record("ran") }, unavailable: { events.record("b") })
        staged.drain()
        #expect(events.order == ["a", "b"])
        #expect(workers.activeCount == 0)
        let message = try #require(events.messages.first)
        #expect(message.message.contains("could not respawn"))
        #expect(message.severity == .error)
        workers.enqueue { events.record("retry") }
        staged.drain()
        #expect(events.order == ["a", "b", "retry"])
    }

    @Test func lottieWorkerPanicUsesTheSameDiagnosticAsOtherCodecs() throws {
        let events = Events()
        let tap = events.listen(threadOnly: false)
        defer { tap.cancel() }
        let cache = LottieCache()
        let key = LottieId(bytes: [UInt8](repeating: 5, count: 32))
        let handle = cache.loadAsync(key) { throw ImageDecoderPanic("broken resolver") }
        #expect(throws: LottieError.self) { try handle.wait() }
        let message = try #require(events.messages.first(where: { $0.message.contains("broken resolver") }))
        #expect(message.severity == .error && message.code == .imageDecodePanic)
        #expect(handle.error == .io(message.message))
    }
    #endif
}
