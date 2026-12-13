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

/// Private spill files are scoped to one cache lifetime. Only indexed files
/// are removed on invalidation, so multiple streams can share a directory.
internal final class RemoteDiskCache {
    private struct Entry {
        let path: URL
        let size: UInt64
    }

    private let directory: URL
    private let namespace: String
    private let maxBytes: UInt64
    private var entries = ChunkLRU<Entry>()
    private(set) var bytes: UInt64 = 0
    private(set) var evictions = 0
    var count: Int { entries.count }

    init(directory: URL, key: String, maxBytes: UInt64) throws {
        guard directory.isFileURL, !directory.path.utf8.contains(0), !ImageCache.isUNCOrDevicePath(directory.path) else {
            throw RemoteError.diskCache
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch { throw RemoteError.diskCache }
        self.directory = directory
        self.maxBytes = maxBytes
        let digest = key.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
        namespace = String(digest, radix: 16) + "_" + UUID().uuidString
    }

    deinit { clear() }

    func contains(_ index: UInt64) -> Bool { entries.contains(index) }

    func discard(_ index: UInt64) {
        guard let entry = entries.remove(index) else { return }
        bytes -= entry.size
        Self.delete(entry.path)
    }

    func clear() {
        while let (_, entry) = entries.popOldest() { Self.delete(entry.path) }
        bytes = 0
    }

    func write(_ index: UInt64, data: Data) {
        let length = UInt64(data.count)
        guard length > 0, length <= maxBytes else { return }
        discard(index)
        while bytes > maxBytes - length {
            guard let (_, entry) = entries.popOldest() else { return }
            bytes -= entry.size
            if evictions < .max { evictions += 1 }
            Self.delete(entry.path)
        }
        let name = "rune_chunk_\(namespace)_\(String(index, radix: 16))"
        let temporary = directory.appendingPathComponent(".\(name)_\(UUID().uuidString).tmp")
        let final = directory.appendingPathComponent(name + ".bin")
        do {
            try Self.writeExclusive(data, to: temporary)
            do {
                try FileManager.default.moveItem(at: temporary, to: final)
            } catch {
                Self.delete(temporary)
                return
            }
            entries.append(index, Entry(path: final, size: length))
            bytes += length
        } catch {
            // A full or unavailable cache disk never invalidates a media read.
        }
    }

    func read(_ index: UInt64) -> Data? {
        guard let entry = entries.touch(index) else { return nil }
        do {
            let result = try Self.readRegular(entry.path, expected: entry.size)
            guard UInt64(result.count) == entry.size else { throw RemoteError.diskCache }
            return result
        } catch {
            discard(index)
            return nil
        }
    }

    #if !os(WASI) && (canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android))
    private static func delete(_ path: URL) {
        // Unlike recursive directory removal, unlink cannot descend into a
        // directory substituted for a cache file by another process.
        _ = unlink(path.path)
    }

    private static func writeExclusive(_ data: Data, to path: URL) throws {
        let fd = open(path.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw RemoteError.diskCache }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            try? file.close()
            delete(path)
            throw error
        }
    }

    private static func readRegular(_ path: URL, expected: UInt64) throws -> Data {
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw RemoteError.diskCache }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0,
              UInt64(info.st_size) == expected, let count = Int(exactly: expected), count < Int.max else {
            throw RemoteError.diskCache
        }
        var result = Data()
        while result.count <= count {
            guard let block = try file.read(upToCount: min(count - result.count + 1, 64 * 1024)),
                  !block.isEmpty else { break }
            result.append(block)
        }
        return result
    }
    #else
    private static func delete(_ path: URL) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path.path)
        guard attrs?[.type] as? FileAttributeType == .typeRegular else { return }
        try? FileManager.default.removeItem(at: path)
    }

    private static func writeExclusive(_ data: Data, to path: URL) throws {
        try data.write(to: path, options: .withoutOverwriting)
    }

    private static func readRegular(_ path: URL, expected: UInt64) throws -> Data {
        let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw RemoteError.diskCache }
        return try ImageCache.readRegularFile(path, maxBytes: expected)
    }
    #endif
}
