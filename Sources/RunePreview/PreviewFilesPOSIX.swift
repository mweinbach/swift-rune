#if !os(WASI) && !os(Windows)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#endif

/// All lookup below the selected root is descriptor-relative. A rename or
/// substitution with a symlink cannot redirect a subsequent openat call.
final class PreviewDirectoryHandle {
    private static var directoryFlags: Int32 { O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC }
    private let fd: Int32

    init(_ url: URL) throws {
        var path = url.path
        while path.utf8.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let directory = open(path, Self.directoryFlags)
        guard directory >= 0 else { throw PreviewError.diagnostic("\(path) must be a real directory (symlinks are rejected)") }
        fd = directory
    }

    private init(_ descriptor: Int32) { fd = descriptor }
    deinit { _ = close(fd) }

    func child(_ name: String, create: Bool) throws -> PreviewDirectoryHandle {
        if create && mkdirat(fd, name, mode_t(0o755)) != 0 && errno != EEXIST {
            throw PreviewError.diagnostic("failed to create directory \(name) (errno \(errno))")
        }
        let directory = openat(fd, name, Self.directoryFlags)
        guard directory >= 0 else { throw PreviewError.diagnostic("refusing to traverse non-directory or symlink \(name)") }
        return PreviewDirectoryHandle(directory)
    }

    func checkRegularFile(_ name: String) throws {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else {
            throw PreviewError.diagnostic("\(name) must be a regular file")
        }
    }

    func openRead(_ name: String, optional: Bool) throws -> PreviewFileReader? {
        let descriptor = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            if optional && [ENOENT, ELOOP, ENXIO, EOPNOTSUPP].contains(code) { return nil }
            throw PreviewError.diagnostic("failed to open \(name) as a regular file (symlinks are rejected, errno \(code))")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw PreviewError.diagnostic("failed to stat \(name)") }
        guard info.st_mode & S_IFMT == S_IFREG else {
            if optional { return nil }
            throw PreviewError.diagnostic("\(name) must be a regular file")
        }
        guard info.st_size >= 0 else { throw PreviewFileFailure.limit }
        return PreviewFileReader(handle: handle, size: UInt64(info.st_size))
    }

    func write(_ name: String, bytes: [UInt8]) throws {
        let flags = O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_CREAT
        let descriptor = openat(fd, name, flags, mode_t(0o644))
        guard descriptor >= 0 else { throw PreviewError.diagnostic("refusing to overwrite symlink or non-file \(name)") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw PreviewError.diagnostic("refusing to overwrite linked or non-regular file \(name)")
        }
        // Validate the descriptor before truncation, including existing files.
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: bytes)
    }
}

/// An already validated regular file. Reads stay on the original descriptor
/// if the path is renamed or replaced.
public final class PreviewFileReader {
    private let handle: FileHandle
    let size: UInt64

    fileprivate init(handle: FileHandle, size: UInt64) {
        self.handle = handle
        self.size = size
    }

    public func read(upToCount count: Int) throws -> Data {
        guard count >= 0 else { throw PreviewError("negative read length") }
        if count == 0 { return Data() }
        return try handle.read(upToCount: min(count, 65_536)) ?? Data()
    }

    public func close() throws { try handle.close() }
}

public func isSymlinkOrReparse(_ url: URL) throws -> Bool {
    guard url.isFileURL && !url.path.utf8.contains(0) else { throw PreviewError("invalid file path") }
    var path = url.path
    while path.utf8.count > 1 && path.hasSuffix("/") { path.removeLast() }
    var info = stat()
    guard lstat(path, &info) == 0 else { throw PreviewError.diagnostic("failed to stat \(path)") }
    return info.st_mode & S_IFMT == S_IFLNK
}
#endif
