import Foundation

enum CargoWorkspace {
    /// Cargo discovers implicit members reached through local path
    /// dependencies. Use its offline metadata before expanding explicit globs.
    static func members(_ project: ProjectLocation, manifest: ProjectTOML,
                        using system: ProjectEnvironment) throws -> [URL] {
        do {
            let result = try system.run(system.cargo,
                ["metadata", "--no-deps", "--offline", "--format-version", "1",
                 "--manifest-path", project.workspaceManifest.path], in: project.workspace)
            guard result.status == 0 else {
                let lines = result.diagnostic.split(whereSeparator: \.isNewline)
                let reason = lines.first { $0.hasPrefix("error") } ?? lines.last ?? "no output"
                throw CLIError("cargo metadata failed (\(reason))")
            }
            return try metadataMembers(result.output, base: project.workspace)
        } catch {
            system.warn("rune pins sync: note: \(error.localizedDescription); reading members from [workspace] instead")
            return try fallbackMembers(project.workspace, manifest: manifest)
        }
    }

    static func metadataMembers(_ text: String, base: URL) throws -> [URL] {
        let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        guard let members = value?["workspace_members"] as? [Any] else {
            throw CLIError("cargo metadata printed no workspace_members")
        }
        guard let packages = value?["packages"] as? [[String: Any]] else {
            throw CLIError("cargo metadata printed no packages")
        }
        let ids = Set(members.compactMap { $0 as? String })
        return packages.compactMap { item in
            guard let id = item["id"] as? String, ids.contains(id),
                  let path = item["manifest_path"] as? String else { return nil }
            return URL(fileURLWithPath: path, relativeTo: base).absoluteURL.standardizedFileURL
        }
    }

    static func fallbackMembers(_ root: URL, manifest: ProjectTOML) throws -> [URL] {
        guard let workspace = manifest.root["workspace"], workspace.isTable else { return [] }
        func list(_ key: String) throws -> [String] {
            guard let field = workspace[key] else { return [] }
            guard let values = field.strings else { throw CLIError("workspace.\(key) must be an array of strings") }
            return values
        }
        let members = try list("members")
        let excluded = try list("exclude").map(ProjectGlob.normalize)
        let normalized = members.map(ProjectGlob.normalize)
        var result = [URL](), seen = Set<String>()
        for pattern in members {
            for directory in try expand(root, pattern: pattern) {
                let prefix = root.path + (root.path.hasSuffix("/") ? "" : "/")
                let path = directory.path
                let relative = ProjectGlob.normalize(path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path)
                func under(_ pattern: String) -> Bool {
                    !pattern.isEmpty && (relative == pattern || relative.hasPrefix(pattern + "/"))
                }
                if excluded.contains(where: under) && !normalized.contains(where: under) { continue }
                let file = directory.appendingPathComponent("Cargo.toml")
                if ProjectEnvironment.isFile(file), seen.insert(file.path).inserted { result.append(file) }
            }
        }
        return result
    }

    static func expand(_ root: URL, pattern: String) throws -> [URL] {
        let manager = FileManager.default
        func children(_ directory: URL) throws -> [URL] {
            let contents = try manager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
            return try contents.filter { file in
                if ["target", ".git", "node_modules"].contains(file.lastPathComponent) { return false }
                let props = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return props.isDirectory == true && props.isSymbolicLink != true
            }
        }
        var dirs = [root]
        for part in pattern.split(whereSeparator: { $0 == "/" || $0 == "\\" }) where part != "." {
            let pattern = String(part)
            var next = Set<URL>()
            if part == "**" {
                while let directory = dirs.popLast() {
                    guard next.insert(directory).inserted else { continue }
                    dirs += try children(directory)
                }
            } else if ProjectGlob.wildcard(pattern) {
                for directory in dirs {
                    for child in try children(directory) where ProjectGlob.segment(child.lastPathComponent, pattern: pattern) {
                        next.insert(child)
                    }
                }
            } else {
                for directory in dirs {
                    let candidate = directory.appendingPathComponent(pattern, isDirectory: true).standardizedFileURL
                    var isDir = ObjCBool(false)
                    if manager.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                        next.insert(candidate)
                    }
                }
            }
            dirs = Array(next)
        }
        return dirs.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    }
}
