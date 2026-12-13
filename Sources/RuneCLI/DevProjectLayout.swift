import Foundation
import RuneRef

/// Keep each local path dependency at the same relative path in the hot
/// build tree. Workspace manifests and lockfiles are independent sources
/// even when the application is several directories below the root.
struct DevProjectLayout: Equatable {
    let base: URL
    let crateKey: String
    let packageDirs: [String]
    let topFiles: [String]
    let kind: ProjectToolchain

    static let workspaceFiles = [
        "Cargo.toml", "Cargo.lock", "rune.toml", "rust-toolchain", "rust-toolchain.toml",
        ".cargo/config.toml", ".cargo/config",
    ]

    static func discover(_ project: ProjectLocation, using system: ProjectEnvironment) throws -> Self {
        let kind = project.kind
        var packages = Set<String>(), roots = Set<String>()
        var pending = [project.directory]
        while let next = pending.popLast() {
            let directory = next.standardizedFileURL.resolvingSymlinksInPath()
            guard packages.insert(directory.path).inserted else { continue }
            let file = directory.appendingPathComponent(kind.manifestName)
            guard ProjectEnvironment.isFile(file) else {
                throw CLIError("path dependency \(directory.path) has no \(kind.manifestName)")
            }
            switch kind {
            case .swift:
                let manifest = try SwiftProjectManifest(ProjectEnvironment.read(file))
                for dependency in manifest.dependencies {
                    if let path = dependency.path { pending.append(system.path(path, in: directory)) }
                }
                roots.insert(directory.path)
            case .cargo:
                let member = try ProjectLocation(file.path, using: system)
                pending += dependencies(try ProjectTOML.read(file), directory: directory, using: system)
                if roots.insert(member.workspace.path).inserted,
                   let workspace = try? ProjectTOML.read(member.workspaceManifest) {
                    pending += dependencies(workspace, directory: member.workspace, using: system)
                }
            }
        }

        let all = packages.union(roots)
        var common = project.directory
        while !all.allSatisfy({ relative($0, to: common) != nil }) {
            let parent = common.deletingLastPathComponent()
            guard parent.path != common.path else {
                throw CLIError("could not compute a common ancestor directory for the app and its local path dependencies (they may live on different Windows drives)")
            }
            common = parent
        }
        let dirs = packages.compactMap { relative($0, to: common) }.sorted(by: ProjectWatch.less)
        let files = kind == .cargo ? Self.workspaceFiles : ["Package.swift", "Package.resolved", "rune.toml"]
        var top = Set<String>()
        for root in roots {
            for name in files {
                let file = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name)
                if ProjectEnvironment.isFile(file), let key = relative(file.path, to: common) { top.insert(key) }
            }
        }
        let key = external(relative(project.directory.path, to: common) ?? "")
        return Self(base: common, crateKey: key, packageDirs: dirs, topFiles: top.sorted(by: ProjectWatch.less), kind: kind)
    }

    static func dependencies(_ document: ProjectTOML, directory: URL, using system: ProjectEnvironment) -> [URL] {
        var result = [URL]()
        func visit(_ table: ProjectTOML.Value, inside: Bool) {
            if inside, let path = table["path"]?.string {
                result.append(system.path(path, in: directory))
            }
            for key in table.keys {
                if let child = table[key], child.isTable {
                    visit(child, inside: inside || key.hasSuffix("dependencies") || key == "patch" || key == "replace")
                }
            }
        }
        visit(document.root, inside: false)
        return result
    }

    static func relative(_ fullPath: String, to root: URL) -> String? {
        let path = fullPath.replacingOccurrences(of: "\\", with: "/")
        let base = root.path.replacingOccurrences(of: "\\", with: "/")
        if path == base { return "" }
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    static func external(_ path: String) -> String { path.isEmpty ? "external" : "external/" + path }

    var packageRoots: [URL] {
        packageDirs.map { $0.isEmpty ? base : base.appendingPathComponent($0, isDirectory: true) }
    }

    func sourceEntries(skipping: Set<String> = []) -> [String: URL] {
        var result = [String: URL]()
        for name in topFiles {
            let file = base.appendingPathComponent(name)
            if ProjectEnvironment.isFile(file) { result[Self.external(name)] = file }
        }
        for (dir, root) in zip(packageDirs, packageRoots) {
            let prefix = Self.external(dir) + "/"
            for name in ProjectWatch.walk(root, skipping: skipping) {
                result[prefix + name] = root.appendingPathComponent(name)
            }
        }
        return result
    }

    /// Re-resolve optional files created after the initial walk, including
    /// the lockfile generated by a previously unpinned project.
    var watchRoots: [URL] {
        var roots = packageRoots
        for top in topFiles {
            let file = base.appendingPathComponent(top)
            if !roots.contains(where: { Self.relative(file.path, to: $0) != nil }) { roots.append(file) }
        }
        return roots
    }

    static func cacheRoot(using system: ProjectEnvironment) -> URL {
        let env = system.environment
        if let xdg = env["XDG_CACHE_HOME"], !xdg.isEmpty { return system.path(xdg).appendingPathComponent("rune-dev") }
        #if os(Windows)
        if let local = env["LOCALAPPDATA"], !local.isEmpty { return system.path(local).appendingPathComponent("rune-dev") }
        #endif
        if let home = env["HOME"] ?? env["USERPROFILE"], !home.isEmpty {
            return system.path(home).appendingPathComponent(".cache/rune-dev")
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("rune-dev")
    }

    static func mirrorDirectory(for manifest: URL, using system: ProjectEnvironment) -> URL {
        let short = Blake3.hashHex(Array(manifest.path.utf8)).prefix(12)
        return cacheRoot(using: system).appendingPathComponent("mirror-\(short)", isDirectory: true)
    }
}

extension DevConfiguration {
    var defaultTarget: URL { project.workspace.appendingPathComponent(project.kind.buildDirectory, isDirectory: true) }
    func target(using system: ProjectEnvironment) -> URL { targetDir.map { system.path($0, in: project.directory) } ?? defaultTarget }
}
