// rune-image/src/lottie/cache.rs, input constructors
import Foundation
import RuneRef

extension LottieCache {
    public typealias AssetResolver = @Sendable (LottieImageAsset) -> [UInt8]?
    public typealias UrlFetcher = @Sendable (String, Int) throws -> Data
    public typealias ByteLoader = @Sendable () throws -> Data

    public func load(_ bytes: Data) -> Lottie { loadAnimation(bytes, animationId: nil) }
    public func loadWithLimits(_ bytes: Data, limits: DotLottieLimits) -> Lottie {
        loadAnimationWithLimits(bytes, animationId: nil, limits: limits)
    }
    public func loadAnimation(_ bytes: Data, animationId: String?) -> Lottie {
        loadAnimationWithLimits(bytes, animationId: animationId, limits: config.limits)
    }
    public func loadAnimationWithLimits(_ bytes: Data, animationId: String?, limits: DotLottieLimits) -> Lottie {
        let raw = Array(bytes)
        let id = lottieCacheId("bytes", animationId: animationId, limits: limits,
                               imageLimits: config.imageLimits, bytes: raw)
        return dispatch(id, animationId: animationId, limits: limits) { .bytes(raw, nil) }
    }

    public func loadKeyed(_ key: LottieId, bytes: @autoclosure () -> Data) -> Lottie {
        loadKeyedWithLimits(key, animationId: nil, bytes: bytes(), limits: config.limits)
    }
    public func loadKeyedAnimation(_ key: LottieId, animationId: String?, bytes: @autoclosure () -> Data) -> Lottie {
        loadKeyedWithLimits(key, animationId: animationId, bytes: bytes(), limits: config.limits)
    }
    public func loadKeyedWithLimits(_ key: LottieId, animationId: String?, bytes: @autoclosure () -> Data,
                                    limits: DotLottieLimits) -> Lottie {
        let id = lottieCacheId("keyed", key: key.bytes, animationId: animationId,
                               limits: limits, imageLimits: config.imageLimits)
        return dispatch(id, animationId: animationId, limits: limits) { .bytes(Array(bytes()), nil) }
    }
    public func loadAsset(_ assetId: String, bytes: @autoclosure () -> Data) -> Lottie {
        loadAssetAnimation(assetId, animationId: nil, bytes: bytes())
    }
    public func loadAssetAnimation(_ assetId: String, animationId: String?, bytes: @autoclosure () -> Data) -> Lottie {
        let id = lottieCacheId("asset", key: Blake3.hash(Array(assetId.utf8)), animationId: animationId,
                               limits: config.limits, imageLimits: config.imageLimits)
        return dispatch(id, animationId: animationId, limits: config.limits) { .bytes(Array(bytes()), nil) }
    }
    public func loadWithResolver(_ key: LottieId, bytes: @autoclosure () -> Data,
                                 animationId: String? = nil, resolver: @escaping AssetResolver) -> Lottie {
        let id = lottieCacheId("resolved", key: key.bytes, animationId: animationId,
                               limits: config.limits, imageLimits: config.imageLimits)
        return dispatch(id, animationId: animationId, limits: config.limits) { .bytes(Array(bytes()), resolver) }
    }
    public func loadAsync(_ key: LottieId, animationId: String? = nil, loader: @escaping ByteLoader) -> Lottie {
        let id = lottieCacheId("async", key: key.bytes, animationId: animationId,
                               limits: config.limits, imageLimits: config.imageLimits)
        return dispatch(id, animationId: animationId, limits: config.limits) { .loader(loader) }
    }

    public func file(_ path: String) -> Lottie { fileAnimation(path, animationId: nil) }
    public func fileAnimation(_ path: String, animationId: String?) -> Lottie {
        let id = lottieCacheId("file", key: Array(path.utf8), animationId: animationId,
                               limits: config.limits, imageLimits: config.imageLimits)
        return dispatch(id, sourceUrl: path, animationId: animationId, limits: config.limits) {
            #if os(WASI)
            .remote(path)
            #else
            .file(path)
            #endif
        }
    }

    public func url(_ url: String) -> Lottie { urlAnimation(url, animationId: nil) }
    public func urlAnimation(_ url: String, animationId: String?) -> Lottie {
        urlWithPolicy(url, animationId: animationId, policy: config.urlPolicy)
    }
    public func urlWithPolicy(_ url: String, animationId: String? = nil, policy: LottieUrlPolicy) -> Lottie {
        validatedUrl(url, animationId: animationId, policy: policy, fetcher: nil)
    }
    /// Policy checks happen before cache lookup. The fetcher must enforce the
    /// byte cap, DNS and redirect policy at the transport layer as well.
    public func loadUrlWithFetcher(_ url: String, animationId: String? = nil, policy: LottieUrlPolicy,
                                   fetcher: @escaping UrlFetcher) -> Lottie {
        validatedUrl(url, animationId: animationId, policy: policy, fetcher: fetcher)
    }
    private func validatedUrl(_ url: String, animationId: String?, policy: LottieUrlPolicy,
                              fetcher: UrlFetcher?) -> Lottie {
        func key(_ value: String) -> LottieId {
            lottieCacheId("url", key: Array(value.utf8), animationId: animationId,
                          limits: config.limits, imageLimits: config.imageLimits)
        }
        let target: LottieUrlTarget
        do { target = try policy.validate(url) }
        catch {
            return Lottie(id: key(url), sourceUrl: url, animationId: animationId,
                          error: error as? LottieError ?? .urlRejected(String(describing: error)))
        }
        let source: String
        switch target {
        case .localFile: source = url
        case .remoteUrl(let canonical): source = canonical
        }
        return dispatch(key(source), sourceUrl: source, animationId: animationId, limits: config.limits) {
            switch target {
            case .localFile(let path): return .file(path)
            case .remoteUrl(let canonical):
                if let fetcher {
                    let cap = config.limits.maxArchiveBytes
                    return .loader { try fetcher(canonical, cap) }
                }
                return .remote(canonical)
            }
        }
    }
}
