import Foundation

/// Providers that can stream a file expose a cursor without first loading
/// the whole payload. Existing Data-based providers remain supported.
public protocol StreamingFileHandleProvider: FileHandleProvider {
    func reader() throws -> RuneFileReader
    func writer() throws -> RuneFileWriter
}

extension StreamingFileHandleProvider {
    public func readData() throws -> Data {
        let stream = try reader()
        defer { try? stream.close() }
        return try stream.readToEnd()
    }


    public func writer() throws -> RuneFileWriter {
        throw FileDialogError("this file handle is read-only")
    }

    public func writeData(_ data: Data) throws {
        let stream = try writer()
        try stream.write(data)
        try stream.close()
    }
}

public final class RuneFileReader: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data?
    private var readChunk: (@Sendable (Int) throws -> Data?)?
    private var finish: (@Sendable () throws -> Void)?

    public init(bytes: Data) { self.bytes = bytes }

    public init(
        read: @escaping @Sendable (Int) throws -> Data?,
        close: @escaping @Sendable () throws -> Void = {}
    ) {
        readChunk = read
        finish = close
    }

    /// Returns nil at EOF, preserving an empty read for a zero-byte request.
    public func read(upToCount count: Int) throws -> Data? {
        guard count >= 0 else { throw FileDialogError("negative file read length") }
        return try lock.withLock {
            guard bytes != nil || readChunk != nil else { throw FileDialogError("the file reader is closed") }
            if count == 0 { return Data() }
            if let bytes {
                guard !bytes.isEmpty else { return nil }
                let n = min(count, bytes.count)
                self.bytes = bytes.dropFirst(n)
                return bytes.prefix(n)
            }
            guard let data = try readChunk?(count), !data.isEmpty else { return nil }
            guard data.count <= count else { throw FileDialogError("provider returned more bytes than requested") }
            return data
        }
    }

    public func readToEnd() throws -> Data {
        var data = Data()
        while let chunk = try read(upToCount: 64 * 1024) { data.append(chunk) }
        return data
    }

    public func close() throws {
        let close = lock.withLock {
            defer { readChunk = nil; bytes = nil; finish = nil }
            return finish
        }
        try close?()
    }

    deinit { try? close() }

    #if !os(WASI)
    internal convenience init(path: URL, retaining owner: (any Sendable)? = nil) throws {
        let file = try Foundation.FileHandle(forReadingFrom: path)
        self.init(read: { try file.read(upToCount: $0) }, close: {
            defer { withExtendedLifetime(owner) {} }
            try file.close()
        })
    }
    #endif
}

public final class RuneFileWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var append: (@Sendable (Data) throws -> Void)?
    private var finish: (@Sendable () throws -> Void)?
    private var fallback: (any FileHandleProvider)?
    private var accumulated = Data()

    public init(
        write: @escaping @Sendable (Data) throws -> Void,
        close: @escaping @Sendable () throws -> Void = {}
    ) {
        append = write
        finish = close
    }

    /// Legacy providers replace the whole file at once. Validate writability
    /// and truncate at open, then preserve preceding chunks on every write.
    internal init(provider: any FileHandleProvider) throws {
        try provider.writeData(Data())
        fallback = provider
    }

    public func write(_ data: Data) throws {
        try lock.withLock {
            if let append { return try append(data) }
            guard let fallback else { throw FileDialogError("the file writer is closed") }
            let previous = accumulated.count
            accumulated.append(data)
            do { try fallback.writeData(accumulated) }
            catch {
                accumulated.removeLast(accumulated.count - previous)
                throw error
            }
        }
    }

    public func close() throws {
        let close = lock.withLock {
            defer { append = nil; finish = nil; fallback = nil; accumulated = Data() }
            return finish
        }
        try close?()
    }

    deinit { try? close() }

    #if !os(WASI)
    internal convenience init(path: URL, retaining owner: (any Sendable)? = nil) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: path.path) && !manager.createFile(atPath: path.path, contents: nil) {
            throw FileDialogError("cannot create the selected file")
        }
        let file = try Foundation.FileHandle(forWritingTo: path)
        try file.truncate(atOffset: 0)
        self.init(write: { try file.write(contentsOf: $0) }, close: {
            defer { withExtendedLifetime(owner) {} }
            try file.close()
        })
    }
    #endif
}

extension RuneFileHandle {
    /// A stable ID for scripts using webFile(id) or pickedFile(id). No path
    /// or browser object is synthesized for a native provider.
    public var webFileID: UInt32? { webProvider?.id }

    private var baseProvider: (any FileHandleProvider)? {
        var current = provider
        while let tagged = current as? MimeTaggedFileHandleProvider { current = tagged.base }
        return current
    }

    public func reader() throws -> RuneFileReader {
        if let provider = baseProvider {
            if let streaming = provider as? any StreamingFileHandleProvider { return try streaming.reader() }
            return try RuneFileReader(bytes: provider.readData())
        }
        #if os(WASI)
        throw FileDialogError("local filesystem paths are unsupported on web")
        #else
        guard let path else { throw FileDialogError("no readable file backing") }
        return try RuneFileReader(path: URL(fileURLWithPath: path))
        #endif
    }

    public func writer() throws -> RuneFileWriter {
        if let provider = baseProvider {
            if let streaming = provider as? any StreamingFileHandleProvider { return try streaming.writer() }
            return try RuneFileWriter(provider: provider)
        }
        #if os(WASI)
        throw FileDialogError("local filesystem paths are unsupported on web")
        #else
        guard let path else { throw FileDialogError("no writable file backing") }
        return try RuneFileWriter(path: URL(fileURLWithPath: path))
        #endif
    }

    public func readBytes() throws -> Data { try readData() }
    public func writeBytes(_ bytes: Data) throws { try writeData(bytes) }
}

#if !os(WASI)
extension IOSSecurityScopedFileHandleProvider: StreamingFileHandleProvider {
    public func reader() throws -> RuneFileReader {
        try RuneFileReader(path: URL(fileURLWithPath: scopeGuard.path), retaining: scopeGuard)
    }

    public func writer() throws -> RuneFileWriter {
        try RuneFileWriter(path: URL(fileURLWithPath: scopeGuard.path), retaining: scopeGuard)
    }
}
#endif
