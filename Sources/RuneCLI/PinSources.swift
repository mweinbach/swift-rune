import Foundation

enum PinSources {
    struct Target {
        let revision: String
        let patches: [String]
        let peer: PeerRewrite?
    }

    static func normalizedRevision(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RunePin.fullSHA(trimmed) else {
            throw CLIError.usage("target rev '\(trimmed)' must be a full 40-character commit SHA")
        }
        return trimmed.lowercased()
    }

    static func target(_ options: SyncOptions, project: ProjectLocation, using system: ProjectEnvironment) throws -> Target {
        let kind = project.kind
        let local = try options.runeManifest.map { try project.resolveManifest($0, using: system) }
        let requested: String
        var peer: PeerRewrite?
        if let path = options.fromPeer {
            let file = try project.resolveManifest(path, using: system)
            requested = try peerRevision(file, kind: kind)
            if let commit = options.peerRev {
                let directory = file.deletingLastPathComponent()
                guard let origin = system.git(["remote", "get-url", "origin"], in: directory) else {
                    throw CLIError("could not read the peer repository's `origin` in \(directory.path); --peer-rev needs a git checkout")
                }
                if GitRepository.upstream(origin, kind) {
                    throw CLIError.usage("--peer-rev points at \(kind.repository) itself; the Rune pin already covers it")
                }
                peer = PeerRewrite(url: origin, revision: try normalizedRevision(commit))
            }
        } else if let revision = options.rev {
            requested = revision
        } else if let local {
            requested = try checkoutRevision(local.deletingLastPathComponent(), kind: kind, using: system)
        } else if let remote = GitRevision.remote(kind.repository, branch: kind.branch, using: system) {
            requested = remote
        } else {
            throw CLIError("could not resolve \(kind.repository) \(kind.branch) via git ls-remote; pass --rev or --rune-manifest")
        }

        let revision = try normalizedRevision(requested)
        let patches: [String]
        switch kind {
        case .swift: patches = []
        case .cargo:
            let text: String
            if let local { text = try localManifest(local, at: revision, using: system) }
            else { text = try fetchManifest(kind.repository, at: revision, using: system) }
            patches = try ProjectTOML(text, name: local?.path ?? "Rune manifest").requiredPatches
        }
        return Target(revision: revision, patches: Set(patches).sorted(), peer: peer)
    }

    static func peerRevision(_ manifest: URL, kind: ProjectToolchain) throws -> String {
        let values: [String]
        switch kind {
        case .swift:
            values = try SwiftProjectManifest(ProjectEnvironment.read(manifest)).dependencies
                .filter(\.upstream).compactMap(\.revision)
        case .cargo:
            values = try CargoPins.entries(ProjectTOML.read(manifest)).filter(\.upstream).compactMap(\.rev)
        }
        let revisions = Set(values.map { $0.lowercased() }).sorted()
        guard let revision = revisions.first else {
            throw CLIError("\(manifest.path) has no \(kind.repository) git dependency with a `rev`; pin the peer first")
        }
        guard revisions.count == 1 else {
            throw CLIError("\(manifest.path) pins more than one Rune rev (\(revisions.joined(separator: ", "))); make the peer agree first")
        }
        return revision
    }

    private static func checkoutRevision(_ directory: URL, kind: ProjectToolchain, using system: ProjectEnvironment) throws -> String {
        guard let head = GitRevision.head(directory, using: system) else {
            throw CLIError("could not read HEAD from \(directory.path); pass --rev")
        }
        if let upstream = GitRevision.upstream(directory, kind: kind, using: system).revision {
            if head.caseInsensitiveCompare(upstream) != .orderedSame {
                system.warn("rune pins sync: HEAD \(head.prefix(12)) of \(directory.path) is not on \(kind.repository) \(kind.branch); pinning its upstream base \(upstream.prefix(12)) (pass --rev to choose another)")
            }
            return upstream
        }
        system.warn("rune pins sync: \(directory.path) has no \(kind.repository) remote, so HEAD \(head.prefix(12)) may not be pushed; pinning it as is")
        return head
    }

    private static func localManifest(_ file: URL, at revision: String, using system: ProjectEnvironment) throws -> String {
        let directory = file.deletingLastPathComponent()
        guard let head = GitRevision.head(directory, using: system),
              head.caseInsensitiveCompare(revision) != .orderedSame else {
            return try ProjectEnvironment.read(file)
        }
        do { return try git(["show", "\(revision):./\(file.lastPathComponent)"], in: directory, using: system) }
        catch {
            throw CLIError("cannot read \(file.lastPathComponent) at \(revision) in \(directory.path): \(error.localizedDescription); run `git fetch` there or pass --rune-manifest for a checkout that has it")
        }
    }

    /// Fetch only the manifest from the selected commit. A server without
    /// partial-clone support can still supply a shallow revision.
    static func fetchManifest(_ location: String, at requested: String, using system: ProjectEnvironment) throws -> String {
        let revision = try normalizedRevision(requested)
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent("rune-pins-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: scratch) }
        @discardableResult func run(_ args: String...) throws -> String {
            try git(args, in: scratch, using: system)
        }
        try run("init", "-q")
        try run("remote", "add", "--", "origin", location)
        try run("config", "remote.origin.promisor", "true")
        try run("config", "remote.origin.partialclonefilter", "blob:none")
        do { try run("fetch", "--depth", "1", "--filter=blob:none", "--no-tags", "origin", revision) }
        catch {
            _ = try? run("config", "--unset", "remote.origin.promisor")
            try run("fetch", "--depth", "1", "--no-tags", "origin", revision)
        }
        let text = try run("show", "FETCH_HEAD:Cargo.toml")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError("fetched an empty Cargo.toml at \(revision) from \(location)")
        }
        return text
    }

    private static func git(_ args: [String], in directory: URL, using system: ProjectEnvironment) throws -> String {
        let result = try system.run("git", ["-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=10"] + args,
                                    in: directory, setting: ["GIT_TERMINAL_PROMPT": "0"])
        guard result.status == 0 else {
            let tail = result.failure.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
            throw CLIError("git \(args.first ?? "") failed: \(tail)")
        }
        return result.output
    }
}
