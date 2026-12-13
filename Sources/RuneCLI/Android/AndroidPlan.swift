import Foundation

struct AndroidAPK {
    let label: String
    let abis: [AndroidABI]
    let output, unaligned, aligned: URL

    static func plan(package: String, abis: [AndroidABI], split: Bool, work: URL, out: URL) -> [Self] {
        guard !abis.isEmpty else { return [] }
        return (split ? abis.map { [$0] } : [abis]).map { group in
            let label = group.count == 1 ? group[0].rawValue : "universal"
            return Self(label: label, abis: group, output: out.appendingPathComponent("\(package)-\(label).apk"),
                        unaligned: work.appendingPathComponent("unaligned-\(label).apk"),
                        aligned: work.appendingPathComponent("aligned-\(label).apk"))
        }
    }

    static func choose(_ apks: [Self], device: AndroidABI?) throws -> Self {
        if apks.count == 1 { return apks[0] }
        guard let device else {
            throw CLIError("multiple split APKs were built and device ABI could not be determined, pass `--abi <abi>` or omit `--split-per-abi`")
        }
        guard let chosen = apks.first(where: { $0.abis.contains(device) }) else {
            throw CLIError("connected device ABI is `\(device.rawValue)`, which was not built (built: \(apks.map(\.label).joined(separator: ", ")))")
        }
        return chosen
    }
}

extension AndroidConfiguration {
    func cargoBuild(for tools: AndroidNDKTools) -> (arguments: [String], environment: [String: String]) {
        let abi = tools.abi
        var args = ["build", "--manifest-path", project.manifest.path, "--target", abi.rustTarget, "-p", package]
        if options.release { args.append("--release") }
        if options.noDefaultFeatures { args.append("--no-default-features") }
        if !options.features.isEmpty { args += ["--features", options.features.joined(separator: ",")] }
        if let path = options.targetDir { args += ["--target-dir", path] }
        return (args, ["CC_\(abi.ccSuffix)": tools.clang.path, "AR_\(abi.ccSuffix)": tools.ar.path,
                       "CARGO_TARGET_\(abi.cargoSuffix)_LINKER": tools.clang.path])
    }

    func activeResources() throws -> URL? {
        guard let resources else { return nil }
        guard resources.androidDirectory else {
            if explicitResources { throw CLIError("Android resources directory does not exist: \(resources.path)") }
            return nil
        }
        if explicitResources { return resources }
        return try AndroidFiles.collect(resources).isEmpty ? nil : resources
    }
}

enum AndroidFiles {
    /// Follow source symlinks once, including links to directories. An
    /// ancestor symlink must never cause unbounded recursion.
    static func collect(_ root: URL) throws -> [URL] {
        var seen = Set<String>(), files: [URL] = [], pending = [root]
        while let path = pending.popLast() {
            if ProjectEnvironment.isFile(path) {
                files.append(path)
            } else if path.androidDirectory, seen.insert(path.resolvingSymlinksInPath().path).inserted {
                do {
                    let children = try FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)
                    pending += children.sorted { $0.path > $1.path }
                } catch { throw CLIError("failed to read \(path.path): \(error.localizedDescription)") }
            }
        }
        return files
    }
}

struct AndroidSources {
    private(set) var kotlin = [URL]()
    private(set) var java = [URL]()

    init(host: URL, extra: [URL], swift: Bool) throws {
        guard host.androidDirectory else {
            throw CLIError("Rune \(swift ? "Java" : "Kotlin") host directory does not exist: \(host.path) (pass `--rune-kotlin-dir <dir>` to override)")
        }
        try add(host)
        if kotlin.isEmpty && (!swift || java.isEmpty) {
            throw CLIError("no \(swift ? "Java or Kotlin" : "`.kt`") files found in Rune host directory \(host.path)")
        }
        for source in extra {
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw CLIError("extra Android source path does not exist: \(source.path)")
            }
            try add(source)
        }
    }

    mutating func add(_ root: URL) throws {
        let files = try AndroidFiles.collect(root)
        kotlin = (kotlin + files.filter { $0.pathExtension == "kt" }).androidUnique().sorted { $0.path < $1.path }
        java = (java + files.filter { $0.pathExtension == "java" }).androidUnique().sorted { $0.path < $1.path }
    }
}

extension AndroidRunArgs {
    var deviceArguments: [String] { serial.map { ["-s", $0] } ?? [] }
    func install(_ apk: URL) -> [String] { deviceArguments + ["install", "-r", apk.path] }

    /// adb joins arguments for the device's shell, so even valid identifiers
    /// like an inner Java class containing '$' need quoting.
    func launch(package: String, activity: String) throws -> [String] {
        try AndroidManifest.validatePackage(package)
        try AndroidManifest.validateActivity(activity)
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var args = deviceArguments + ["shell", "am", "start", "-n", quote("\(package)/\(activity)")]
        if let socket = inspectSocket {
            guard !socket.isEmpty, !socket.hasPrefix("-") else {
                throw CLIError("invalid --inspect-socket value '\(socket)': must be a non-empty socket address")
            }
            guard socket.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || "_.:/-[]".utf8.contains($0) }) else {
                throw CLIError("invalid --inspect-socket value '\(socket)': contains disallowed characters for adb shell")
            }
            args += ["--es", "dev.rune.INSPECT_SOCKET", quote(socket)]
        }
        return args
    }
}
