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

extension InspectionOutput {
    private func withDirectory(create: Bool, _ body: (Int32) throws -> Void) throws {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(root.path, flags)
        guard fd >= 0 else { throw InspectionFailure.diagnostic("\(method) failed to open output root (errno \(errno))") }
        defer { _ = close(fd) }
        for name in parents {
            if create, mkdirat(fd, name, mode_t(0o700)) != 0 && errno != EEXIST {
                throw InspectionFailure.diagnostic("\(method) failed to create directory \(name) (errno \(errno))")
            }
            let next = openat(fd, name, flags)
            if next < 0 && !create && errno == ENOENT { return }
            guard next >= 0 else { throw InspectionFailure.diagnostic("\(method) refuses symlink or inaccessible parent \(name)") }
            _ = close(fd)
            fd = next
        }
        try body(fd)
    }

    func check() throws {
        try withDirectory(create: false) { fd in
            var info = stat()
            guard fstatat(fd, leaf, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
                throw InspectionFailure.diagnostic("\(method) refuses to overwrite existing file \(original)")
            }
        }
    }

    func create(_ body: (_ sink: (Data) throws -> Void) throws -> Void) throws {
        try withDirectory(create: true) { fd in
            let file = openat(fd, leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            guard file >= 0 else {
                if errno == EEXIST { throw InspectionFailure.diagnostic("\(method) refuses to overwrite existing file \(original)") }
                throw InspectionFailure.diagnostic("\(method) failed to create \(original) (errno \(errno))")
            }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            do {
                try body { data in try handle.write(contentsOf: data) }
                try handle.close()
            } catch {
                var openFile = stat(), current = stat()
                if fstat(file, &openFile) == 0, fstatat(fd, leaf, &current, AT_SYMLINK_NOFOLLOW) == 0,
                   openFile.st_dev == current.st_dev && openFile.st_ino == current.st_ino {
                    _ = unlinkat(fd, leaf, 0)
                }
                try? handle.close()
                throw error
            }
        }
    }
}
#endif
