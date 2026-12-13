// rune-kit-core/src/math/web_assets.rs
import Foundation
import Rune

/// The guest and its font pack form a bundle. A URL change invalidates both
/// halves, even when only one of their fetches is still pending.
enum MathWebAsset: UInt64, CaseIterable, Sendable {
    case wasm = 1
    case fonts

    var file: String {
        switch self {
        case .wasm: return "ratex-math.wasm.deflate"
        case .fonts: return "katex-fonts.pack.deflate"
        }
    }

    var sibling: Self { self == .wasm ? .fonts : .wasm }
}

struct MathAssetMachine: Sendable {
    static let maximumFetchBytes = 2 * 1024 * 1024
    static let timeoutMilliseconds = 30_000

    enum State: Sendable, Equatable {
        case unloaded
        case loading(AttemptToken)
        case ready([UInt8])
        case failed
    }

    enum Status: Sendable, Equatable {
        case pending, ready, failed
    }

    enum Event: Sendable {
        case ensureLoaded
        case setBaseURL(String)
        case fetched(MathWebAsset, AttemptToken, [UInt8]?)
        case decodeFailed(MathWebAsset)
    }

    enum Effect: Sendable, Equatable {
        case fetch(MathWebAsset, AttemptToken, String)
        case assetsReady
        case assetsFailed
    }

    private var sequence = Seq()
    private(set) var baseURL = "math/"
    private var wasm = State.unloaded
    private var fonts = State.unloaded

    static func normalize(_ raw: String) -> String {
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty || base.hasSuffix("/") ? base : base + "/"
    }

    private(set) subscript(_ asset: MathWebAsset) -> State {
        get { asset == .wasm ? wasm : fonts }
        set {
            if asset == .wasm { wasm = newValue }
            else { fonts = newValue }
        }
    }

    var status: Status {
        switch (wasm, fonts) {
        case (.ready, .ready): return .ready
        case (.failed, _), (_, .failed): return .failed
        default: return .pending
        }
    }

    var unloaded: Bool { wasm == .unloaded && fonts == .unloaded }

    func bytes(_ asset: MathWebAsset) -> [UInt8]? {
        guard case let .ready(data) = self[asset] else { return nil }
        return data
    }

    var loadedBytes: Int { (bytes(.wasm)?.count ?? 0) + (bytes(.fonts)?.count ?? 0) }

    mutating func release() {
        wasm = .unloaded
        fonts = .unloaded
    }

    private mutating func fail(_ asset: MathWebAsset) -> [Effect] {
        let failed = status == .failed
        self[asset] = .failed
        if case .ready = self[asset.sibling] { self[asset.sibling] = .unloaded }
        return failed ? [] : [.assetsFailed]
    }

    mutating func step(_ event: Event) -> [Effect] {
        switch event {
        case .ensureLoaded:
            guard status != .failed else { return [] }
            var requests: [Effect] = []
            for asset in MathWebAsset.allCases where self[asset] == .unloaded {
                let token = sequence.nextAttempt()
                self[asset] = .loading(token)
                requests.append(.fetch(asset, token, baseURL + asset.file))
            }
            return requests

        case .setBaseURL(let raw):
            let base = Self.normalize(raw)
            guard !baseURL.utf8.elementsEqual(base.utf8) else { return [] }
            let restart = !unloaded && status == .pending
            baseURL = base
            release()
            return restart ? step(.ensureLoaded) : []

        case let .fetched(asset, token, data):
            guard case .loading(token) = self[asset] else { return [] }
            guard status != .failed, let data, !data.isEmpty, data.count <= Self.maximumFetchBytes else {
                return fail(asset)
            }
            self[asset] = .ready(data)
            return status == .ready ? [.assetsReady] : []

        case .decodeFailed(let asset):
            guard case .ready = self[asset] else { return [] }
            return fail(asset)
        }
    }
}
