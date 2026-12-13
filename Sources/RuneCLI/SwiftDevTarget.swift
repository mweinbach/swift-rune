import Foundation

/// SwiftPM product names and Swift module names need not match. A
/// development launch addresses the executable product, while the plugin
/// compiler uses the selected executable target's own import settings.
struct SwiftDevTarget: Equatable {
    let product: String
    let name: String
    let directory: URL

    init(_ config: DevConfiguration) throws {
        let manifest = try SwiftProjectManifest(ProjectEnvironment.read(config.project.manifest))
        let requested = config.bin ?? config.package
        if config.bin == nil && !manifest.binaries.contains(requested) && manifest.binaries.count == 1 {
            product = manifest.binaries[0]
        } else if config.bin == nil && manifest.binaries.isEmpty && manifest.targets.count == 1 {
            product = manifest.targets.first?["name"] ?? requested
        } else {
            product = requested
        }
        let executable = product
        let call = manifest.calls.first { $0.name == "executable" && $0["name"] == executable }
        let target: String?
        if let value = call?.arguments.first(where: { $0.label == "targets" })?.valueRange,
           let first = value.compactMap({ SwiftProjectManifest.literal(manifest.source[$0]) }).first {
            target = first
        } else { target = nil }
        let declaration = manifest.targets.first { $0["name"] == (target ?? executable) }
            ?? (manifest.targets.count == 1 ? manifest.targets[0] : nil)
        name = declaration?["name"] ?? target ?? executable
        let folder = declaration?["path"] ?? "Sources/" + name
        directory = config.project.directory.appendingPathComponent(folder, isDirectory: true).standardizedFileURL
    }

    /// Only the target that created this hot host can be replaced. Edits
    /// to other targets, the application's entry point or build plugins
    /// take the full rebuild path.
    func sourceKeys(layout: DevProjectLayout, snapshot: ProjectSnapshot) -> [String] {
        guard let relative = DevProjectLayout.relative(directory.path, to: layout.base) else { return [] }
        let prefix = DevProjectLayout.external(relative) + "/"
        return snapshot.keys.filter { key in
            guard key.hasPrefix(prefix), key.hasSuffix(".swift"), !key.hasSuffix("/main.swift"),
                  let bytes = snapshot[key], let text = String(data: bytes, encoding: .utf8),
                  let source = try? ProjectSource(text, language: .swift) else { return false }
            return !source.tokens.indices.contains { source[$0] == "@" && source[$0 + 1] == "main" }
        }.sorted(by: ProjectWatch.less)
    }
}

extension DevConfiguration {
    func swiftBuildOptions(using system: ProjectEnvironment) -> [String] {
        var args = ["--package-path", project.directory.path, "--jobs", String(jobs)]
        if targetDir != nil { args += ["--scratch-path", target(using: system).path] }
        if !features.isEmpty { args += ["--traits", features.joined(separator: ",")] }
        return args
    }

    func swiftRunArgs(_ executable: SwiftDevTarget, using system: ProjectEnvironment) -> [String] {
        ["run"] + swiftBuildOptions(using: system) + [executable.product] + appArgs
    }
}

/// Read only the executable module's imports, target triple and build
/// conditions. Reusing output filenames, frontend entry flags or object
/// mappings could overwrite the running application's build products.
struct SwiftDevImports: Decodable {
    struct Command: Decodable {
        let moduleName: String
        let importPath: String?
        let otherArguments: [String]
        let sources: [String]?
    }
    let swiftCommands: [String: Command]

    func arguments(for name: String) -> [String] {
        guard let command = swiftCommands.values.first(where: { $0.moduleName == name }) else { return [] }
        let args = command.otherArguments
        var result = command.importPath.map { ["-I", $0] } ?? []
        let pairs: Set<String> = [
            "-target", "-sdk", "-Xcc", "-I", "-F", "-Fsystem", "-L", "-D", "-package-name",
            "-enable-upcoming-feature", "-enable-experimental-feature", "-module-cache-path",
            "-default-isolation", "-plugin-path", "-external-plugin-path",
        ]
        var index = 0
        while index < args.count {
            let flag = args[index]
            if pairs.contains(flag), index + 1 < args.count {
                result += [flag, args[index + 1]]
                index += 2
            } else if ["-Xfrontend", "-Xlinker", "-Xllvm", "-Xswiftc"].contains(flag) {
                index += 2
            } else {
                if flag == "-enable-testing" || flag.hasPrefix("-D") || flag.hasPrefix("-I") ||
                    flag.hasPrefix("-L") || flag.hasPrefix("-F") {
                    result.append(flag)
                }
                index += 1
            }
        }
        return result
    }
}
