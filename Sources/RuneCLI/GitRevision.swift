import Foundation
import Rune

extension ProjectToolchain {
    var repository: String {
        switch self {
        case .swift: "https://github.com/mweinbach/swift-rune.git"
        case .cargo: "https://github.com/anomalyco/rune"
        }
    }

    var branch: String { self == .swift ? "main" : "dev" }

    /// The inspection protocol pins the exact Rust tree matched by this
    /// build of swift-rune, including these crate patches.
    var defaultPatches: [String] {
        self == .cargo ? ["wgpu-hal", "naga", "winit", "sctk-adwaita", "parley_engine"] : []
    }
}

struct GitRepository: Equatable, Hashable {
    let host: String
    let path: String

    init?(_ source: String) {
        let url = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let host: Substring
        let path: Substring
        if let separator = url.range(of: "://") {
            let scheme = url[..<separator.lowerBound]
            guard !scheme.isEmpty, scheme.lowercased() != "file",
                  scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
            else { return nil }
            let rest = url[separator.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            let authority = rest[..<slash]
            let hostPort = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
            host = hostPort.prefix { $0 != ":" }
            path = rest[rest.index(after: slash)...]
        } else {
            guard let colon = url.firstIndex(of: ":") else { return nil }
            let authority = url[..<colon]
            guard authority.utf8.count > 1, !authority.contains("/"), !authority.contains("\\") else { return nil }
            host = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
            path = url[url.index(after: colon)...]
        }
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.path = Self.clean(String(path))
        guard !self.host.isEmpty, !self.path.isEmpty else { return nil }
    }

    private static func clean(_ value: String) -> String {
        let slashes = CharacterSet(charactersIn: "/")
        var path = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: slashes).lowercased()
        if path.hasSuffix(".git") { path.removeLast(4) }
        return path.trimmingCharacters(in: slashes)
    }

    static func same(_ a: String, _ b: String) -> Bool {
        if let lhs = Self(a), let rhs = Self(b) { return lhs == rhs }
        return clean(a) == clean(b)
    }

    static func upstream(_ url: String, _ kind: ProjectToolchain) -> Bool {
        guard let candidate = GitRepository(url) else { return false }
        return candidate == GitRepository(kind.repository)
    }
}

enum GitRevision {
    struct Lookup: Equatable {
        var revision: String?
        var watchedPaths: [URL] = []
    }

    static func valid(_ sha: String) -> Bool {
        (7...40).contains(sha.utf8.count) && sha.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    static func remoteBranch(_ answer: String, branch: String) -> String? {
        for line in answer.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count >= 2, parts[1] == "refs/heads/\(branch)", valid(String(parts[0])) {
                return String(parts[0])
            }
        }
        return nil
    }

    static func cargoCheckout(_ directory: URL) -> String? {
        var current = directory
        for _ in 0..<4 {
            if ProjectEnvironment.isFile(current.appendingPathComponent(".cargo-ok")),
               current.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "checkouts",
               valid(current.lastPathComponent) {
                return current.lastPathComponent.lowercased()
            }
            current.deleteLastPathComponent()
        }
        return nil
    }

    static func head(_ directory: URL, using system: ProjectEnvironment) -> String? {
        system.git(["rev-parse", "HEAD"], in: directory).flatMap { valid($0) ? $0 : nil }
    }

    /// Select the common ancestor with a verified upstream remote. An
    /// unpushed checkout or a fork-only commit cannot leak into a pin.
    static func upstream(_ directory: URL, kind: ProjectToolchain, using system: ProjectEnvironment) -> Lookup {
        func git(_ args: String...) -> String? { system.git(args, in: directory) }
        var result = Lookup()
        func watch(_ name: String) {
            guard let raw = git("rev-parse", "--git-path", name) else { return }
            let file = system.path(raw, in: directory)
            if ProjectEnvironment.isFile(file), !result.watchedPaths.contains(file) { result.watchedPaths.append(file) }
        }
        watch("HEAD")
        if let symbolic = git("symbolic-ref", "-q", "HEAD") { watch(symbolic) }
        watch("config")
        watch("packed-refs")
        guard let names = git("remote") else { return result }
        let matching = names.split(whereSeparator: \.isNewline).map(String.init).filter {
            guard let url = git("remote", "get-url", $0) else { return false }
            return GitRepository.upstream(url, kind)
        }
        func priority(_ name: String) -> Int { name == "upstream" ? 0 : name == "origin" ? 1 : 2 }
        for name in matching.sorted(by: { priority($0) < priority($1) }) {
            for branch in [kind.branch, "HEAD"] {
                let ref = "refs/remotes/\(name)/\(branch)"
                watch(ref)
                guard let tip = git("rev-parse", "--verify", "--quiet", ref), valid(tip) else { continue }
                result.revision = git("merge-base", "HEAD", ref).flatMap { valid($0) ? $0 : nil } ?? tip
                return result
            }
        }
        return result
    }

    static func remote(_ url: String, branch: String, using system: ProjectEnvironment) -> String? {
        guard let refs = system.git(["-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=10",
                                     "ls-remote", "--heads", "--", url, branch]) else { return nil }
        return remoteBranch(refs, branch: branch)
    }

    static func resolve(_ explicit: String?, repository: String, kind: ProjectToolchain,
                        using system: ProjectEnvironment) -> String? {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if GitRepository.same(repository, kind.repository) {
            if let value = system.environment["RUNE_CLI_REV"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty { return value }
            if kind == .cargo { return RuneInspectionProtocol.runeRevision }
            let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            if ProjectEnvironment.isFile(source.appendingPathComponent("RuneCLI.swift")),
               let verified = upstream(source, kind: kind, using: system).revision { return verified }
        }
        return remote(repository, branch: kind.branch, using: system)
    }
}
