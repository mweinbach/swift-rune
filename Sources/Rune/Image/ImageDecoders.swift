import Foundation

// MARK: - Image Decoder Threads & Inline RGBA (`rune::image` `DECODERS`, `INLINE_RGBA_PIXELS`, `Input`, `decoders`)

/// Decoder threads for the process, at most one per core (`image.rs` `DECODERS`).
public let IMAGE_DECODERS: Int = 4

/// Straight RGBA images up to this many pixels (64 x 64) finish on the calling thread
/// (`image.rs` `INLINE_RGBA_PIXELS`).
public let INLINE_RGBA_PIXELS: UInt64 = 64 * 64

/// Stack size for `rune-images` decoder threads (8 MiB, matching `MAX_SVG_DEPTH = 512`, `#1139`).
public let IMAGE_DECODER_STACK_BYTES: Int = 8 * 1024 * 1024

/// A decoder failure that, upstream, unwinds as a Rust panic (a codec bug). Swift cannot
/// unwind a trap, so a decoder that would panic throws this instead; `decodeCaught` turns it
/// into the image's error exactly as `catch_unwind` does (`image.rs` `Input::decode_caught`).
struct ImageDecoderPanic: Error, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Test-only gate a decode waits on before it runs (`image.rs` `Input::Gated`'s
/// `mpsc::Receiver<()>`): `release()` lets exactly one waiting decode proceed.
#if !os(WASI)
final class ImageDecodeGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    init() {}

    /// `release.send(())`.
    func release() { semaphore.signal() }

    /// `release.recv()`.
    func wait() { semaphore.wait() }
}
#endif

/// What an `ImageCache` request decodes (`image.rs` `Input`).
indirect enum ImageDecodeInput: Sendable {
    /// `ImageCache.load(_:)` bytes (`Input::Encoded`).
    case encoded(Data)
    /// `ImageCache.loadWithLimits(_:limits:)` (`Input::EncodedLimited`).
    case encodedLimited(Data, ImageLimits)
    /// `ImageCache.loadScaled(_:sizePt:scale:)` (`Input::EncodedScaled`).
    case encodedScaled(Data, UInt32)
    /// `ImageCache.loadScaledWithLimits(_:sizePt:scale:limits:)` (`Input::EncodedScaledLimited`).
    case encodedScaledLimited(Data, UInt32, ImageLimits)
    /// `ImageCache.svg(_:sizePt:scale:)` (`Input::Svg`).
    case svg(Data, UInt32)
    /// `ImageCache.file(_:sizePt:scale:)` (`Input::File`).
    case file(URL, UInt32)
    /// `ImageCache.themedIcon(...)` (`Input::ThemedIcon`).
    case themedIcon(names: [String], theme: String?, nominalPx: UInt32, scale: UInt32, rasterPx: UInt32, dataDirs: [URL]?)
    /// Straight-alpha sRGB RGBA8 (`Input::Rgba`).
    case rgba(UInt32, UInt32, Data)
    /// A decoder that panics, standing in for a codec bug (`#[cfg(test)] Input::Panic`).
    case panic
    /// A decode that waits on `gate` first (`#[cfg(test)] Input::Gated`).
    #if !os(WASI)
    case gated(ImageDecodeInput, ImageDecodeGate)
    #endif
    /// Test-only hook closure (`#[cfg(test)] Input::Hook`).
    case hook(@Sendable () -> Result<DecodedImage, DecodeFailure>)

    /// The straight RGBA size, for the inline-finish check in `ImageCache::request_set`.
    var rgbaPixelCount: UInt64? {
        if case .rgba(let w, let h, _) = self { return UInt64(w) * UInt64(h) }
        return nil
    }

    /// `Input::decode` with liveness check so abandoned decodes stop early (`#2785`).
    func decode(alive: () -> Bool) throws -> Result<DecodedImage, DecodeFailure>? {
        guard alive() else { return nil }
        switch self {
        case .encoded(let bytes):
            return ImageCache.decodeEncoded(bytes, maxPx: nil, limits: .new(), alive: alive)
        case .encodedLimited(let bytes, let limits):
            return ImageCache.decodeEncoded(bytes, maxPx: nil, limits: limits, alive: alive)
        case .encodedScaled(let bytes, let maxPx):
            return ImageCache.decodeEncoded(bytes, maxPx: maxPx, limits: .new(), alive: alive)
        case .encodedScaledLimited(let bytes, let maxPx, let limits):
            return ImageCache.decodeEncoded(bytes, maxPx: maxPx, limits: limits, alive: alive)
        case .svg(let bytes, let px):
            do {
                let (w, h, intrinsic, rgba) = try ImageCache.rasterizeSVGWithIntrinsic(bytes, targetMaxSide: px, limits: .new())
                guard alive() else { return nil }
                return .success(try ImageCache.buildMipDecoded(id: "svg", width: w, height: h, data: rgba, intrinsicSize: intrinsic))
            } catch let err as ImageLoadError {
                return .failure(DecodeFailure(err, isNotFound: false))
            } catch {
                return .failure(DecodeFailure(String(describing: error), isNotFound: false))
            }
        case .file(let url, let px):
            return ImageCache.decodeLocalFile(url, pixelSize: px, alive: alive)
        case .themedIcon(let names, let theme, let nominalPx, let scale, let rasterPx, let customDirs):
            if let dirs = customDirs {
                return FreedesktopIconTheme.decodeThemedIconIn(
                    names: names, theme: theme, nominalPx: nominalPx, scale: scale, rasterPx: rasterPx, dataDirs: dirs, home: nil
                )
            }
            #if os(Linux)
            let dirs = FreedesktopIconTheme.dataDirs()
            let home = ProcessInfo.processInfo.environment["HOME"].flatMap { !$0.isEmpty ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            return FreedesktopIconTheme.decodeThemedIconIn(
                names: names, theme: theme, nominalPx: nominalPx, scale: scale, rasterPx: rasterPx, dataDirs: dirs, home: home
            )
            #else
            return .failure(.notFound("themed icons are only supported on Linux"))
            #endif
        case .rgba(let w, let h, let bytes):
            return ImageCache.land(url: "rgba", fetched: .rgba(width: w, height: h, data: bytes), pixelSize: max(w, h))
                .mapError { DecodeFailure($0, isNotFound: false) }
        case .panic:
            throw ImageDecoderPanic("decoder bug")
        #if !os(WASI)
        case .gated(let input, let gate):
            gate.wait()
            guard alive() else { return nil }
            return try input.decode(alive: alive)
        #endif
        case .hook(let fn):
            return fn()
        }
    }

    /// `decode`, with a panic in a codec failing this image instead of unwinding the worker.
    func decodeCaught(alive: () -> Bool = { true }) -> Result<DecodedImage, DecodeFailure>? {
        do {
            return try decode(alive: alive)
        } catch let panic as ImageDecoderPanic {
            return .failure(DecodeFailure(ImageLoadError("image decoder panicked: \(panic.message)"), isNotFound: false))
        } catch {
            return .failure(DecodeFailure(ImageLoadError("image decoder panicked: no message"), isNotFound: false))
        }
    }
}

/// Shared process decoder workers (`rune-images`) with 8 MiB stack size (`#1139`) that drain
/// the shared queue and exit cleanly when idle so no permanent threads linger (`#1064`).
final class ImageDecoderPool: @unchecked Sendable {
    enum JobTarget: Sendable {
        case image(WeakState)
        case pixels(WeakPixelsTarget, ticket: UInt64)
    }

    final class WeakState: @unchecked Sendable {
        weak var state: CachedImageState?
        weak var pixels: Pixels?
        init(state: CachedImageState, pixels: Pixels) {
            self.state = state
            self.pixels = pixels
        }
        var isWanted: Bool { state != nil }
    }

    final class WeakPixelsTarget: @unchecked Sendable {
        weak var pixels: Pixels?
        init(_ pixels: Pixels) { self.pixels = pixels }
        func isCurrent(_ ticket: UInt64) -> Bool {
            pixels?.isCurrentTicket(ticket) ?? false
        }
    }

    struct Job: Sendable {
        let target: JobTarget
        let input: ImageDecodeInput
        let wake: @Sendable () -> Void

        init(image: CachedImage, input: ImageDecodeInput, wake: @escaping @Sendable () -> Void) {
            self.target = .image(WeakState(state: image.state, pixels: image.pixels))
            self.input = input
            self.wake = wake
        }

        init(pixels: Pixels, ticket: UInt64, input: ImageDecodeInput, wake: @escaping @Sendable () -> Void) {
            self.target = .pixels(WeakPixelsTarget(pixels), ticket: ticket)
            self.input = input
            self.wake = wake
        }
    }

    static let shared = ImageDecoderPool()

    #if os(WASI)
    let threadCount = 1

    func submit(_ job: Job) {
        switch job.target {
        case .image(let weak):
            guard let state = weak.state, let pixels = weak.pixels else { return }
            if BrowserImageCodec.enabled, case .encoded(let bytes) = job.input {
                if let image = try? AnimatedPNG.decodeIfAnimated(bytes, id: "image", maxDimension: nil) {
                    state.resolve(with: .success(image), into: pixels)
                    job.wake()
                    return
                }
                BrowserImageCodec.submit(.bytes(bytes), name: "image") { result in
                    state.resolve(with: result.mapError { DecodeFailure($0) }, into: pixels)
                    job.wake()
                }
                return
            }
            if let result = job.input.decodeCaught(alive: { weak.isWanted }) {
                state.resolve(with: result, into: pixels)
                job.wake()
            }
        case .pixels(let weakTarget, let ticket):
            guard weakTarget.isCurrent(ticket) else { return }
            if case .success(let decoded) = job.input.decodeCaught(alive: { weakTarget.isCurrent(ticket) }),
               weakTarget.pixels?.storeMipsIfCurrent(ticket: ticket, image: decoded) == true {
                job.wake()
            }
        }
    }
    #else
    private let lock = NSLock()
    private var jobs = QueueDeque<@Sendable () throws -> Void>()
    private var activeWorkers = 0
    /// `DECODERS.min(available_parallelism)`.
    let threadCount: Int

    private init() {
        threadCount = min(IMAGE_DECODERS, max(1, ProcessInfo.processInfo.activeProcessorCount))
    }

    func submit(_ job: Job) {
        enqueue {
            switch job.target {
            case .image(let weak):
                guard weak.isWanted else { return }
                guard let result = job.input.decodeCaught(alive: { weak.isWanted }) else { return }
                guard let state = weak.state, let pixels = weak.pixels else { return }
                state.resolve(with: result, into: pixels)
                job.wake()
            case .pixels(let weakTarget, let ticket):
                guard weakTarget.isCurrent(ticket) else { return }
                guard let result = job.input.decodeCaught(alive: { weakTarget.isCurrent(ticket) }),
                      case .success(let decoded) = result,
                      let pixels = weakTarget.pixels else { return }
                if pixels.storeMipsIfCurrent(ticket: ticket, image: decoded) {
                    job.wake()
                }
            }
        }
    }

    func enqueue(_ work: @escaping @Sendable () -> Void) {
        enqueueThrowing { work() }
    }

    /// Enqueues a work closure that may throw; `DecodeGuard` ensures abnormal exit never leaks
    /// `activeWorkers` slots and respawns a replacement worker when jobs remain (`decode.rs`, r573).
    func enqueueThrowing(_ work: @escaping @Sendable () throws -> Void) {
        let shouldSpawn: Bool = lock.withLock {
            jobs.pushBack(work)
            if activeWorkers < threadCount {
                activeWorkers += 1
                return true
            }
            return false
        }
        guard shouldSpawn else { return }
        spawn { [self] in decodeJobs() }
    }

    private func spawn(_ body: @escaping @Sendable () -> Void) {
        let thread = Thread {
            Thread.current.name = "rune-images"
            body()
        }
        thread.stackSize = IMAGE_DECODER_STACK_BYTES
        thread.start()
    }

    /// Drains queued decode jobs and exits when the queue empties so idle decoder threads
    /// do not keep their 8 MiB stacks or allocator arenas resident (`#1064`, `#1139`).
    /// Includes a `DecodeGuard` defer matching `decode.rs` (`1a3eb449f`).
    private func decodeJobs() {
        var guardActive = true
        defer {
            if guardActive {
                let respawn: Bool = lock.withLock {
                    if jobs.isEmpty {
                        activeWorkers = max(0, activeWorkers - 1)
                        return false
                    }
                    return true
                }
                if respawn {
                    spawn { [self] in decodeJobs() }
                }
            }
        }
        while true {
            let work: (@Sendable () throws -> Void)? = lock.withLock {
                if let next = jobs.popFront() {
                    return next
                }
                activeWorkers = max(0, activeWorkers - 1)
                guardActive = false
                return nil
            }
            guard let work else { return }
            do {
                try work()
            } catch {
                // Leave `guardActive = true` so `defer` decrements or respawns cleanly.
                return
            }
        }
    }

    internal var activeWorkerCountForTest: Int {
        lock.withLock { activeWorkers }
    }
    #endif
}
