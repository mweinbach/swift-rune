import Foundation

// Stable model interchange with the serde-enabled Rust headless diff. Derived
// line offsets and presentation state are rebuilt on read.
extension DiffLine: Codable {
    private enum Keys: String, CodingKey { case kind, old, new, text, changes, pair, noNewline = "no_newline" }
    private enum Kind: String, Codable { case context = "Context", added = "Added", removed = "Removed" }
    private struct Change: Codable {
        let start: Int
        let end: Int
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Keys.self)
        let kind: DiffLineKind
        switch try data.decode(Kind.self, forKey: .kind) {
        case .context: kind = .context
        case .added: kind = .addition
        case .removed: kind = .deletion
        }
        let changes = try data.decode([Change].self, forKey: .changes).map { change in
            guard change.start >= 0, change.start <= change.end else {
                throw DecodingError.dataCorruptedError(forKey: .changes, in: data, debugDescription: "Invalid byte range")
            }
            return change.start..<change.end
        }
        self.init(
            kind: kind,
            oldNumber: try data.decodeIfPresent(Int.self, forKey: .old),
            newNumber: try data.decodeIfPresent(Int.self, forKey: .new),
            text: try data.decode(String.self, forKey: .text),
            noNewline: try data.decode(Bool.self, forKey: .noNewline),
            changes: changes,
            pair: try data.decodeIfPresent(Int.self, forKey: .pair)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: Keys.self)
        let code: Kind = switch kind {
        case .context: .context
        case .addition: .added
        case .deletion: .removed
        }
        try data.encode(code, forKey: .kind)
        try data.encode(oldNumber, forKey: .old)
        try data.encode(newNumber, forKey: .new)
        try data.encode(text, forKey: .text)
        try data.encode(changes.map { Change(start: $0.lowerBound, end: $0.upperBound) }, forKey: .changes)
        try data.encode(pair, forKey: .pair)
        try data.encode(noNewline, forKey: .noNewline)
    }
}

extension DiffHunk: Codable {
    private enum Keys: String, CodingKey {
        case oldStart = "old_start", oldCount = "old_count", newStart = "new_start", newCount = "new_count"
        case section, lines, header
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Keys.self)
        let section = try data.decode(String.self, forKey: .section)
        self.init(
            header: try data.decodeIfPresent(String.self, forKey: .header),
            section: section.isEmpty ? nil : section,
            oldStart: try data.decode(Int.self, forKey: .oldStart),
            oldCount: try data.decode(Int.self, forKey: .oldCount),
            newStart: try data.decode(Int.self, forKey: .newStart),
            newCount: try data.decode(Int.self, forKey: .newCount),
            lines: try data.decode([DiffLine].self, forKey: .lines)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: Keys.self)
        try data.encode(oldStart, forKey: .oldStart)
        try data.encode(oldCount, forKey: .oldCount)
        try data.encode(newStart, forKey: .newStart)
        try data.encode(newCount, forKey: .newCount)
        try data.encode(section ?? "", forKey: .section)
        try data.encode(lines, forKey: .lines)
        if header != unifiedHeader { try data.encode(header, forKey: .header) }
    }
}

extension FileDiff: Codable {
    private enum Keys: String, CodingKey {
        case oldPath = "old_path", newPath = "new_path", status, similarity
        case oldMode = "old_mode", newMode = "new_mode", binary, hunks, sources
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Keys.self)
        let oldPath = try data.decodeIfPresent(String.self, forKey: .oldPath) ?? "/dev/null"
        let newPath = try data.decodeIfPresent(String.self, forKey: .newPath) ?? "/dev/null"
        let status: FileStatus
        switch try data.decode(String.self, forKey: .status) {
        case "Modified": status = .modified
        case "Added": status = .added
        case "Deleted": status = .deleted
        case "Renamed": status = .renamed(from: oldPath)
        case "Copied": status = .copied
        default:
            throw DecodingError.dataCorruptedError(forKey: .status, in: data, debugDescription: "Invalid file status")
        }
        var source: DiffSource?
        if let texts = try data.decodeIfPresent([String].self, forKey: .sources) {
            guard texts.count == 2 else {
                throw DecodingError.dataCorruptedError(forKey: .sources, in: data, debugDescription: "Expected two sources")
            }
            source = DiffSource(old: texts[0], new: texts[1])
        }
        self.init(
            oldPath: oldPath, newPath: newPath, status: status,
            similarity: try data.decodeIfPresent(UInt8.self, forKey: .similarity),
            oldMode: try data.decodeIfPresent(String.self, forKey: .oldMode),
            newMode: try data.decodeIfPresent(String.self, forKey: .newMode),
            hunks: try data.decode([DiffHunk].self, forKey: .hunks),
            isBinary: try data.decode(Bool.self, forKey: .binary),
            source: source
        )
    }

    public func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: Keys.self)
        try data.encode(oldPath == "/dev/null" ? nil : oldPath, forKey: .oldPath)
        try data.encode(newPath == "/dev/null" ? nil : newPath, forKey: .newPath)
        try data.encode(status.label, forKey: .status)
        try data.encode(similarity, forKey: .similarity)
        try data.encode(oldMode, forKey: .oldMode)
        try data.encode(newMode, forKey: .newMode)
        try data.encode(isBinary, forKey: .binary)
        try data.encode(hunks, forKey: .hunks)
        if let source { try data.encode([source[.old], source[.new]], forKey: .sources) }
    }
}
