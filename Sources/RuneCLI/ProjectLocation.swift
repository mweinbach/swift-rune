import Foundation

/// Canonical paths for a package and its enclosing workspace. Manifest
/// overrides can also name a workspace directory in `rune pins sync`.
struct ProjectLocation: Equatable {
    let kind: ProjectToolchain
    let manifest: URL
    var directory: URL { manifest.deletingLastPathComponent() }
    let workspace: URL
    var workspaceManifest: URL { workspace.appendingPathComponent(kind.manifestName) }
    var lockfile: URL { workspace.appendingPathComponent(kind.lockName) }
    var pinFile: URL { workspace.appendingPathComponent(RunePin.filename) }

    init(_ explicit: String?, using system: ProjectEnvironment) throws {
        let (kind, manifest) = try Self.find(explicit, using: system)
        self.kind = kind
        self.manifest = manifest
        let current = manifest.deletingLastPathComponent()
        workspace = kind == .cargo ? try Self.cargoWorkspace(manifest, using: system) : current
    }

    static func find(_ explicit: String?, using system: ProjectEnvironment) throws -> (ProjectToolchain, URL) {
        func inside(_ directory: URL) -> (ProjectToolchain, URL)? {
            for kind in [ProjectToolchain.swift, .cargo] {
                let file = directory.appendingPathComponent(kind.manifestName)
                if ProjectEnvironment.isFile(file) { return (kind, file.resolvingSymlinksInPath()) }
            }
            return nil
        }
        if let explicit {
            let path = system.path(explicit)
            if ProjectEnvironment.isFile(path) {
                return (path.pathExtension == "swift" ? .swift : .cargo, path.resolvingSymlinksInPath())
            }
            if let result = inside(path) { return result }
            throw CLIError("manifest not found: \(path.path)")
        }
        var current = system.directory
        while true {
            if let result = inside(current) { return result }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        throw CLIError("could not find Package.swift or Cargo.toml in \(system.directory.path) or any parent directory (pass --manifest-path)")
    }

    private static func cargoWorkspace(_ manifest: URL, using system: ProjectEnvironment) throws -> URL {
        let package = try ProjectTOML.read(manifest)
        let start = manifest.deletingLastPathComponent()
        if let path = package.root["package"]?["workspace"]?.string {
            return system.path(path, in: start).resolvingSymlinksInPath()
        }
        if package.root["workspace"] != nil { return start }
        var current = start
        while true {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
            if let outer = try? ProjectTOML.read(current.appendingPathComponent("Cargo.toml")),
               outer.root["workspace"] != nil { return current }
        }
        return start
    }

    func resolveManifest(_ other: String, using system: ProjectEnvironment) throws -> URL {
        let path = system.path(other)
        let file = ProjectEnvironment.isFile(path) ? path : path.appendingPathComponent(kind.manifestName)
        guard ProjectEnvironment.isFile(file) else { throw CLIError("manifest not found: \(file.path)") }
        return file.resolvingSymlinksInPath()
    }
}

struct RunePin: Equatable {
    static let filename = ".rune-pin.json"
    let kind: ProjectToolchain
    let revision: String
    let requiredPatches: [String]

    init(_ revision: String, patches: [String], kind: ProjectToolchain = .cargo) {
        self.kind = kind
        self.revision = revision
        requiredPatches = Set(patches).sorted()
    }

    static func fullSHA(_ value: String) -> Bool { value.utf8.count == 40 && GitRevision.valid(value) }

    static func matches(_ revision: String, commit: String) -> Bool {
        revision.caseInsensitiveCompare(commit) == .orderedSame ||
            (revision.utf8.count >= 7 && commit.lowercased().hasPrefix(revision.lowercased()))
    }

    func render() throws -> String {
        let patches = try CLIJSON.encode(requiredPatches).replacingOccurrences(of: "\n", with: "\n  ")
        return """
        {
          "repo": \(try CLIJSON.encode(kind.repository)),
          "rev": \(try CLIJSON.encode(revision)),
          "required_patches": \(patches)
        }

        """
    }

    static func parse(_ text: String, kind: ProjectToolchain = .cargo) throws -> Self {
        let parsed: Any
        do { parsed = try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) }
        catch { throw CLIError("invalid \(filename): \(error.localizedDescription)") }
        guard let object = parsed as? [String: Any] else { throw CLIError("\(filename) must be a JSON object") }
        guard let repo = object["repo"] as? String else { throw CLIError("\(filename) is missing \"repo\"") }
        guard GitRepository.upstream(repo, kind) else {
            throw CLIError("\(filename) \"repo\" is \(repo); expected \(kind.repository)")
        }
        guard let rev = object["rev"] as? String else { throw CLIError("\(filename) is missing \"rev\"") }
        guard fullSHA(rev) else { throw CLIError("\(filename) \"rev\" is not a full 40-character commit: \(rev)") }
        guard let patches = object["required_patches"] as? [Any] else {
            throw CLIError("\(filename) is missing \"required_patches\"")
        }
        guard let names = patches as? [String] else { throw CLIError("\(filename) \"required_patches\" must be strings") }
        return Self(rev, patches: names, kind: kind)
    }

    static func read(_ file: URL, kind: ProjectToolchain) throws -> Self? {
        guard ProjectEnvironment.isFile(file) else { return nil }
        do { return try parse(ProjectEnvironment.read(file), kind: kind) }
        catch { throw CLIError("\(file.path): \(error.localizedDescription)") }
    }

    func issues(for revisions: Set<String>) -> [String] {
        revisions.sorted().compactMap { value in
            if Self.matches(value, commit: revision) { return nil }
            return "Rune rev \(value) does not match \(Self.filename)'s \(revision.lowercased()); run `rune pins sync`"
        }
    }
}
