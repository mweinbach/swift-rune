#if os(Windows)
import Foundation
import WinSDK

/// Reparse points include symlinks and junctions. Open the point itself,
/// checking the returned handle before reading or truncating its contents.
final class PreviewDirectoryHandle {
    private let url: URL

    private let directory: HANDLE
    private let parent: PreviewDirectoryHandle?

    init(_ url: URL, parent: PreviewDirectoryHandle? = nil) throws {
        // Keep every component open without FILE_SHARE_DELETE while walking
        // it so a reparse point cannot be swapped into an already checked path.
        let handle = url.path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                        nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            throw PreviewError.diagnostic("failed to open directory \(url.path)")
        }
        var metadata = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &metadata),
              metadata.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0,
              metadata.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0 else {
            _ = CloseHandle(handle)
            throw PreviewError.diagnostic("\(url.path) must be a real directory (symlinks and junctions are rejected)")
        }
        self.directory = handle
        self.parent = parent
        self.url = url
    }

    deinit { _ = CloseHandle(directory) }

    func child(_ name: String, create: Bool) throws -> PreviewDirectoryHandle {
        let child = url.appendingPathComponent(name, isDirectory: true)
        if create { try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true) }
        return try PreviewDirectoryHandle(child, parent: self)
    }

    private func openFile(_ name: String, write: Bool, optional: Bool) throws -> (handle: HANDLE, size: UInt64)? {
        let path = url.appendingPathComponent(name).path
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, write ? DWORD(GENERIC_WRITE) : DWORD(GENERIC_READ),
                        DWORD(FILE_SHARE_READ), nil, write ? DWORD(OPEN_ALWAYS) : DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            if optional {
                if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) { return nil }
                let flags = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
                if flags != DWORD.max && flags & (DWORD(FILE_ATTRIBUTE_REPARSE_POINT) | DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0 {
                    return nil
                }
            }
            throw PreviewError.diagnostic("failed to open \(path) (Windows error \(code))")
        }
        var metadata = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &metadata) else {
            _ = CloseHandle(handle)
            throw PreviewError.diagnostic("failed to stat \(path)")
        }
        let flags = metadata.dwFileAttributes
        guard GetFileType(handle) == DWORD(FILE_TYPE_DISK),
              flags & (DWORD(FILE_ATTRIBUTE_REPARSE_POINT) | DWORD(FILE_ATTRIBUTE_DIRECTORY)) == 0,
              !write || metadata.nNumberOfLinks == 1 else {
            _ = CloseHandle(handle)
            if optional { return nil }
            throw PreviewError.diagnostic("\(path) must be a regular file (links are rejected)")
        }
        let size = (UInt64(metadata.nFileSizeHigh) << 32) | UInt64(metadata.nFileSizeLow)
        return (handle, size)
    }

    func checkRegularFile(_ name: String) throws {
        let path = url.appendingPathComponent(name, isDirectory: false).path
        let flags = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        let invalid = DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)
        guard flags != DWORD.max, flags & invalid == 0 else {
            throw PreviewError.diagnostic("\(path) must be a regular file")
        }
    }

    func openRead(_ name: String, optional: Bool) throws -> PreviewFileReader? {
        guard let file = try openFile(name, write: false, optional: optional) else { return nil }
        return PreviewFileReader(handle: file.handle, size: file.size)
    }

    func write(_ name: String, bytes: [UInt8]) throws {
        guard let (handle, _) = try openFile(name, write: true, optional: false) else {
            throw PreviewError.diagnostic("failed to open \(name) for writing")
        }
        defer { _ = CloseHandle(handle) }
        guard SetEndOfFile(handle) else { throw PreviewError.diagnostic("failed to truncate \(name)") }
        try bytes.withUnsafeBytes { raw in
            guard let first = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                var count: DWORD = 0
                let length = DWORD(min(raw.count - offset, 65_536))
                guard WriteFile(handle, first.advanced(by: offset), length, &count, nil), count > 0 else {
                    throw PreviewError.diagnostic("failed to write \(name)")
                }
                offset += Int(count)
            }
        }
    }
}

public final class PreviewFileReader {
    private var handle: HANDLE?
    let size: UInt64

    fileprivate init(handle: HANDLE, size: UInt64) {
        self.handle = handle
        self.size = size
    }

    deinit { if let handle { _ = CloseHandle(handle) } }

    public func read(upToCount count: Int) throws -> Data {
        guard count >= 0 else { throw PreviewError("negative read length") }
        guard let handle else { throw PreviewError("file already closed") }
        if count == 0 { return Data() }
        let requested = min(65_536, count)
        var block = Data(count: requested)
        var received: DWORD = 0
        let ok = block.withUnsafeMutableBytes {
            ReadFile(handle, $0.baseAddress, DWORD(requested), &received, nil)
        }
        guard ok else { throw PreviewError("regular file read failed") }
        block.count = Int(received)
        return block
    }

    public func close() throws {
        guard let handle else { return }
        guard CloseHandle(handle) else { throw PreviewError("regular file close failed") }
        self.handle = nil
    }
}

public func isSymlinkOrReparse(_ url: URL) throws -> Bool {
    guard url.isFileURL && !url.path.utf8.contains(0) else { throw PreviewError("invalid file path") }
    let attributes = url.path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
    guard attributes != DWORD.max else { throw PreviewError.diagnostic("failed to stat \(url.path)") }
    return attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
}
#endif
