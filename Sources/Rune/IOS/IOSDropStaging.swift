import Foundation

/// A single byte allowance covers all representations in one drop, including
/// failed or late provider callbacks. Only completed copies consume it.
struct IOSDropStaging {
    private(set) var remaining: Int

    init(remaining: Int = IOSDropTypes.batchLimit) {
        self.remaining = max(0, remaining)
    }

    static func leaf(_ raw: String) -> String? {
        let tail = raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? ""
        var name = ""
        for scalar in tail.unicodeScalars {
            if scalar.properties.generalCategory == .control || scalar == ":" { continue }
            name.unicodeScalars.append(scalar)
            if name.utf8.count >= 120 { break }
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                         .drop(while: { $0 == "." })
                         .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "." || trimmed == ".." ? nil : trimmed
    }

    static func filename(at index: Int, suggested: String?, source: String?, fallback: String?) -> String {
        let original = source.flatMap(leaf)
        let originalExt = original.map { ($0 as NSString).pathExtension } ?? ""
        let ext = originalExt.isEmpty ? fallback : originalExt
        if let name = suggested.flatMap(leaf) {
            guard let ext, !ext.isEmpty else { return name }
            if originalExt.isEmpty && !(name as NSString).pathExtension.isEmpty { return name }
            return (name as NSString).deletingPathExtension + "." + ext
        }
        let base = original ?? "drop-\(index + 1)"
        guard let ext, !ext.isEmpty, originalExt.isEmpty else { return base }
        return base + "." + ext
    }

    mutating func decode(_ data: Data, url: Bool) -> String? {
        let limit = url ? ClipboardURIList.maxURLBytes : IOSDropTypes.textLimit
        guard let end = data.lastIndex(where: { $0 != 0 }) else { return nil }
        let bytes = data[...end]
        guard bytes.count <= min(limit, remaining) else { return nil }
        let text: String
        if url {
            guard let raw = String(bytes: bytes, encoding: .utf8),
                  let clean = ClipboardURIList.sanitizeURL(raw) else { return nil }
            text = clean
        } else {
            text = String(decoding: bytes, as: UTF8.self)
        }
        let charge = max(text.utf8.count, bytes.count)
        guard charge <= remaining else { return nil }
        remaining -= charge
        return text
    }

    enum Loaded: Sendable, Equatable { case file(URL), text(String) }

    struct Result: Sendable, Equatable {
        let files: [URL]
        let text: String?
        init(_ items: [Loaded?]) {
            var paths: [URL] = []
            var chunks: [String] = []
            for item in items {
                switch item {
                case .file(let url): paths.append(url)
                case .text(let value) where !value.isEmpty: chunks.append(value)
                default: break
                }
            }
            files = paths
            text = chunks.isEmpty ? nil : chunks.joined(separator: "\n")
        }
    }

    #if !os(WASI)
    static func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-ios-drops", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    enum Failure: Error { case exceededLimit, invalidFile, exhaustedNames }

    /// Reserve without clobbering duplicate names. An NSItemProvider URL
    /// may disappear as soon as its callback returns.
    private static func reserve(_ name: String, in folder: URL) throws -> URL {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for n in 1..<10_000 {
            let suffix = ext.isEmpty ? "" : "." + ext
            let next = n == 1 ? name : stem + "-\(n)" + suffix
            let url = folder.appendingPathComponent(next)
            do {
                try Data().write(to: url, options: .withoutOverwriting)
                return url
            } catch where FileManager.default.fileExists(atPath: url.path) {
                continue
            }
        }
        throw Failure.exhaustedNames
    }

    mutating func stage(_ data: Data, name: String, in folder: URL, limit: Int) throws -> URL {
        guard data.count <= min(limit, remaining) else { throw Failure.exceededLimit }
        guard let clean = Self.leaf(name) else { throw Failure.invalidFile }
        let url = try Self.reserve(clean, in: folder)
        do {
            try data.write(to: url)
            remaining -= data.count
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    mutating func copy(_ source: URL, name: String, in folder: URL, limit: Int) throws -> URL {
        guard source.isFileURL else { throw Failure.invalidFile }
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let clean = Self.leaf(name) else { throw Failure.invalidFile }
        let from = try FileHandle(forReadingFrom: source)
        defer { try? from.close() }
        let url = try Self.reserve(clean, in: folder)
        do {
            let destination = try FileHandle(forWritingTo: url)
            defer { try? destination.close() }
            let cap = min(limit, remaining)
            var written = 0
            while let data = try from.read(upToCount: 64 * 1024), !data.isEmpty {
                guard data.count <= cap - written else { throw Failure.exceededLimit }
                try destination.write(contentsOf: data)
                written += data.count
            }
            try destination.synchronize()
            remaining -= written
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
    #endif
}
