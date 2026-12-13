#if os(Linux) || os(Android) || os(Windows) || canImport(Darwin)
import Foundation
import RuneRef
#if os(Android)
import Android
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import CRuneGL
#else
import Darwin
#endif

extension PipelineCache {
    #if os(Windows)
    private static func windowsPath(_ file: URL) -> [UInt16]? {
        guard file.isFileURL, let path = file.withUnsafeFileSystemRepresentation({
            $0.map(String.init(cString:))
        }) else { return nil }
        return Array(path.replacingOccurrences(of: "/", with: "\\").utf16) + [0]
    }
    #endif

    static func read(_ file: URL, expectedKey: [UInt8]) -> Payload? {
        #if os(Windows)
        guard let path = windowsPath(file) else { return nil }
        var length: UInt32 = 0
        guard let raw = rune_gl_cache_read(path, UInt32(headerLength + maxBytes), &length) else { return nil }
        defer { rune_gl_cache_free(raw) }
        let bytes = Array(UnsafeBufferPointer(start: raw, count: Int(length)))
        #else
        let fd = file.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        let limit = maxBytes + headerLength
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= headerLength, info.st_size <= limit else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(Int(info.st_size))
        do {
            while bytes.count <= limit {
                let size = min(limit + 1 - bytes.count, 128 * 1024)
                guard let data = try handle.read(upToCount: size), !data.isEmpty else { break }
                bytes.append(contentsOf: data)
            }
        } catch { return nil }
        guard bytes.count <= limit else { return nil }
        #endif
        return try? decode(bytes, expectedKey: expectedKey)
    }

    private static func otherProcessTemp(_ name: String) -> Bool {
        guard name.hasPrefix("vk-"), name.hasSuffix(".tmp") else { return false }
        let parts = name.dropFirst(3).dropLast(4).split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 3 && UInt32(parts[1]).map { $0 != UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier) } == true
    }

    static func expiredOrphan(modified: Date, now: Date) -> Bool {
        now.timeIntervalSince(modified) >= orphanAge
    }

    private static func removeFile(_ url: URL) {
        // unlink never follows a symlink or recursively deletes a directory.
        #if os(Windows)
        if let path = windowsPath(url) { rune_gl_cache_remove(path) }
        #else
        url.withUnsafeFileSystemRepresentation { if let path = $0 { _ = unlink(path) } }
        #endif
    }

    private static func prune(_ directory: URL, keep: String, policy: PrunePolicy) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return }
        let now = Date()
        var siblings: [(Date, String, URL)] = []
        for name in names where name != keep {
            let binary = name.hasPrefix("vk-") && name.hasSuffix(".bin")
            guard binary || otherProcessTemp(name) else { continue }
            let path = directory.appendingPathComponent(name)
            switch policy {
            case .private:
                removeFile(path)
            case .shared:
                let attributes = try? manager.attributesOfItem(atPath: path.path)
                let modified = attributes?[.modificationDate] as? Date
                if binary {
                    siblings.append((modified ?? Date(timeIntervalSince1970: 0), name, path))
                } else if let modified, expiredOrphan(modified: modified, now: now) {
                    removeFile(path)
                }
            }
        }
        guard case .shared(let maxBins) = policy, siblings.count >= maxBins else { return }
        siblings.sort { lhs, rhs in
            lhs.0 != rhs.0 ? lhs.0 > rhs.0 : lhs.1 > rhs.1
        }
        for (_, _, url) in siblings.dropFirst(max(1, maxBins) - 1) { removeFile(url) }
    }

    @discardableResult
    static func write(
        directory: URL, key: [UInt8], payload: [UInt8], policy: PrunePolicy
    ) throws -> URL {
        guard let encoded = encode(key: key, payload: payload) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return try store(directory: directory, key: key, encoded: encoded, policy: policy)
    }

    private static func store(
        directory: URL, key: [UInt8], encoded: [UInt8], policy: PrunePolicy
    ) throws -> URL {
        let manager = FileManager.default
        #if os(Windows)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        #else
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        #endif
        let name = filename(key)
        let target = directory.appendingPathComponent(name)
        let seq = UInt64.random(in: .min ... .max)
        let pid = ProcessInfo.processInfo.processIdentifier
        let tmp = directory.appendingPathComponent("vk-\(keyPrefix(key))-\(pid)-\(seq).tmp")
        #if os(Windows)
        guard let draft = windowsPath(tmp), let final = windowsPath(target),
              rune_gl_cache_publish(draft, final, encoded, UInt32(encoded.count)) != 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        #else
        let fd = tmp.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer { if !published { removeFile(tmp) } }
        try file.write(contentsOf: Data(encoded))
        try file.close()
        let status = tmp.withUnsafeFileSystemRepresentation { from in
            target.withUnsafeFileSystemRepresentation { to -> Int32 in
                guard let from, let to else { return -1 }
                return rename(from, to)
            }
        }
        guard status == 0 else { throw CocoaError(.fileWriteUnknown) }
        published = true
        #endif
        prune(directory, keep: name, policy: policy)
        return target
    }

    static func sync(
        directory: URL, key: [UInt8], bytes: [UInt8], policy: PrunePolicy, coordinator: SaveCoordinator
    ) -> SyncOutcome {
        guard !bytes.isEmpty else { return .cleared }
        guard key.count == 32 else { return .failed }
        guard bytes.count <= maxBytes else {
            removeFile(directory.appendingPathComponent(filename(key)))
            coordinator.clearLastHash()
            return .cleared
        }
        let hash = Blake3.hash(bytes)
        guard coordinator.shouldWrite(hash) else { return .persisted(hash: hash, wroteDisk: false) }
        let encoded = encode(key: key, payload: bytes, hash: hash)
        do {
            _ = try store(directory: directory, key: key, encoded: encoded, policy: policy)
            return .persisted(hash: hash, wroteDisk: true)
        } catch {
            return .failed
        }
    }
}
#endif
