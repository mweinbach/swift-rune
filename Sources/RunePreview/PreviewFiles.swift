import Foundation

/// A cumulative cap for a tree of inputs. The allowance changes only after
/// a complete bounded read succeeds.
public struct ByteBudget: Equatable, Sendable {
    public let limit: UInt64
    public private(set) var remaining: UInt64

    public init(limit: UInt64) { self.limit = limit; self.remaining = limit }

    public mutating func consume(_ count: UInt64) throws {
        try requirePreview(count <= remaining, "total bundle read exceeded byte budget of \(limit) bytes")
        remaining -= count
    }
}

#if !os(WASI)
/// Access to a single non-symlink directory. Keep this object alive for a
/// whole tree traversal so replacing the root cannot redirect individual
/// assets between validation and use.
public final class PreviewDirectory {
    public let url: URL
    let root: PreviewDirectoryHandle

    public init(_ url: URL, create: Bool = false) throws {
        try requirePreview(url.isFileURL && !url.path.utf8.contains(0), "invalid preview directory")
        self.url = url
        if create { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        root = try PreviewDirectoryHandle(url)
    }

    public func readFile(_ relative: String, limit: UInt64) throws -> [UInt8] {
        var budget = ByteBudget(limit: limit)
        return try readFile(relative, singleLimit: limit, budget: &budget)
    }

    public func readFile(_ relative: String, singleLimit: UInt64, budget: inout ByteBudget) throws -> [UInt8] {
        guard let bytes = try read(relative, optional: false, singleLimit: singleLimit, budget: &budget) else {
            throw PreviewError.diagnostic("failed to open \(relative)")
        }
        return bytes
    }

    /// Optional discovery skips missing, symlink and non-regular leaves.
    /// Invalid data, permission failures and oversized files still throw.
    public func tryReadFile(
        _ relative: String, singleLimit: UInt64, budget: inout ByteBudget
    ) throws -> [UInt8]? {
        try read(relative, optional: true, singleLimit: singleLimit, budget: &budget)
    }

    public func readString(_ relative: String, singleLimit: UInt64, budget: inout ByteBudget) throws -> String {
        try decode(readFile(relative, singleLimit: singleLimit, budget: &budget), relative)
    }

    public func tryReadString(
        _ relative: String, singleLimit: UInt64, budget: inout ByteBudget
    ) throws -> String? {
        try tryReadFile(relative, singleLimit: singleLimit, budget: &budget).map { try decode($0, relative) }
    }

    private func decode(_ bytes: [UInt8], _ relative: String) throws -> String {
        guard let text = String(validating: bytes, as: UTF8.self) else {
            throw PreviewError.diagnostic("\(relative) is not valid UTF-8")
        }
        return text
    }

    private func read(
        _ relative: String, optional: Bool, singleLimit: UInt64, budget: inout ByteBudget
    ) throws -> [UInt8]? {
        let (directory, leaf) = try parent(relative, create: false)
        let limit = min(singleLimit, budget.remaining)
        do {
            guard let file = try directory.openRead(leaf, optional: optional) else { return nil }
            defer { try? file.close() }
            guard file.size <= limit else { throw PreviewFileFailure.limit }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(Int(min(file.size, 1_048_576)))
            // Check a sentinel beyond the budget even for a reported length
            // of zero. A file can grow while the descriptor is open.
            while true {
                let left = limit - UInt64(bytes.count)
                let data = try file.read(upToCount: Int(min(left, 65_535)) + 1)
                if data.isEmpty { break }
                guard UInt64(data.count) <= left else { throw PreviewFileFailure.limit }
                bytes.append(contentsOf: data)
            }
            try budget.consume(UInt64(bytes.count))
            return bytes
        } catch PreviewFileFailure.limit {
            if budget.remaining < singleLimit {
                throw PreviewError.diagnostic("\(relative) exceeds remaining bundle byte budget (\(budget.remaining) of \(budget.limit) bytes left)")
            }
            throw PreviewError.diagnostic("\(relative) exceeds read limit of \(limit) bytes")
        }
    }

    public func writeFile(_ relative: String, bytes: [UInt8]) throws {
        let (directory, leaf) = try parent(relative, create: true)
        try directory.write(leaf, bytes: bytes)
    }

    public func openReadNoFollow(_ relative: String) throws -> PreviewFileReader {
        let (directory, leaf) = try parent(relative, create: false)
        guard let file = try directory.openRead(leaf, optional: false) else {
            throw PreviewError.diagnostic("failed to open \(relative) as a regular file")
        }
        return file
    }

    fileprivate func checkedFileURL(_ relative: String) throws -> URL {
        let (directory, leaf) = try parent(relative, create: false)
        try directory.checkRegularFile(leaf)
        return url.appendingPathComponent(relative, isDirectory: false)
    }

    /// Creates a path below this root. An empty path selects the root itself.
    @discardableResult
    public func ensureDirectory(_ relative: String) throws -> URL {
        if relative.isEmpty { return url }
        let segments = try components(relative)
        var directory = root
        for segment in segments { directory = try directory.child(segment, create: true) }
        return url.appendingPathComponent(relative, isDirectory: true)
    }

    private func components(_ relative: String) throws -> [String] {
        // The filesystem interprets raw slash bytes even when followed by
        // a combining mark that would group them into a Swift Character.
        let parts = relative.utf8.split(separator: 47, omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && !$0.elementsEqual(".".utf8) &&
            !$0.elementsEqual("..".utf8) && !$0.contains(0) && !$0.contains(92) && !$0.contains(58) }) else {
            throw PreviewError.diagnostic("unsafe relative file path \(relative)")
        }
        let names = parts.map { String(decoding: $0, as: UTF8.self) }
        #if os(Windows)
        // Win32 normally strips trailing spaces and dots, and resolves
        // reserved device names independently of the selected directory.
        guard names.allSatisfy({ $0.utf8.last != 32 && $0.utf8.last != 46 &&
            !isWindowsReservedDeviceName($0) }) else {
            throw PreviewError.diagnostic("unsafe relative file path \(relative)")
        }
        #endif
        return names
    }

    private func parent(_ relative: String, create: Bool) throws -> (PreviewDirectoryHandle, String) {
        var segments = try components(relative)
        let leaf = segments.removeLast()
        var handle = root
        for part in segments { handle = try handle.child(part, create: create) }
        return (handle, leaf)
    }
}

enum PreviewFileFailure: Error { case limit }

public func checkNoSymlinkDir(_ url: URL) throws {
    _ = try PreviewDirectory(url)
}

/// Validates a regular file beneath a non-symlink root. Use
/// `PreviewDirectory.openReadNoFollow` to read through the same checked handle.
public func checkNoSymlinkWithin(_ root: URL, _ relative: String) throws -> URL {
    try PreviewDirectory(root).checkedFileURL(relative)
}

@discardableResult
public func ensureDirNoSymlink(_ root: URL, _ relative: String) throws -> URL {
    try PreviewDirectory(root, create: true).ensureDirectory(relative)
}

public func openReadNoFollow(_ url: URL) throws -> PreviewFileReader {
    try PreviewDirectory(url.deletingLastPathComponent()).openReadNoFollow(url.lastPathComponent)
}

public func writeFileNoSymlink(_ url: URL, bytes: [UInt8]) throws {
    try PreviewDirectory(url.deletingLastPathComponent()).writeFile(url.lastPathComponent, bytes: bytes)
}

public func readFileBounded(_ url: URL, limit: UInt64) throws -> [UInt8] {
    try PreviewDirectory(url.deletingLastPathComponent()).readFile(url.lastPathComponent, limit: limit)
}

public func readStringBounded(_ url: URL, limit: UInt64) throws -> String {
    guard let text = String(validating: try readFileBounded(url, limit: limit), as: UTF8.self) else {
        throw PreviewError.diagnostic("\(url.path) is not valid UTF-8")
    }
    return text
}

public func writeBundle(to directory: URL, bundle: RenderedBundle) throws {
    try bundle.manifest.validate()
    let root = try PreviewDirectory(directory, create: true)
    _ = try root.root.child("assets", create: true)
    for relative in bundle.files.keys.sorted() {
        try requirePreview(isSafeRelativeAssetPath(relative), "refusing to write unsafe asset path \(relative)")
        if let bytes = bundle.files[relative] { try root.writeFile(relative, bytes: bytes) }
    }
    try root.writeFile("manifest.json", bytes: Array(bundle.manifestJSON.utf8))
    try root.writeFile("index.html", bytes: Array(bundle.indexHTML.utf8))
}

public func loadManifest(from directory: URL) throws -> PreviewManifest {
    let root = try PreviewDirectory(directory)
    var budget = ByteBudget(limit: UInt64(PreviewLimits.maxManifestBytes))
    let raw = try root.readString("manifest.json", singleLimit: budget.limit, budget: &budget)
    return try PreviewManifest.fromJSON(raw)
}

public func verifyBundleAssets(in directory: URL, manifest: PreviewManifest) throws {
    try manifest.validate()
    let root = try PreviewDirectory(directory)
    _ = try root.root.child("assets", create: false)
    var budget = ByteBudget(limit: PreviewLimits.maxTotalBundleBytes)
    for asset in manifest.assets {
        let bytes = try root.readFile(asset.path, singleLimit: PreviewLimits.maxSingleAssetBytes, budget: &budget)
        try requirePreview(asset.bytes == UInt64(bytes.count),
                           "asset \(asset.path) size mismatch: expected \(asset.bytes) bytes, found \(bytes.count)")
        let digest = contentHash(bytes)
        try requirePreview(asset.blake3 == digest,
                           "asset \(asset.path) blake3 digest mismatch: expected \(asset.blake3), found \(digest)")
    }
}
#endif
