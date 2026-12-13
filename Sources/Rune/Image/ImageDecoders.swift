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
    case fileLimited(URL, UInt32, ImageLimits)
    case blocks(Blocks)
    case fileScaled(URL, UInt32, ImageLimits)
    case appIcon(URL, nominalPx: UInt32, scale: UInt32, rasterPx: UInt32)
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
    func decode(register: KTX2Codec.Registrar? = nil, alive: () -> Bool) throws -> Result<DecodedImage, DecodeFailure>? {
        guard alive() else { return nil }
        switch self {
        case .blocks(let blocks):
            do { return .success(try DecodedImage(id: "blocks", blocks: blocks, limits: .new())) }
            catch { return .failure(DecodeFailure(String(describing: error))) }
        case .fileLimited(let path, let px, let limits):
            return ImageCache.decodeLocalFile(path, pixelSize: px, limits: limits, alive: alive)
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
        case .fileScaled(let url, let px, let limits):
            return ImageCache.decodeLocalFile(url, pixelSize: px, scaledLimits: limits, register: register, alive: alive)
        case .appIcon(let path, let nominalPx, let scale, let rasterPx):
            return ApplicationIcon.decode(path, nominalPx: nominalPx, scale: scale, rasterPx: rasterPx)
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
    func decodeCaught(register: KTX2Codec.Registrar? = nil, alive: () -> Bool = { true }) -> Result<DecodedImage, DecodeFailure>? {
        do {
            return try decode(register: register, alive: alive)
        } catch {
            let why = (error as? ImageDecoderPanic)?.message ?? "no message"
            let message = "image decoder panicked: \(why)"
            Diagnostic.emit(.image, .error, .imageDecodePanic, message: message)
            return .failure(DecodeFailure(message))
        }
    }
}

/// Image decoder turns run on the shared pool's 8 MiB native stacks. Each
/// turn releases its decoder slot as soon as its local queue is empty.
final class ImageDecoderPool: @unchecked Sendable {
    enum JobTarget: Sendable {
        case image(WeakState)
        case pixels(WeakPixelsTarget, ticket: UInt64)
    }

    final class WeakState: @unchecked Sendable {
        weak var state: CachedImageState?
        weak var pixels: Pixels?
        weak var reload: GpuOnlyImage?
        #if DEBUG
        private let coordinator = ImageResidency.testCoordinator
        #endif
        init(state: CachedImageState, pixels: Pixels, reload: GpuOnlyImage? = nil) {
            self.reload = reload
            self.state = state
            self.pixels = pixels
        }
        var isWanted: Bool {
            guard pixels != nil, let state else { return false }
            if let reload { return state.gpuOnly === reload && reload.isReloading }
            return !state.isReady
        }

        func onAbandon(_ cancel: @escaping @Sendable () -> Void) {
            if let reload { reload.onAbandon(cancel) }
            else { state?.onAbandon(cancel) }
        }

        func finish(_ result: Result<DecodedImage, DecodeFailure>, wake: @Sendable () -> Void) {
            #if DEBUG
            ImageResidency.$testCoordinator.withValue(coordinator) { publish(result, wake: wake) }
            #else
            publish(result, wake: wake)
            #endif
        }

        private func publish(_ result: Result<DecodedImage, DecodeFailure>, wake: @Sendable () -> Void) {
            if let reload {
                if reload.finishReload(result) { wake() }
                return
            }
            guard let state, let pixels else { return }
            if state.resolveFromWorker(result, into: consume pixels) { wake() }
        }
    }

    final class WeakPixelsTarget: @unchecked Sendable {
        weak var pixels: Pixels?
        init(_ pixels: Pixels) { self.pixels = pixels }
        func isCurrent(_ ticket: UInt64) -> Bool {
            pixels?.isCurrentTicket(ticket) ?? false
        }

        func finish(_ result: Result<DecodedImage, DecodeFailure>?, ticket: UInt64, wake: @Sendable () -> Void) {
            guard let result, let pixels, pixels.isCurrentTicket(ticket) else { return }
            switch result {
            case .success(let image):
                if pixels.storeMipsIfCurrent(ticket: ticket, image: image) { wake() }
            case .failure(let failure):
                Diagnostic.emit(.image, .error, .imagePixelUpdateDropped,
                                message: "pixel update failed and was dropped: \(failure.error)")
            }
        }
    }

    struct Job: Sendable {
        let target: JobTarget
        var register: KTX2Codec.Registrar?
        let input: ImageDecodeInput
        let wake: @Sendable () -> Void

        init(reload: GpuOnlyImage, state: CachedImageState, pixels: Pixels,
             input: ImageDecodeInput, wake: @escaping @Sendable () -> Void) {
            self.target = .image(WeakState(state: state, pixels: pixels, reload: reload))
            self.input = input
            self.wake = wake
        }

        init(image: CachedImage, input: ImageDecodeInput, wake: @escaping @Sendable () -> Void) {
            image.state.configureUpload(input: input, wake: wake)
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
            guard weak.isWanted else { return }
            if case .rgba(let width, let height, let bytes) = job.input {
                BrowserMipWork(width: width, height: height, bytes: bytes).schedule(alive: { weak.isWanted }) { [wake = job.wake] result in
                    weak.finish(result.mapError { DecodeFailure($0) }, wake: wake)
                }
                return
            }
            if BrowserImageCodec.enabled {
                let finish: BrowserImageCodec.Completion = { [wake = job.wake] result in
                    weak.finish(result.mapError { DecodeFailure($0) }, wake: wake)
                }
                func submit(_ source: BrowserImageCodec.Source, name: String = "image",
                            maxPx: UInt32? = nil, limits: ImageLimits = .new()) {
                    BrowserImageCodec.submit(source, name: name, limit: maxPx.map { Int(clamping: $0) },
                                             limits: limits, owner: weak, completion: finish)
                }
                switch job.input {
                case .encoded(let data):
                    submit(.bytes(data))
                    return
                case .encodedLimited(let data, let limits):
                    submit(.bytes(data), limits: limits)
                    return
                case .encodedScaled(let data, let px):
                    submit(.bytes(data), maxPx: px)
                    return
                case .encodedScaledLimited(let data, let px, let limits):
                    submit(.bytes(data), maxPx: px, limits: limits)
                    return
                case .svg(let data, let px):
                    submit(.bytes(data), name: "svg", maxPx: px)
                    return
                case .file(let path, let px):
                    let url = ImageCache.fileSource(path)
                    submit(.url(url), name: url, maxPx: px)
                    return
                case .fileLimited(let path, let px, let limits):
                    let url = ImageCache.fileSource(path)
                    submit(.url(url), name: url, maxPx: px, limits: limits)
                    return
                case .fileScaled(let path, let px, let limits):
                    let url = ImageCache.fileSource(path)
                    submit(.thumbnailURL(url), name: url, maxPx: px, limits: limits)
                    return
                default: break
                }
            }
            if let result = job.input.decodeCaught(register: job.register, alive: { weak.isWanted }) {
                weak.finish(result, wake: job.wake)
            }
        case .pixels(let weakTarget, let ticket):
            guard weakTarget.isCurrent(ticket) else { return }
            if case .rgba(let width, let height, let bytes) = job.input {
                let work = BrowserMipWork(width: width, height: height, bytes: bytes)
                work.schedule(alive: { weakTarget.isCurrent(ticket) }) { [wake = job.wake] result in
                    weakTarget.finish(result.mapError { DecodeFailure($0) }, ticket: ticket, wake: wake)
                }
                return
            }
            let result = job.input.decodeCaught(alive: { weakTarget.isCurrent(ticket) })
            weakTarget.finish(result, ticket: ticket, wake: job.wake)
        }
    }
    #else
    private let workers: ImageWorkerQueue
    var threadCount: Int { workers.capacity }
    var activeWorkerCountForTest: Int { workers.activeCount }

    init(workers: ImageWorkerQueue = ImageWorkerQueue()) { self.workers = workers }

    @discardableResult
    func submit(_ job: Job) -> Bool {
        workers.enqueue({
            switch job.target {
            case .image(let weak):
                guard weak.isWanted else { return }
                guard let result = job.input.decodeCaught(register: job.register, alive: { weak.isWanted }) else { return }
                weak.finish(result, wake: job.wake)
            case .pixels(let weakTarget, let ticket):
                guard weakTarget.isCurrent(ticket) else { return }
                let result = job.input.decodeCaught(alive: { weakTarget.isCurrent(ticket) })
                weakTarget.finish(result, ticket: ticket, wake: job.wake)
            }
        }, unavailable: {
            if case .image(let weak) = job.target, weak.isWanted {
                weak.finish(.failure(DecodeFailure("image worker stopped")), wake: job.wake)
            }
        })
    }

    func enqueue(_ work: @escaping @Sendable () -> Void, unavailable: @escaping @Sendable () -> Void = {}) {
        workers.enqueue(work, unavailable: unavailable)
    }

    func enqueueThrowing(_ work: @escaping @Sendable () throws -> Void) {
        workers.enqueue(work)
    }
    #endif
}
