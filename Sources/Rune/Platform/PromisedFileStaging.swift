import Foundation
#if canImport(Darwin)
import Darwin
#elseif os(Linux)
import Glibc
#endif

extension PromisedFile {
    /// Give every descriptor one safe, case-insensitively unique leaf. The suffix
    /// belongs before a short extension and counts against the filename budget.
    internal static func uniqueNames(_ names: [String]) -> [String] {
        var used: Set<String> = []
        var next: [String: Int] = [:]
        return names.map { raw in
            let base = sanitize(raw)
            let key = base.lowercased()
            if used.insert(key).inserted { return base }
            var n = next[key] ?? 2
            let ext: String
            if let dot = base.lastIndex(of: "."), dot > base.startIndex, base[dot...].utf8.count <= 64 {
                ext = String(base[dot...])
            } else {
                ext = ""
            }
            let stem = base.dropLast(ext.count)
            while true {
                let suffix = " (\(n))" + ext
                var prefix = ""
                let limit = 255 - suffix.utf8.count
                for scalar in stem.unicodeScalars {
                    if prefix.utf8.count + scalar.utf8.count > limit { break }
                    prefix.unicodeScalars.append(scalar)
                }
                let candidate = prefix + suffix
                n += 1
                if used.insert(candidate.lowercased()).inserted {
                    next[key] = n
                    return candidate
                }
            }
        }
    }
}

#if !os(WASI)
/// Files materialized for a drop may be opened asynchronously after the drag
/// finishes. Keep successful batches and sweep old batches on the next run.
internal enum TransferStaging {
    enum Kind: String, Sendable {
        case inbound = "rune-drops"
        case outbound = "rune-drag-promises"
    }

    private final class SweepState: @unchecked Sendable {
        private let lock = NSLock()
        private var visited: Set<Kind> = []

        func firstVisit(_ kind: Kind) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return visited.insert(kind).inserted
        }
    }

    private static let swept = SweepState()
    private static let prefix = "swift-rune-"

    static func create(_ kind: Kind) throws -> URL {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent(kind.rawValue, isDirectory: true)
        #if os(Windows)
        let attributes: [FileAttributeKey: Any] = [:]
        #else
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #endif
        if !files.fileExists(atPath: base.path) {
            do { try files.createDirectory(at: base, withIntermediateDirectories: false, attributes: attributes) }
            catch where files.fileExists(atPath: base.path) { /* Another drag created it first. */ }
        }
        let parent = try files.attributesOfItem(atPath: base.path)
        guard parent[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        #if canImport(Darwin) || os(Linux)
        guard let owner = parent[.ownerAccountID] as? NSNumber, owner.uint32Value == geteuid(),
              let mode = parent[.posixPermissions] as? NSNumber, (mode.uint32Value & 0o022) == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        #endif
        if swept.firstVisit(kind) { sweep(in: base, now: Date()) }
        let directory = base.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: attributes)
        return directory
    }

    static func sweep(in base: URL, now: Date, age: TimeInterval = 24 * 60 * 60) {
        let files = FileManager.default
        guard let contents = try? files.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return }
        for url in contents {
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  let attributes = try? files.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  let modified = attributes[.modificationDate] as? Date, now.timeIntervalSince(modified) >= age
            else { continue }
            try? files.removeItem(at: url)
        }
    }

    /// A failed writer does not hide independent promises in the same offer.
    static func stage(_ promises: [PromisedFile], in directory: URL) -> [URL] {
        let names = PromisedFile.uniqueNames(promises.map(\.name))
        var written: [URL] = []
        for (promise, name) in zip(promises, names) {
            let url = directory.appendingPathComponent(name)
            do {
                try promise.fulfill(to: url)
                written.append(url)
            } catch {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return written
    }

    static func uriList(paths: [URL], promises: [PromisedFile]) -> Data? {
        var all = paths
        if !promises.isEmpty, let dir = try? create(.outbound) {
            let staged = stage(promises, in: dir)
            if staged.isEmpty { try? FileManager.default.removeItem(at: dir) }
            all.append(contentsOf: staged)
        }
        let encoded = ClipboardURIList.encode(files: all)
        return encoded.isEmpty ? nil : encoded
    }
}
#endif
