import Foundation

struct AndroidConfiguration {
    let project: ProjectLocation
    let package: String
    let manifest: URL
    let resources: URL?
    let explicitResources: Bool
    let explicitABIs: Bool
    let activity: String?
    var options: AndroidBuildArgs

    init(_ args: AndroidBuildArgs, using system: ProjectEnvironment) throws {
        let project = try Self.locate(args, using: system)
        self.project = project
        var defaults = AndroidDefaults()
        var cargoName: String?
        if project.kind == .cargo {
            let doc = try ProjectTOML.read(project.manifest)
            cargoName = doc.root["package"]?["name"]?.string
            if let table = doc.root.at(["package", "metadata", "rune", "android"]) {
                try defaults.apply(table, file: project.manifest, using: system)
            }
        }
        for base in [project.directory, project.workspace] {
            let file = base.appendingPathComponent("rune.toml")
            guard ProjectEnvironment.isFile(file) else { continue }
            if let table = try ProjectTOML.read(file).root["android"] {
                try defaults.apply(table, file: file, using: system)
            }
            break
        }

        var merged = args
        activity = defaults.activity
        let config = defaults.options
        let swift = project.kind == .swift
        // The bundled Android example uses a dynamic product whose name is
        // independent of the enclosing SwiftPM package.
        let localExample = swift && ProjectEnvironment.isFile(
            project.directory.appendingPathComponent("Sources/Examples/RuneHelloAndroid/Activity.swift"))
        let name = args.package ?? config.package ?? cargoName ??
            (localExample ? "RuneHelloAndroid" : project.directory.lastPathComponent)
        try Self.validateStem(name, label: "package")
        package = name
        merged.package = name
        merged.manifestPath = project.manifest.path
        merged.features = (config.features + args.features).androidUnique()
        merged.noDefaultFeatures = args.noDefaultFeatures || config.noDefaultFeatures
        merged.release = args.release || config.release
        merged.splitPerABI = args.splitPerABI || config.splitPerABI
        explicitABIs = !args.abis.isEmpty || !config.abis.isEmpty
        if args.abis.isEmpty { merged.abis = config.abis.isEmpty ? [swift ? .arm64 : .x86_64] : config.abis }
        merged.minSDK = args.minSDK ?? config.minSDK
        merged.compileSDK = args.compileSDK ?? config.compileSDK
        merged.libName = args.libName ?? config.libName
        if let lib = merged.libName { try Self.validateStem(lib, label: "library name") }
        merged.requireSymbols = ([(swift ? "ANativeActivity_onCreate" : "JNI_OnLoad")] + args.requireSymbols).androidUnique()

        let root = project.directory
        let base = swift ? Self.swiftSourceRoot(root, name: name) : root
        manifest = (args.androidManifest ?? config.androidManifest).map { system.path($0) }
            ?? base.appendingPathComponent("AndroidManifest.xml")
        merged.androidManifest = manifest.path
        let res = args.res ?? config.res
        explicitResources = res != nil
        let defaultRes = base.appendingPathComponent("res", isDirectory: true)
        resources = res.map { system.path($0) } ?? (defaultRes.androidDirectory ? defaultRes : nil)
        merged.res = resources?.path
        merged.sources = (config.sources + args.sources.map { system.path($0).path }).androidUnique()
        merged.runeKotlinDir = (args.runeKotlinDir ?? config.runeKotlinDir).map { system.path($0).path }
        merged.sdk = args.sdk.map { system.path($0).path }
        merged.ndk = args.ndk.map { system.path($0).path }
        merged.targetDir = args.targetDir.map { system.path($0).path }
        merged.outDir = (args.outDir ?? config.outDir).map { system.path($0).path }

        func env(_ key: String) -> String? {
            guard let text = system.environment[key], !text.isEmpty else { return nil }
            return text
        }
        merged.swiftSDK = (args.swiftSDK ?? env("RUNE_SWIFT_SDK")).map { system.path($0).path }
        merged.keystore = (args.keystore ?? env("RUNE_ANDROID_KEYSTORE") ?? config.keystore)
            .map { system.path($0).path }
        merged.storePass = args.storePass ?? env("RUNE_ANDROID_STORE_PASS") ?? env("RUNE_ANDROID_KEYSTORE_PASS")
        merged.keyAlias = args.keyAlias ?? env("RUNE_ANDROID_KEY_ALIAS") ?? config.keyAlias
        merged.keyPass = args.keyPass ?? env("RUNE_ANDROID_KEY_PASS")
        options = merged
    }

    static func validateStem(_ name: String, label: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("-"),
              !name.contains("/"), !name.contains("\\"), !name.contains(":"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw CLIError("invalid Android \(label) '\(name)'")
        }
    }

    private static func swiftSourceRoot(_ root: URL, name: String) -> URL {
        var candidates = [root, root.appendingPathComponent("Sources/\(name)"),
                          root.appendingPathComponent("Sources/Examples/\(name)")]
        if name == "RuneHelloAndroid" { candidates.append(root.appendingPathComponent("examples/android")) }
        return candidates.first { ProjectEnvironment.isFile($0.appendingPathComponent("AndroidManifest.xml")) } ?? root
    }

    /// Resolve a virtual workspace without running a build or asking Cargo to
    /// resolve network dependencies just to choose the member.
    private static func locate(_ args: AndroidBuildArgs, using system: ProjectEnvironment) throws -> ProjectLocation {
        let location = try ProjectLocation(args.manifestPath, using: system)
        guard location.kind == .cargo else { return location }
        let input = try ProjectTOML.read(location.manifest)
        let current = input.root["package"]?["name"]?.string
        if let current, args.package == nil || args.package == current { return location }
        let root = location.workspace
        let doc = try ProjectTOML.read(location.workspaceManifest)
        guard doc.root["workspace"] != nil else { return location }
        var requested = args.package
        let file = root.appendingPathComponent("rune.toml")
        if requested == nil, ProjectEnvironment.isFile(file) {
            requested = try ProjectTOML.read(file).root["android"]?["package"]?.string
        }
        var members = [(String, URL)]()
        if let name = doc.root["package"]?["name"]?.string {
            members.append((name, location.workspaceManifest))
        }
        for member in try CargoWorkspace.fallbackMembers(root, manifest: doc) where member != location.workspaceManifest {
            if let name = try ProjectTOML.read(member).root["package"]?["name"]?.string {
                members.append((name, member))
            }
        }
        if let match = members.first(where: { $0.0 == requested || (requested == nil && members.count == 1) }) {
            return try ProjectLocation(match.1.path, using: system)
        }
        if current != nil { return location }
        let available = members.isEmpty ? "none" : members.map(\.0).sorted().joined(separator: ", ")
        let reason = requested.map { "package `\($0)` not found in workspace" }
            ?? "virtual workspace with no [package] table, pass `-p <package>`"
        throw CLIError("\(reason) at \(location.manifest.path) (available members: \(available))")
    }
}

extension Array where Element: Hashable {
    func androidUnique() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

extension URL {
    var androidDirectory: Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }
}

/// Apply each TOML layer separately so relative paths retain the directory
/// of their declaring file, and an explicit false can override true.
private struct AndroidDefaults {
    var options = AndroidBuildArgs()
    var activity: String?

    mutating func apply(_ table: ProjectTOML.Value, file: URL, using system: ProjectEnvironment) throws {
        guard table.isTable else { throw CLIError("\(file.path): expected an Android configuration table") }
        let base = file.deletingLastPathComponent()
        func field<T>(_ key: String, _ rule: String, _ transform: (ProjectTOML.Value) -> T?) throws -> T? {
            guard let item = table[key] else { return nil }
            guard let result = transform(item) else { throw CLIError("\(file.path): `\(key)` must be \(rule)") }
            return result
        }
        func string(_ key: String) throws -> String? { try field(key, "a string", { $0.string }) }
        func flag(_ key: String) throws -> Bool? { try field(key, "a boolean", { $0.bool }) }
        func list(_ key: String) throws -> [String]? { try field(key, "an array of strings", { $0.strings }) }
        func api(_ key: String) throws -> UInt32? {
            try field(key, "a positive integer") { item -> UInt32? in
                guard let number = item.integer, number > 0 else { return nil }
                return UInt32(exactly: number)
            }
        }
        func path(_ key: String) throws -> String? {
            try string(key).map { system.path($0, in: base).path }
        }

        if let value = try string("package") { options.package = value }
        if let value = try list("features") { options.features = value }
        if let value = try flag("no_default_features") { options.noDefaultFeatures = value }
        if let value = try flag("release") { options.release = value }
        if let value = try list("abis") {
            guard !value.isEmpty else { throw CLIError("\(file.path): `abis` must not be empty") }
            options.abis = try value.map(AndroidABI.parse).androidUnique()
        }
        if let value = try flag("split_per_abi") { options.splitPerABI = value }
        if let value = try path("manifest") { options.androidManifest = value }
        if let value = try path("res") { options.res = value }
        if let value = try list("sources") { options.sources = value.map { system.path($0, in: base).path } }
        if let value = try path("rune_kotlin_dir") { options.runeKotlinDir = value }
        if let value = try api("min_sdk") { options.minSDK = value }
        if let value = try api("compile_sdk") { options.compileSDK = value }
        if let value = try path("out_dir") { options.outDir = value }
        if let value = try string("lib_name") { options.libName = value }
        if let value = try string("activity") { activity = value }
        if let value = try path("keystore") { options.keystore = value }
        if let value = try string("key_alias") { options.keyAlias = value }
    }
}
