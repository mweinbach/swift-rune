import Foundation

struct DevSettings: Equatable {
    var patch: [String]?
    var features: [String]?
    var bin: String?
    var package: String?
    var port: UInt16?
    var mode: DevMode?
    var interactive: Bool?

    init() {}

    /// File settings override only the keys explicitly present. An empty
    /// array intentionally clears inherited feature or watch patterns.
    mutating func merge(_ table: ProjectTOML.Value?, file: URL) throws {
        guard let table, table.isTable else { return }
        func error(_ key: String, _ type: String) -> CLIError {
            CLIError("\(file.path): `\(key)` must be \(type)")
        }
        func strings(_ key: String) throws -> [String]? {
            guard let value = table[key] else { return nil }
            guard value.kind == .array else { throw error(key, "an array of strings") }
            guard let values = value.strings else {
                throw CLIError("\(file.path): every entry in `\(key)` must be a string")
            }
            return values
        }
        func string(_ key: String) throws -> String? {
            guard let value = table[key] else { return nil }
            guard let text = value.string else { throw error(key, "a string") }
            return text
        }
        patch = try strings("patch") ?? patch
        features = try strings("features") ?? features
        bin = try string("bin") ?? bin
        package = try string("package") ?? package
        if let value = table["port"] {
            guard let n = value.integer else { throw error("port", "an integer") }
            guard let result = UInt16(exactly: n), result > 0 else { throw error("port", "between 1 and 65535") }
            port = result
        }
        if let text = try string("mode") { mode = try DevMode.parse(text) }
        if let value = table["interactive"] {
            guard let flag = value.bool else { throw error("interactive", "a boolean") }
            interactive = flag
        }
    }
}

struct DevMetadata: Equatable {
    let project: ProjectLocation
    let packageName: String
    let packageVersion: String?
    let hasHotFeature: Bool
    let hasHotProfile: Bool
    let settings: DevSettings
    var packageSpec: String {
        guard let version = packageVersion, !version.isEmpty else { return packageName }
        return packageName + "@" + version
    }

    init(_ project: ProjectLocation) throws {
        self.project = project
        let file = project.manifest
        switch project.kind {
        case .cargo:
            let cargo = try ProjectTOML.read(file)
            guard let package = cargo.root["package"], package.isTable else {
                throw CLIError("\(file.path) has no [package] table (pass --manifest-path to an app crate's Cargo.toml)")
            }
            guard let name = package["name"]?.string else { throw CLIError("\(file.path) is missing [package].name") }
            packageName = name
            let root = project.workspaceManifest
            let workspace = root.path == file.path ? cargo : (try? ProjectTOML.read(root)) ?? cargo
            if package["version"]?["workspace"]?.bool == true {
                packageVersion = workspace.root.at(["workspace", "package", "version"])?.string
            } else { packageVersion = package["version"]?.string }
            hasHotFeature = cargo.root["features"]?["hot"] != nil
            hasHotProfile = workspace.root["profile"]?["rune-hot"] != nil
            var values = DevSettings()
            try values.merge(package.at(["metadata", "rune", "dev"]), file: file)
            settings = values
        case .swift:
            let manifest = try SwiftProjectManifest(ProjectEnvironment.read(file))
            guard let name = manifest.packageName else {
                throw CLIError("\(file.path) has no literal Package name")
            }
            packageName = name
            packageVersion = nil
            hasHotFeature = manifest.calls.contains { $0.name == "product" && $0["name"] == "RuneDynamicRuntime" }
            hasHotProfile = hasHotFeature
            settings = DevSettings()
        }
    }

    /// A package-level file takes precedence over a workspace-level file
    /// even when it intentionally contains no [dev] section.
    func configuration() throws -> (URL?, DevSettings) {
        var merged = settings
        var directories = [project.directory]
        if project.workspace.path != project.directory.path { directories.append(project.workspace) }
        for directory in directories {
            let file = directory.appendingPathComponent("rune.toml")
            guard ProjectEnvironment.isFile(file) else { continue }
            let document = try ProjectTOML.read(file)
            try merged.merge(document.root["dev"], file: file)
            return (file, merged)
        }
        return (nil, merged)
    }
}

struct DevConfiguration: Equatable {
    static let defaultPort: UInt16 = 18745
    let meta: DevMetadata
    let configSource: URL?
    let package: String
    let bin: String?
    let features: [String]
    let patch: [String]
    let port: UInt16
    let mode: DevMode
    let interactive: Bool?
    let jobs: Int
    let targetDir: String?
    let appArgs: [String]
    var project: ProjectLocation { meta.project }

    static func defaultGlobs(_ kind: ProjectToolchain) -> [String] {
        switch kind {
        case .cargo: ["src/view.rs", "src/ui/**/*.rs", "src/main.rs"]
        case .swift: ["Sources/**/View.swift", "Sources/**/UI/**/*.swift"]
        }
    }

    static func defaultJobs(_ environment: [String: String]) -> Int {
        for key in ["RUNE_DEV_JOBS", "CARGO_BUILD_JOBS"] {
            if let text = environment[key], let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
               value > 0 { return value }
        }
        return 2
    }

    init(_ options: DevOptions, using system: ProjectEnvironment) throws {
        let location = try ProjectLocation(options.manifestPath, using: system)
        let metadata = try DevMetadata(location)
        let (source, values) = try metadata.configuration()
        meta = metadata
        configSource = source
        package = options.package ?? values.package ?? metadata.packageName
        bin = options.bin ?? values.bin
        var merged = values.features ?? []
        for feature in options.features where !merged.contains(feature) { merged.append(feature) }
        features = merged
        patch = options.patch.isEmpty ? values.patch ?? Self.defaultGlobs(location.kind) : options.patch
        port = options.port ?? values.port ?? Self.defaultPort
        mode = options.mode ?? values.mode ?? .auto
        interactive = options.interactive ?? values.interactive
        jobs = options.jobs ?? Self.defaultJobs(system.environment)
        targetDir = options.targetDir ?? system.environment["RUNE_DEV_TARGET_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        appArgs = options.appArgs
    }
}
