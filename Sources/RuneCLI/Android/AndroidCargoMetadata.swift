import Foundation

/// Resolve the APK's native target and matching Rune host, even when a
/// workspace depends on several versions of Rune.
struct AndroidCargoMetadata {
    let targetDirectory: URL
    let library: String
    let hostSources: URL?

    init(_ config: AndroidConfiguration, using system: ProjectEnvironment) throws {
        let resolveHost = config.options.runeKotlinDir == nil
        var args = ["metadata", "--format-version", "1", "--manifest-path", config.project.manifest.path]
        if !resolveHost { args.append("--no-deps") }
        let result = try system.run(system.cargo, args)
        guard result.status == 0 else {
            let lines = result.failure.split(whereSeparator: \.isNewline)
            let reason = lines.first { $0.hasPrefix("error") } ?? lines.last ?? "unknown cargo metadata failure"
            throw CLIError("cargo metadata failed: \(reason)")
        }
        try self.init(Data(result.output.utf8), package: config.package, resolveHost: resolveHost)
    }

    init(_ data: Data, package: String, resolveHost: Bool) throws {
        let metadata: Metadata
        do { metadata = try JSONDecoder().decode(Metadata.self, from: data) }
        catch { throw CLIError("cargo metadata returned invalid JSON: \(error)") }
        guard let directory = metadata.target_directory else {
            throw CLIError("cargo metadata output is missing `target_directory`")
        }
        targetDirectory = Self.file(directory)
        guard let packages = metadata.packages else { throw CLIError("cargo metadata output is missing `packages`") }
        guard let app = packages.first(where: { $0.name == package }) else {
            throw CLIError("package `\(package)` was not found in `cargo metadata`")
        }
        guard let targets = app.targets else { throw CLIError("package `\(package)` has no targets in cargo metadata") }
        guard let name = targets.first(where: { $0.kind?.contains("cdylib") == true && $0.name != nil })?.name else {
            throw CLIError("package `\(package)` does not define a `cdylib` target, add `[lib] crate-type = [\"cdylib\"]` to Cargo.toml")
        }
        library = name.replacingOccurrences(of: "-", with: "_")
        hostSources = resolveHost ? Self.sources(in: packages, startingAt: app.id, graph: metadata.resolve) : nil
    }

    private static func file(_ path: String) -> URL {
        #if os(Windows)
        let prefix = "\\\\?\\"
        if path.hasPrefix(prefix + "UNC\\") { return URL(fileURLWithPath: "\\\\" + path.dropFirst(8)) }
        if path.hasPrefix(prefix) { return URL(fileURLWithPath: String(path.dropFirst(4))) }
        #endif
        return URL(fileURLWithPath: path)
    }

    private static func sources(in packages: [Package], startingAt appID: String?, graph: Graph?) -> URL? {
        func directory(_ package: Package) -> URL? {
            guard package.name == "rune", let manifest = package.manifest_path else { return nil }
            return file(manifest).deletingLastPathComponent().appendingPathComponent("android/src/main/java/dev/rune")
        }
        if let appID, let nodes = graph?.nodes {
            var sources = [String: URL](), edges = [String: [String]]()
            for item in packages {
                if let id = item.id, let path = directory(item) { sources[id] = path }
            }
            for node in nodes {
                if let id = node.id { edges[id] = node.dependencies }
            }
            var queue = [appID], visited: Set = [appID], index = 0
            while index < queue.count {
                let id = queue[index]
                if let path = sources[id] { return path }
                for next in edges[id] ?? [] where visited.insert(next).inserted { queue.append(next) }
                index += 1
            }
        }
        return packages.lazy.compactMap(directory).first
    }

    private struct Metadata: Decodable {
        let target_directory: String?
        let packages: [Package]?
        let resolve: Graph?
    }

    private struct Package: Decodable {
        let id, name, manifest_path: String?
        let targets: [Target]?

        struct Target: Decodable {
            let kind: [String]?
            let name: String?
        }
    }

    private struct Graph: Decodable {
        let nodes: [Node]?

        struct Node: Decodable {
            let id: String?
            let dependencies: [String]?
        }
    }
}
