#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Image decoder liveness and resident bytes")
struct ImageDecodeLifetimeTests {
    private func key(_ index: UInt8) -> ImageId {
        ImageId(bytes: [UInt8](repeating: index, count: 32))
    }

    private final class Completion: Sendable {
        let finished: ImageWakeChannel<Bool>
        init(_ finished: ImageWakeChannel<Bool>) { self.finished = finished }
        deinit { finished.send(true) }
    }

    @Test func pendingFailureAndLazyMipStorage() throws {
        let gate = ImageDecodeGate()
        let cache = ImageCache()
        let pending = cache.request(
            id: key(0xa1), input: .gated(.rgba(4, 4, Data(repeating: 255, count: 64)), gate)
        )
        #expect(!pending.isAnimated && pending.decodedBytes == 0)
        gate.release()
        _ = try pending.wait().get()
        #expect(!pending.isAnimated && pending.decodedBytes == 64)
        let size = pending.withMip(1) { width, height, _ in [width, height] }
        #expect(size == [2, 2])
        #expect(pending.decodedBytes == 84)
        let bad = cache.load(Data("bad image".utf8))
        #expect(throws: ImageLoadError.self) { try bad.wait().get() }
        #expect(!bad.isAnimated && bad.decodedBytes == 0)
    }

    @Test func droppedGateDoesNotRunOrWakeAndReloadUsesFreshInput() throws {
        let gate = ImageDecodeGate()
        let callbacks = ImageWakeChannel<String>()
        let finished = ImageWakeChannel<Bool>()
        let cache = ImageCache(wake: { callbacks.send("wake") })
        var first: CachedImage? = cache.request(
            id: key(0xd1), input: .gated(.hook { [token = Completion(finished)] in
                withExtendedLifetime(token) { callbacks.send("decoded") }
                return .failure(DecodeFailure("the stale hook ran"))
            }, gate)
        )
        let pending = first.map { ImageDecoderPool.WeakState(state: $0.state, pixels: $0.pixels) }
        first = nil
        #expect(pending?.isWanted == false)
        let second = cache.request(id: key(0xd1), input: .rgba(1, 1, Data([123, 0, 0, 255])))
        gate.release()
        #expect(finished.recv(timeout: 10) == true)
        _ = try second.wait().get()
        #expect(second.pixels.rgbaBytes() == [123, 0, 0, 255])
        #expect(callbacks.recv(timeout: 10) == "wake")
        #expect(callbacks.tryRecv() == nil)
    }

    @Test func mountedPixelsKeepTheJobAlive() throws {
        let gate = ImageDecodeGate()
        let callbacks = ImageWakeChannel<Bool>()
        let cache = ImageCache(wake: { callbacks.send(true) })
        var handle: CachedImage? = cache.request(
            id: key(0xd2), input: .gated(.rgba(1, 1, Data([0, 0, 99, 255])), gate)
        )
        let pixels = try #require(handle?.pixels)
        let pending = handle.map { ImageDecoderPool.WeakState(state: $0.state, pixels: $0.pixels) }
        handle = nil
        #expect(pending?.isWanted == true)
        gate.release()
        #expect(callbacks.recv(timeout: 10) == true)
        #expect(pixels.rgbaBytes() == [0, 0, 99, 255])
        #expect(callbacks.tryRecv() == nil)
    }

    #if os(macOS) || os(Windows) || os(Linux)
    @Test func animationBytesReflectPosterAndEagerStorage() throws {
        let gif = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        let cache = ImageCache()
        let eager = cache.load(gif)
        _ = try eager.wait().get()
        // Each translucent frame retains its 5×3 base and first 2×1 reduction.
        let frameBytes = (5 * 3 + 2) * 4
        #expect(eager.isAnimated)
        #expect(eager.decodedBytes == 3 * frameBytes)
        let restricted = cache.loadWithLimits(gif, limits: .new().withMaxAlloc(120))
        _ = try restricted.wait().get()
        #expect(!restricted.isAnimated)
        #expect(restricted.decodedBytes == frameBytes)
        let scaled = cache.loadScaled(gif, sizePt: 2, scale: 1)
        _ = try scaled.wait().get()
        #expect(!scaled.isAnimated)
        #expect(scaled.decodedBytes == (2 + 1) * 4)
    }

    @Test func cancellationBetweenAnimatedFramesNeverFallsBackToStill() throws {
        let gif = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        var checks = 0
        let result = ImageCache.decodeEncoded(gif) {
            checks += 1
            return checks <= 3
        }
        #expect(result == nil)
        #expect((4...5).contains(checks))
    }
    #endif
}
#endif
