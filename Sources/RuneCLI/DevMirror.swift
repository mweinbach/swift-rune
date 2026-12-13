import Foundation

struct DevMirror {
    let directory: URL
    let crateKey: String

    init(directory: URL, crateKey: String) {
        self.directory = directory.standardizedFileURL
        self.crateKey = crateKey
    }

    static func cargo(_ key: String, in snapshot: ProjectSnapshot) -> ProjectTOML.Value? {
        guard let bytes = snapshot[key], let text = String(data: bytes, encoding: .utf8) else { return nil }
        return try? ProjectTOML(text, name: key).root
    }

    /// Keep the package graph Cargo will actually see. Unrelated members
    /// of a large monorepo may be absent from the development mirror.
    static func prune(_ source: String, staged: [String]) throws -> String {
        let document = try ProjectTOML(source, name: "workspace Cargo.toml")
        guard let workspace = document.root["workspace"], workspace.isTable else { return source }
        let excluded = Set((workspace["exclude"]?.strings ?? []).map(ProjectGlob.normalize))
        var changes = [SourceEdit]()
        for name in ["default-members", "members"] {
            guard let value = workspace[name], value.kind == .array else { continue }
            let patterns = value.items.compactMap(\.string).map(ProjectGlob.normalize)
            let keep = Set(staged).filter { !excluded.contains($0) && ProjectGlob.matchesAny($0, patterns: patterns) }
            let items = keep.sorted(by: ProjectWatch.less).map(ProjectTOML.quote)
            changes.append(.init(value.range, "[" + items.joined(separator: ", ") + "]"))
        }
        return try SourceEdit.apply(changes, to: document.bytes)
    }

    private func workspaceKey(in snapshot: ProjectSnapshot) -> String? {
        var path = crateKey
        while true {
            let key = path + "/Cargo.toml"
            if Self.cargo(key, in: snapshot)?["workspace"] != nil { return key }
            guard path != "external", let slash = path.lastIndex(of: "/") else { return nil }
            path = String(path[..<slash])
        }
    }

    func workspaceOverrides(in snapshot: ProjectSnapshot) throws -> ProjectSnapshot {
        let suffix = "/Cargo.toml"
        guard let key = workspaceKey(in: snapshot), let data = snapshot[key],
              let text = String(data: data, encoding: .utf8) else { return [:] }
        let prefix = String(key.dropLast(suffix.count)) + "/"
        let staged = snapshot.keys.compactMap { item -> String? in
            guard item != key, item.hasPrefix(prefix), item.hasSuffix(suffix),
                  Self.cargo(item, in: snapshot)?["package"] != nil else { return nil }
            let path = String(item.dropFirst(prefix.count).dropLast(suffix.count))
            return ProjectGlob.normalize(path)
        }
        return [key: Data(try Self.prune(text, staged: staged).utf8)]
    }

    /// Keys may come from an earlier index on disk. Validate the complete
    /// path, including every existing ancestor, before using that index
    /// for stale-file cleanup.
    func destination(_ key: String) throws -> URL {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !key.contains("\\"), !key.utf8.contains(0),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains(":") })
        else { throw CLIError("invalid mirror input path: \(key)") }
        var file = directory
        for part in parts {
            file.appendPathComponent(String(part))
            if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
               attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                throw CLIError("symlink in mirror input path: \(key)")
            }
        }
        return file
    }

    static func write(_ data: Data, to file: URL) throws {
        let directory = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch { throw CLIError("failed to stage \(file.path): \(error.localizedDescription)") }
    }

    func synchronize(_ snapshot: ProjectSnapshot) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let index = try destination(".inputs.json")
        let overrides = try workspaceOverrides(in: snapshot)
        let keys = snapshot.keys.sorted(by: ProjectWatch.less)
        if let listing = try? Data(contentsOf: index), let previous = try? JSONDecoder().decode([String].self, from: listing) {
            for key in previous where snapshot[key] == nil && key.hasPrefix("external/") {
                guard let file = try? destination(key),
                      let attrs = try? fm.attributesOfItem(atPath: file.path),
                      attrs[.type] as? FileAttributeType == .typeRegular else { continue }
                try fm.removeItem(at: file)
            }
        }
        for key in keys {
            guard key.hasPrefix("external/"), let expected = overrides[key] ?? snapshot[key] else {
                throw CLIError("unexpected input outside the development tree: \(key)")
            }
            let file = try destination(key)
            if (try? ProjectWatch.read(file)) != expected { try Self.write(expected, to: file) }
        }
        try Self.write(try JSONEncoder().encode(keys), to: index)
    }

    /// A lock generated in a pruned workspace describes only a subset
    /// of the real graph. It must remain local to the mirror.
    @discardableResult
    func syncGeneratedLockfile(_ layout: DevProjectLayout, workspace: URL, snapshot: ProjectSnapshot) throws -> Bool {
        let host = workspace.appendingPathComponent("Cargo.lock")
        guard !FileManager.default.fileExists(atPath: host.path),
              try workspaceOverrides(in: snapshot).isEmpty,
              let relative = DevProjectLayout.relative(workspace.path, to: layout.base) else { return false }
        let file = try destination(DevProjectLayout.external(relative) + "/Cargo.lock")
        guard ProjectEnvironment.isFile(file) else { return false }
        let data = try ProjectWatch.read(file)
        // Install a completed sibling with an exclusive rename so a Cargo
        // invocation racing the development command always wins.
        let tmp = workspace.appendingPathComponent(".Cargo.lock.\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try data.write(to: tmp, options: .withoutOverwriting)
        do { try FileManager.default.moveItem(at: tmp, to: host) }
        catch {
            if FileManager.default.fileExists(atPath: host.path) { return false }
            throw error
        }
        return true
    }
}
