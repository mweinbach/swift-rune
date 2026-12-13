import Foundation

extension AndroidABI {
    var swiftArch: String {
        switch self {
        case .arm64: "aarch64"
        case .armv7: "armv7"
        case .x86_64: "x86_64"
        case .x86: "i686"
        }
    }

    func swiftTriple(_ minSDK: UInt32) -> String {
        "\(swiftArch)-unknown-linux-android\(minSDK)"
    }
}

/// Swift APKs use the same resource, dex and signing pipeline as Cargo
/// APKs, plus the matching SDK's transitive runtime and Rune's assets.
struct AndroidSwift {
    let sdk: URL
    let identifier: String
    let hostSources: URL
    private let targets: [String: Runtime]?

    private struct Runtime: Decodable {
        let swiftResourcesPath: String
    }

    private struct Description: Decodable {
        let targetTriples: [String: Runtime]
    }
    let resources: URL?

    init(_ config: AndroidConfiguration, target: URL, using system: ProjectEnvironment) throws {
        guard let path = config.options.swiftSDK else {
            throw CLIError("Swift SDK for Android not found, pass `--swift-sdk <path>` or set `RUNE_SWIFT_SDK` to the configured .artifactbundle")
        }
        let bundle = system.path(path)
        guard bundle.androidDirectory else { throw CLIError("Swift SDK directory does not exist: \(bundle.path)") }
        sdk = bundle
        let metadata = bundle.appendingPathComponent("info.json")
        if ProjectEnvironment.isFile(metadata) {
            let contents = try Data(contentsOf: metadata)
            guard let info = try JSONSerialization.jsonObject(with: contents) as? [String: Any],
                  let artifacts = info["artifacts"] as? [String: [String: Any]],
                  let selected = artifacts.keys.sorted().first(where: {
                      (artifacts[$0]?["type"] as? String)?.lowercased() == "swiftsdk" && $0.lowercased().contains("android")
                  }) else { throw CLIError("no Android Swift SDK artifact in \(metadata.path)") }
            identifier = selected
        } else {
            identifier = bundle.deletingPathExtension().lastPathComponent
        }

        let description = bundle.appendingPathComponent("swift-android/swift-sdk.json")
        if ProjectEnvironment.isFile(description) {
            targets = try JSONDecoder().decode(Description.self, from: Data(contentsOf: description)).targetTriples
        } else { targets = nil }

        let host = "android/src/main/java/dev/rune"
        let root = config.project.directory
        let extra = config.options.runeKotlinDir.map { system.path($0) }
        let checkout = "checkouts/swift-rune"
        var candidates = [root, target.appendingPathComponent(checkout),
                          root.appendingPathComponent(".build/\(checkout)")]
        if var base = extra {
            for _ in host.split(separator: "/") { base.deleteLastPathComponent() }
            candidates.insert(base, at: 0)
        }
        let rune = candidates.first { $0.appendingPathComponent(host).androidDirectory } ?? root
        hostSources = extra ?? rune.appendingPathComponent(host)
        let assets = rune.appendingPathComponent("Sources/Rune/Resources")
        resources = assets.androidDirectory ? assets : nil
    }

    func runtime(_ abi: AndroidABI, minSDK: UInt32) throws -> URL {
        let triple = abi.swiftTriple(minSDK)
        let path: String
        if let targets {
            guard let runtime = targets[triple] else {
                throw CLIError("Swift SDK \(identifier) does not support \(triple), check `--abi` and `--min-sdk`")
            }
            path = runtime.swiftResourcesPath
        } else {
            path = "swift-resources/usr/lib/swift-\(abi.swiftArch)"
        }
        let directory = sdk.appendingPathComponent("swift-android/\(path)/android")
        guard directory.androidDirectory else {
            throw CLIError("Swift SDK has no \(abi.rawValue) runtime at \(directory.path)")
        }
        return directory
    }

    func build(_ config: AndroidConfiguration, target: URL, abi: AndroidABI, minSDK: UInt32) -> [String] {
        var args = ["build", "--package-path", config.project.directory.path, "--build-system", "native",
                    "--scratch-path", target.path, "--swift-sdks-path", sdk.deletingLastPathComponent().path,
                    "--swift-sdk", identifier, "--triple", abi.swiftTriple(minSDK), "-Xlinker", "--no-undefined",
                    "--product", config.package]
        if config.options.release { args += ["-c", "release"] }
        let options = config.options
        if !options.features.isEmpty {
            let traits = (options.noDefaultFeatures ? [] : ["defaults"]) + options.features
            args += ["--traits", traits.androidUnique().joined(separator: ",")]
        } else if options.noDefaultFeatures { args.append("--disable-default-traits") }
        return args
    }

    func assets() throws -> [AndroidZIP.Entry] {
        guard let root = resources else { return [] }
        var entries = [AndroidZIP.Entry]()
        for name in ["GL", "Fonts"] {
            let directory = root.appendingPathComponent(name)
            for file in try AndroidFiles.collect(directory) {
                let relative = file.path.dropFirst(root.path.count + 1)
                entries.append(.init(name: "assets/\(relative)", data: try Data(contentsOf: file)))
            }
        }
        return entries
    }
}
