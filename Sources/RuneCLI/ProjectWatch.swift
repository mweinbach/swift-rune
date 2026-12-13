import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

typealias ProjectSnapshot = [String: Data]

struct ProjectSnapshotDiff: Equatable {
    let added: [String]
    let removed: [String]
    let modified: [String]
    var isEmpty: Bool { added.isEmpty && removed.isEmpty && modified.isEmpty }
    var allChanged: [String] { (added + removed + modified).sorted(by: ProjectWatch.less) }

    init(before: ProjectSnapshot, after: ProjectSnapshot) {
        added = after.keys.filter { before[$0] == nil }.sorted(by: ProjectWatch.less)
        removed = before.keys.filter { after[$0] == nil }.sorted(by: ProjectWatch.less)
        modified = after.keys.filter { before[$0] != nil && before[$0] != after[$0] }.sorted(by: ProjectWatch.less)
    }
}

/// Files which can be safely copied into a development workspace. Editor
/// saves often replace a file atomically, so identity and ctime are part
/// of the stamp even if its size and modification time match.
enum ProjectWatch {
    static let ignoredFolders: Set<String> = [
        ".build", ".swiftpm", ".git", "target", "__pycache__", "node_modules",
    ]

    static func less(_ lhs: String, _ rhs: String) -> Bool { lhs.utf8.lexicographicallyPrecedes(rhs.utf8) }

    static func ignores(_ path: URL) -> Bool {
        let name = path.lastPathComponent
        return name == ".git" || name.hasPrefix(".env") || path.pathExtension == "pem" || path.pathExtension == "key"
    }

    static func walk(_ root: URL, skipping: Set<String> = []) -> [String] {
        let manager = FileManager.default
        let properties: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var pending = [(root, "")], files = [String]()
        while let (directory, key) = pending.popLast() {
            guard let entries = try? manager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: Array(properties)) else { continue }
            for file in entries {
                let name = file.lastPathComponent
                guard let values = try? file.resourceValues(forKeys: properties),
                      values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    if !ignoredFolders.contains(name) && !skipping.contains(file.path) {
                        pending.append((file, key + name + "/"))
                    }
                } else if values.isRegularFile == true && !ignores(file) {
                    files.append(key + name)
                }
            }
        }
        return files.sorted(by: less)
    }

    static func read(_ file: URL) throws -> Data {
        #if canImport(Darwin) || canImport(Glibc)
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw CLIError("not a regular file: \(file.path)")
        }
        return try handle.readToEnd() ?? Data()
        #else
        return try Data(contentsOf: file)
        #endif
    }
}

struct ProjectFileCache {
    private struct Stamp: Equatable {
        let length: UInt64
        let modified, modifiedNS: Int64
        let device, inode: UInt64
        let changed, changedNS: Int64

        init?(_ file: URL) throws {
            #if canImport(Darwin) || canImport(Glibc)
            var value = stat()
            guard lstat(file.path, &value) == 0 else {
                if errno == ENOENT || errno == ENOTDIR { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard value.st_mode & S_IFMT == S_IFREG else { return nil }
            length = UInt64(clamping: value.st_size)
            device = UInt64(truncatingIfNeeded: value.st_dev)
            inode = UInt64(value.st_ino)
            #if canImport(Darwin)
            let m = value.st_mtimespec, c = value.st_ctimespec
            #else
            let m = value.st_mtim, c = value.st_ctim
            #endif
            modified = Int64(m.tv_sec)
            modifiedNS = Int64(m.tv_nsec)
            changed = Int64(c.tv_sec)
            changedNS = Int64(c.tv_nsec)
            #else
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
            length = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            let date = (attrs[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            modified = Int64(bitPattern: date.bitPattern)
            modifiedNS = 0
            device = (attrs[.systemNumber] as? NSNumber)?.uint64Value ?? 0
            inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            changed = 0
            changedNS = 0
            #endif
        }
    }

    private struct Entry {
        let file: URL
        let stamp: Stamp
        let bytes: Data
    }

    private var entries = [String: Entry]()

    /// Read the whole change set or retain the previous cache. Retrying
    /// after a partial save must never splice two versions into a plugin.
    mutating func scan(_ sources: [String: URL],
                       read: (URL) throws -> Data = ProjectWatch.read) throws -> ProjectSnapshot {
        var updated = [String: Entry]()
        updated.reserveCapacity(sources.count)
        for (key, file) in sources {
            if ProjectWatch.ignores(file) { continue }
            guard let before = try Stamp(file) else { continue }
            if let old = entries[key], old.file == file, old.stamp == before {
                updated[key] = old
                continue
            }
            let data = try read(file)
            guard before == (try Stamp(file)), data.count == before.length else {
                throw CLIError("input changed while reading: \(key)")
            }
            updated[key] = Entry(file: file, stamp: before, bytes: data)
        }
        entries = updated
        return updated.mapValues(\.bytes)
    }
}
