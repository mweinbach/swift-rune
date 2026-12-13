import Foundation

extension AndroidCommand {
    func run(using environment: ProjectEnvironment = ProjectEnvironment()) throws -> String {
        var config = try AndroidConfiguration(build, using: environment)
        let system = environment.androidBuildEnvironment
        let tools = try AndroidToolchain(config.options, host: .current(), using: system)
        var device: AndroidABI?
        if let launch, !config.options.dryRun {
            let adb = try tools.requireADB()
            if !config.explicitABIs || config.options.splitPerABI {
                device = try launch.detectABI(adb, using: system)
                if !config.explicitABIs, let device { config.options.abis = [device] }
            }
        }
        let pipeline = try AndroidPipeline(config, launch: launch, tools: tools, using: system)
        if config.options.dryRun { return pipeline.plan(launch) }
        try pipeline.build()
        guard let launch else { return "" }
        let selected = try AndroidAPK.choose(pipeline.apks, device: device)
        let adb = try tools.requireADB()
        system.write("Installing \(selected.output.path)...")
        try system.androidTool(adb, launch.install(selected.output), label: "adb install")
        guard !launch.noLaunch else { return "" }
        let app = pipeline.manifest.package, activity = pipeline.activity
        system.write("Launching \(app)/\(activity)...")
        try system.androidTool(adb, launch.launch(package: app, activity: activity), label: "adb shell am start")
        return "Launched \(app)/\(activity) (view logs: adb logcat -s Rune)"
    }
}

extension AndroidRunArgs {
    func detectABI(_ adb: URL, using system: ProjectEnvironment) throws -> AndroidABI? {
        let result = try system.run(adb.path, deviceArguments + ["shell", "getprop", "ro.product.cpu.abi"])
        guard result.status == 0 else {
            if result.failure.contains("more than one device") {
                throw CLIError("adb detected multiple devices/emulators, pass `--serial <id>` (see `adb devices`)")
            }
            if result.failure.contains("no devices") || result.failure.contains("device offline") {
                throw CLIError("no online Android device or emulator found by `adb`, start an emulator or connect a device")
            }
            return nil
        }
        return AndroidABI(rawValue: result.text)
    }
}

struct AndroidPipeline {
    let config: AndroidConfiguration
    let system: ProjectEnvironment
    let tools: AndroidToolchain
    let manifest: AndroidManifest
    let minSDK: UInt32
    let activity, library: String
    let target, work, out, host: URL
    let swift: AndroidSwift?
    let resources: URL?
    let sources: AndroidSources
    let signing: AndroidSigning
    let compilers: [AndroidNDKTools]
    let apks: [AndroidAPK]

    init(_ config: AndroidConfiguration, launch: AndroidRunArgs?, tools: AndroidToolchain,
         using system: ProjectEnvironment) throws {
        self.config = config
        self.system = system
        self.tools = tools
        let options = config.options
        let manifest = try AndroidManifest(file: config.manifest)
        self.manifest = manifest
        let minSDK = options.minSDK ?? manifest.minSDK ?? 26
        self.minSDK = minSDK
        activity = (launch?.activity ?? config.activity).map { AndroidManifest.resolveActivity($0, package: manifest.package) }
            ?? manifest.launcherActivity ?? "dev.rune.RuneActivity"
        try AndroidManifest.validateActivity(activity)
        if let launch, !launch.noLaunch {
            _ = try launch.launch(package: manifest.package, activity: activity)
        }

        let override = options.targetDir.map { system.path($0) }
        if config.project.kind == .swift {
            target = override ?? config.project.directory.appendingPathComponent(".build")
            let app = try AndroidSwift(config, target: target, using: system)
            swift = app
            library = options.libName ?? manifest.nativeLibrary ?? config.package
            host = app.hostSources
            for abi in options.abis { _ = try app.runtime(abi, minSDK: minSDK) }
        } else {
            swift = nil
            _ = try tools.requireKotlin()
            let info = try AndroidCargoMetadata(config, using: system)
            target = override ?? info.targetDirectory
            library = (options.libName ?? info.library).replacingOccurrences(of: "-", with: "_")
            guard let path = options.runeKotlinDir.map({ system.path($0) }) ?? info.hostSources else {
                throw CLIError("could not locate Rune's Kotlin host sources via `cargo metadata`, pass `--rune-kotlin-dir <dir>`")
            }
            host = path
        }
        try AndroidConfiguration.validateStem(library, label: "library name")
        sources = try AndroidSources(host: host, extra: options.sources.map { system.path($0) }, swift: swift != nil)
        if !sources.kotlin.isEmpty { _ = try tools.requireKotlin() }
        resources = try config.activeResources()
        signing = try AndroidSigning(options, target: target)
        if !signing.debug && !ProjectEnvironment.isFile(signing.keystore) {
            throw CLIError("release signing keystore not found: \(signing.keystore.path)")
        }
        compilers = try options.abis.map { try tools.tools(for: $0, minSDK: minSDK) }
        let android = target.appendingPathComponent("android/\(config.package)")
        // Keep work isolated across simultaneous ABI builds and never
        // recursively clean a pre-existing directory in the user's project.
        work = android.appendingPathComponent("work/\(UUID().uuidString)")
        out = options.outDir.map { system.path($0) } ?? android
        apks = AndroidAPK.plan(package: config.package, abis: options.abis, split: options.splitPerABI, work: work, out: out)
    }

    func plan(_ launch: AndroidRunArgs?) -> String {
        let options = config.options
        let kind = signing.debug ? "debug (\(signing.keystore.path))" :
            "release (\(signing.keystore.path), alias `\(signing.alias)`)"
        var lines = [
            "rune android dry-run plan:",
            "  package:        \(config.package) (lib\(library).so)",
            "  app_id:         \(manifest.package) (activity: \(activity))",
            "  min_sdk:        \(minSDK) (platform android-\(tools.platformAPI), build-tools \(tools.buildTools.version))",
            "  abis:           \(options.abis.map(\.rawValue).joined(separator: ", ")) (split_per_abi: \(options.splitPerABI))",
            "  rune_\(swift == nil ? "kotlin" : "java"):    \(host.path)",
            "  resources:      \(resources?.path ?? "none")",
            "  signing:        \(kind)",
        ]
        if let swift { lines.append("  swift_sdk:      \(swift.identifier)") }
        for apk in apks {
            lines.append("  apk [\(apk.label)]: \(apk.output.path) (ABIs: \(apk.abis.map(\.rawValue).joined(separator: ", ")))")
        }
        if let launch {
            let target = apks.count == 1 ? apks[0].output.path : "device-matching split APK from \(apks.count) outputs"
            let action = launch.noLaunch ? "skip launch (--no-launch)" : "launch \(manifest.package)/\(activity)"
            lines.append("dry-run: would install \(target) and \(action)")
        }
        return lines.joined(separator: "\n")
    }
}
