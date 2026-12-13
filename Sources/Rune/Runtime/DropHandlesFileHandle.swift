import Foundation

// MARK: - File handle metadata (`file_dialog/handle.rs`, bf28c3b5a)
//
// Cross-target drops hand `RuneFileHandle` values to `El.onDropFileHandles`, so handles gain
// the metadata a drop target filters and shows by: `extension` (from the name), `mime` (the
// browser `File.type`, a provider's, or one set with `withMime`), and `size` (the browser
// `File.size`, the in-memory buffer's length, a provider's, or the file's on disk).
// `RuneFileHandle` keeps its stored fields; a handle annotated with `withMime` shares its
// backing file through `MimeTaggedFileHandleProvider`.

public extension FileHandleProvider {
    /// The file's MIME type when known (for example `"image/png"`), or `nil` when unknown
    /// (`FileHandleProvider::mime`).
    var mime: String? { nil }

    /// The file's size in bytes when known without reading, or `nil` when unknown
    /// (`FileHandleProvider::size`).
    var size: UInt64? { nil }
}

/// A handle's backing file with a MIME type set on it (`FileHandle::with_mime`): reads and
/// writes go to the handle's provider, or its path when it has none.
public final class MimeTaggedFileHandleProvider: FileHandleProvider, @unchecked Sendable {
    public let base: (any FileHandleProvider)?
    public let path: String?
    public let mimeType: String?

    public init(base: (any FileHandleProvider)?, path: String?, mimeType: String?) {
        self.base = base
        self.path = path
        self.mimeType = mimeType.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func readData() throws -> Data {
        if let base { return try base.readData() }
        if let path { return try Data(contentsOf: URL(fileURLWithPath: path)) }
        throw NSError(domain: "RuneFileHandle", code: 2, userInfo: [NSLocalizedDescriptionKey: "no readable backing"])
    }

    public func writeData(_ data: Data) throws {
        if let base { try base.writeData(data); return }
        if let path { try data.write(to: URL(fileURLWithPath: path), options: .runeFileWrite); return }
        throw NSError(domain: "RuneFileHandle", code: 3, userInfo: [NSLocalizedDescriptionKey: "no writable backing"])
    }

    public var mime: String? { mimeType ?? base?.mime }

    public var size: UInt64? {
        if let base { return RuneFileHandle.providerSize(base) }
        return path.flatMap(RuneFileHandle.diskSize)
    }
}

public extension RuneFileHandle {
    /// The file's extension from `name` (without a leading `.`), or `nil` when the name has no
    /// extension (`FileHandle::extension`, `Path::extension`: `"archive.tar.gz"` → `"gz"`,
    /// `"README"` and `".gitignore"` → `nil`).
    var `extension`: String? {
        let fileName = name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? name
        guard fileName != "..", let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else { return nil }
        return String(fileName[fileName.index(after: dot)...])
    }

    /// The file's MIME type when known (for example `"image/png"`), or `nil` when unknown
    /// (`FileHandle::mime`). On web, the browser `File.type` when non-empty; custom providers
    /// report `FileHandleProvider.mime`. Path-backed and in-memory handles return `nil` unless
    /// annotated with `withMime`.
    var mime: String? {
        guard let provider else { return nil }
        let mime = (provider as? MimeTaggedFileHandleProvider)?.mime ?? provider.mime
        guard let mime, !mime.isEmpty else { return nil }
        return mime
    }

    /// The file's size in bytes when known, or `nil` when unavailable (`FileHandle::size`).
    /// In-memory handles return the current buffer length, custom providers return
    /// `FileHandleProvider.size`, and desktop path-backed handles query filesystem metadata.
    var size: UInt64? {
        if let provider { return Self.providerSize(provider) }
        return path.flatMap(Self.diskSize)
    }

    /// Returns a handle sharing the same backing file with its MIME type set to `mime` (or
    /// cleared to `nil` when `mime` is empty) (`FileHandle::with_mime`).
    func withMime(_ mime: String) -> RuneFileHandle {
        let base: (any FileHandleProvider)?
        if let tagged = provider as? MimeTaggedFileHandleProvider {
            base = tagged.base
        } else {
            base = provider
        }
        return RuneFileHandle(
            name: name,
            path: path,
            provider: MimeTaggedFileHandleProvider(base: base, path: path, mimeType: mime)
        )
    }

    internal static func providerSize(_ provider: any FileHandleProvider) -> UInt64? {
        if let memory = provider as? MemoryFileHandleProvider {
            return (try? memory.readData()).map { UInt64($0.count) }
        }
        if let tagged = provider as? MimeTaggedFileHandleProvider { return tagged.size }
        return provider.size
    }

    internal static func diskSize(_ path: String) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.uint64Value
    }
}
