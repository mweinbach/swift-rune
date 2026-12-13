// rune-image/src/lottie/worker.rs
import Foundation
import RuneRef

enum LottieLoadInput: Sendable {
    case bytes([UInt8], LottieCache.AssetResolver?)
    case file(String)
    case remote(String)
    case loader(LottieCache.ByteLoader)
}

struct LottieLoad: Sendable {
    let input: LottieLoadInput
    let animationId: String?
    let limits: DotLottieLimits
    let imageLimits: ImageLimits
    let images: ImageCache

    func schedule(_ handle: Lottie, cache: LottieCache, wake: @escaping @Sendable () -> Void) {
        let run: @Sendable (Result<Data, LottieError>?) -> Void = { [weak handle, weak cache] fetched in
            guard handle != nil else { return }
            let outcome: Result<LoadedLottie, LottieError>
            do {
                let loaded = try execute(fetched, alive: { handle != nil })
                outcome = .success(loaded)
            } catch let panic as ImageDecoderPanic {
                let message = "lottie background loader panicked: \(panic.message)"
                Diagnostic.emit(.image, .error, .imageDecodePanic, message: message)
                outcome = .failure(.io(message))
            } catch let error as LottieError {
                outcome = .failure(error)
            } catch {
                outcome = .failure(.io(String(describing: error)))
            }
            if Lottie.finish(handle, outcome, cache: cache) { wake() }
        }
        #if os(WASI)
        if case .remote(let url) = input {
            BrowserLottieLoader.fetch(url, maxBytes: limits.maxArchiveBytes, handle: handle) { run($0) }
        } else if BrowserLottieLoader.enabled {
            WASIEventLoop.schedule { run(nil) }
        } else {
            run(nil)
        }
        #else
        ImageWorkerQueue.lottie.enqueue({ run(nil) }, unavailable: { [weak handle, weak cache] in
            let result = Result<LoadedLottie, LottieError>.failure(.io("lottie background worker stopped"))
            if Lottie.finish(handle, result, cache: cache) { wake() }
        })
        #endif
    }

    private func execute(_ fetched: Result<Data, LottieError>?, alive: () -> Bool) throws -> LoadedLottie {
        let bytes: [UInt8]
        var resolver: LottieCache.AssetResolver?
        func checked(_ data: Data) throws -> [UInt8] {
            guard alive() else { throw LottieError.cancelled }
            guard data.count <= limits.maxArchiveBytes else {
                throw LottieError.archiveSizeLimitExceeded(bytes: data.count, max: limits.maxArchiveBytes)
            }
            return Array(data)
        }
        switch input {
        case .bytes(let raw, let provider):
            bytes = raw
            resolver = provider
        case .file(let path):
            bytes = try checked(ImageCache.readRegularFile(path, maxBytes: limits.maxArchiveBytes))
        case .loader(let load):
            bytes = try checked(load())
        case .remote(let url):
            guard let fetched else {
                throw LottieError.urlRejected("\(url): only web fetches remote URLs automatically. On native use LottieCache.loadUrlWithFetcher or loadAsync")
            }
            bytes = try checked(fetched.get())
        }
        let animation = try LottieAnimation.fromBytes(bytes, limits: limits, animationId: animationId) {
            alive() ? resolver?($0) : nil
        }
        guard alive() else { throw LottieError.cancelled }
        return try Self.buildLoaded(animation, drawableIds: animation.drawableImageAssetIds,
                                    images: images, imageLimits: imageLimits,
                                    maxDecodedImageBytes: limits.maxTotalDecompressedBytes)
    }

    /// Probe the full mip chain without allocating any raster surfaces.
    static func preflightDecodedImageBytes(_ raw: [UInt8], limits: ImageLimits) throws -> Int {
        do {
            let data = Data(raw)
            let dims = try ImageCache.isSVGContent(data)
                ? ImageCache.svgPreflightDimensions(data, limits: limits)
                : ImageHeaderValidator.probeDimensions(raw, limits: limits)
            var (w, h) = dims
            var total = 0
            while w > 0 && h > 0 {
                let area = UInt64(w) * UInt64(h)
                guard area <= UInt64((Int.max - total) / 4) else { return Int.max }
                total += Int(area) * 4
                if w == 1 && h == 1 { break }
                w = max(1, w / 2)
                h = max(1, h / 2)
            }
            return total
        } catch {
            throw LottieError.imageAssetLimitExceeded(max: Int(clamping: limits.maxAlloc))
        }
    }

    /// Validate the aggregate budget before scheduling a single decoder. Assets
    /// sharing identical bytes use one image and count once against that budget.
    static func buildLoaded(_ animation: LottieAnimation, drawableIds: [String], images: ImageCache,
                            imageLimits: ImageLimits, maxDecodedImageBytes: Int) throws -> LoadedLottie {
        let drawables = Set(drawableIds)
        let limits = imageLimits.withFirstFrameOnly(true)
        var total = 0
        var seen = Set<[UInt8]>()
        var requested: [(String, [UInt8])] = []
        for asset in animation.imageAssets where drawables.contains(asset.id) {
            guard let raw = asset.bytes else { continue }
            if seen.insert(Blake3.hash(raw)).inserted {
                let cost = try preflightDecodedImageBytes(raw, limits: limits)
                guard total <= maxDecodedImageBytes, cost <= maxDecodedImageBytes - total else {
                    throw LottieError.imageAssetLimitExceeded(max: maxDecodedImageBytes)
                }
                total += cost
            }
            requested.append((asset.id, raw))
        }
        let decoded = requested.map { ($0.0, images.loadWithLimits(Data($0.1), limits: limits)) }
        let (bytes, overflow) = animation.estimatedBytes.addingReportingOverflow(total)
        return LoadedLottie(animation: animation, images: decoded, estimatedBytes: overflow ? Int.max : bytes)
    }
}
