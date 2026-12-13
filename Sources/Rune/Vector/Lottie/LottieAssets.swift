// rune-core/src/vector/lottie/dotlottie.rs and zip.rs
import Foundation

public struct DotLottieLimits: Hashable, Sendable {
    public var lottie = LottieLimits()
    public var maxArchiveBytes = 16 * 1024 * 1024
    public var maxEntries = 256
    public var maxEntryBytes = 8 * 1024 * 1024
    public var maxTotalDecompressedBytes = 32 * 1024 * 1024
    public var maxCompressionRatio = 100
    public var maxManifestBytes = 256 * 1024
    public var maxImageAssets = 128
    public var maxImageBytes = 8 * 1024 * 1024

    public init() {}
}

func normalizeArchivePath(_ raw: String) throws -> String? {
    let bytes = raw.utf8
    guard !bytes.isEmpty, bytes.count <= 512 else {
        throw LottieError.archivePathTraversal("archive entry path is empty or exceeds 512 bytes")
    }
    guard !bytes.contains(where: { $0 < 32 || $0 == 127 || $0 == 92 }) else {
        throw LottieError.archivePathTraversal("archive entry path contains forbidden characters: \(raw.debugDescription)")
    }
    guard bytes.first != 47 else { throw LottieError.archivePathTraversal("absolute archive entry path is forbidden: \(raw)") }
    guard !bytes.contains(58) else {
        throw LottieError.archivePathTraversal("drive or scheme prefix is forbidden in archive path: \(raw)")
    }
    let directory = bytes.last == 47
    let path = bytes.dropLast(directory ? 1 : 0)
    for segment in path.split(separator: 47, omittingEmptySubsequences: false) {
        if segment.isEmpty || segment.elementsEqual(".".utf8) || segment.elementsEqual("..".utf8) {
            throw LottieError.archivePathTraversal("unsafe path segment in archive entry: \(raw)")
        }
    }
    return directory ? nil : raw
}

func lottieRelativePath(_ raw: String) throws -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw LottieError.archivePathTraversal("empty relative path") }
    let name = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
    guard let clean = try normalizeArchivePath(name) else {
        throw LottieError.archivePathTraversal("expected file path, found directory: \(raw)")
    }
    return clean
}

public struct LottieImageAsset: Equatable, Sendable {
    public let id: String
    public let width, height: UInt32
    public let dir: String
    public let path: String
    public let embedded: Bool
    public internal(set) var mime: String?
    public internal(set) var bytes: [UInt8]?

    public init(id: String, width: UInt32, height: UInt32, dir: String, path: String, embedded: Bool,
                mime: String? = nil, bytes: [UInt8]? = nil) {
        self.id = id
        self.width = width
        self.height = height
        self.dir = dir
        self.path = path
        self.embedded = embedded
        self.mime = mime
        self.bytes = bytes
    }

    public var isResolved: Bool { bytes != nil }
    public var relativePath: String? {
        func clean(_ s: String) -> String {
            var raw = s.trimmingCharacters(in: .whitespacesAndNewlines)[...]
            while raw.hasPrefix("./") { raw = raw.dropFirst(2) }
            return String(raw)
        }
        let dir = clean(dir), file = clean(path)
        let joined = dir.isEmpty || dir.hasSuffix("/") ? dir + file : dir + "/" + file
        return try? lottieRelativePath(joined)
    }

    static func decodeDataURI(_ uri: String, maxBytes: Int) throws -> (String, [UInt8])? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.prefix(5).lowercased() == "data:",
              let comma = trimmed.firstIndex(of: ",") else { return nil }
        let parts = trimmed[..<comma].dropFirst(5).split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let supported = ["image/png", "image/jpeg", "image/jpg", "image/webp", "image/gif",
                         "image/bmp", "image/avif", "image/jxl", "image/svg+xml"]
        guard let mime = parts.first, supported.contains(mime), parts.dropFirst().contains("base64") else { return nil }
        let payload = trimmed[trimmed.index(after: comma)...].utf8
        func whitespace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 12 || byte == 13 }
        let length = payload.reduce(0) { $0 + (whitespace($1) ? 0 : 1) }
        if length == 0 { return (mime, []) }
        guard length % 4 == 0 else { return nil }
        let bound = length / 4 * 3
        guard bound - 2 <= maxBytes else { throw LottieError.imageAssetLimitExceeded(max: maxBytes) }
        let data = payload.filter { !whitespace($0) }
        let padding = data.last == 61 ? (data[length - 2] == 61 ? 2 : 1) : 0
        guard !data.dropLast(padding).contains(61) else { return nil }
        guard bound - padding <= maxBytes else { throw LottieError.imageAssetLimitExceeded(max: maxBytes) }
        guard let decoded = Data(base64Encoded: Data(data)) else { return nil }
        return (mime, Array(decoded))
    }
}

extension LottieLowering {
    func parseAssets(_ raw: [LottieJSON], _ archive: DotLottieLimits,
                     resolver: (LottieImageAsset) -> [UInt8]?) throws -> ([String: [LottieJSON]], [LottieImageAsset]) {
        var precomps: [String: [LottieJSON]] = [:], assets: [LottieImageAsset] = []
        var total = 0
        for item in raw {
            guard let obj = item.object, let id = obj["id"]?.string else { continue }
            if let layers = obj["layers"]?.array {
                precomps[id] = layers
                continue
            }
            guard let p = obj["p"]?.string else { continue }
            guard assets.count < archive.maxImageAssets else {
                throw LottieError.imageAssetLimitExceeded(max: archive.maxImageAssets)
            }
            let dataURI = p.trimmingCharacters(in: .whitespacesAndNewlines).prefix(5).lowercased() == "data:"
            func dimension(_ key: String) -> UInt32 {
                let value = obj[key]?.double ?? 0
                return UInt32(min(Double(UInt32.max), max(0, value)))
            }
            var entry = LottieImageAsset(id: id, width: dimension("w"), height: dimension("h"),
                                         dir: obj["u"]?.string ?? "", path: p, embedded: dataURI || obj.flag("e"))
            let remaining = max(0, archive.maxTotalDecompressedBytes) - total
            if dataURI {
                let cap = min(archive.maxImageBytes, remaining)
                if let (mime, decoded) = try LottieImageAsset.decodeDataURI(p, maxBytes: cap) {
                    entry.mime = mime
                    entry.bytes = decoded
                }
            } else if let resolved = resolver(entry) {
                guard resolved.count <= archive.maxImageBytes else {
                    throw LottieError.imageAssetLimitExceeded(max: archive.maxImageBytes)
                }
                guard resolved.count <= remaining else {
                    throw LottieError.imageAssetLimitExceeded(max: archive.maxTotalDecompressedBytes)
                }
                entry.bytes = resolved
            }
            total += entry.bytes?.count ?? 0
            assets.append(entry)
        }
        return (precomps, assets)
    }
}
