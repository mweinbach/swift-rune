import Foundation

/// State for one child process. A restart gets a fresh mirror index,
/// syntax scratch file, and native plugin generation counter.
struct DevLaunch {
    let config: DevConfiguration
    let system: ProjectEnvironment
    let layout: DevProjectLayout
    let events: DevSourceEvents
    let excluded: Set<String>
    let mirror: DevMirror?
    let plugin: SwiftDevPlugin?
    let parser: DevSyntaxCheck?
    let command: CLIProcess
    let interactive: Bool
    var baseline: ProjectSnapshot
    var isHot: Bool { mirror != nil || plugin != nil }

    init(config: DevConfiguration, driver: DevDriver, clearFingerprints: Bool, cache: inout ProjectFileCache,
         handoff: DevStateHandoff?, using system: ProjectEnvironment) throws {
        self.config = config
        self.system = system
        let target = config.target(using: system)
        let mirrorURL = DevProjectLayout.mirrorDirectory(for: config.project.manifest, using: system)
        if case .cargoHot = driver {
            if clearFingerprints { DevFingerprints.clear(target: target, package: config.package) }
            try config.ensureWorkspaceLockfile(using: system)
        }
        let layout = try DevProjectLayout.discover(config.project, using: system)
        self.layout = layout
        events = DevSourceEvents(layout: layout)
        excluded = [target.path, mirrorURL.path]
        do { baseline = try cache.scan(layout.sourceEntries(skipping: excluded)) }
        catch { throw CLIError("failed to scan project files: \(error.localizedDescription)") }

        let root = config.project.directory
        let env = system.environment
        var process: CLIProcess
        var active = false
        var cargoMirror: DevMirror?
        var swiftPlugin: SwiftDevPlugin?
        var syntax: DevSyntaxCheck?
        switch driver {
        case .cargoHot(let dx, _):
            let view = DevMirror(directory: mirrorURL, crateKey: layout.crateKey)
            try view.synchronize(baseline)
            _ = try view.touchBinEntries(baseline, package: config.package, bin: config.bin)
            let cwd = try view.destination(layout.crateKey)
            let input = DevProcess.inputTTY, output = DevProcess.outputTTY
            active = config.dxInteractive(inputTTY: input, outputTTY: output)
            let args = config.dxArgs(inputTTY: input, outputTTY: output)
            let overrides = [
                "RUSTC_WRAPPER": "", "CARGO_INCREMENTAL": "1", "CARGO_BUILD_JOBS": String(config.jobs),
                "CARGO_TARGET_DIR": target.path, "RUNE_DEV_GUARDED": "1", "RUNE_HOT": "1",
            ]
            process = CLIProcess(executable: dx.path, arguments: args, directory: cwd,
                                 environment: env.merging(overrides) { _, value in value })
            cargoMirror = view
            syntax = try DevSyntaxCheck(config, scratch: DevScratch(), using: system)
        case .swiftHot, .restart:
            switch config.project.kind {
            case .cargo:
                var environment = env
                if let path = config.targetDir { environment["CARGO_TARGET_DIR"] = path }
                process = CLIProcess(executable: system.cargo, arguments: config.cargoRunArgs(),
                                     directory: root, environment: environment)
            case .swift:
                let executable = try SwiftDevTarget(config)
                process = CLIProcess(executable: system.swift,
                                     arguments: config.swiftRunArgs(executable, using: system),
                                     directory: root, environment: env)
                if driver == .swiftHot {
                    let scratch = try DevScratch()
                    do {
                        let plugin = try SwiftDevPlugin(config, scratch: scratch, layout: layout, snapshot: baseline, using: system)
                        plugin.apply(to: &process)
                        swiftPlugin = plugin
                        syntax = DevSyntaxCheck(config, scratch: scratch, using: system)
                    } catch where config.mode == .auto {
                        system.warn("rune dev: \(error.localizedDescription) Running in watch-and-restart mode.")
                    }
                }
            }
        }
        handoff?.apply(to: &process)
        command = process
        interactive = active
        mirror = cargoMirror
        plugin = swiftPlugin
        parser = syntax
    }

    func syncLockfile() {
        guard let mirror else { return }
        do { _ = try mirror.syncGeneratedLockfile(layout, workspace: config.project.workspace, snapshot: baseline) }
        catch { system.warn("rune dev: warning: \(error.localizedDescription)") }
    }

    func decide(_ current: ProjectSnapshot) -> DevChange? {
        DevChange.classify(crateKey: layout.crateKey, patterns: config.patch, kind: config.project.kind,
                           before: baseline, after: current, validate: parser?.validate)
    }

    mutating func patch(_ keys: [String], snapshot: ProjectSnapshot) throws -> Bool {
        if let mirror {
            for key in keys {
                guard let data = snapshot[key] else { throw CLIError("missing input \(key)") }
                try DevMirror.write(data, to: mirror.destination(key))
            }
        } else if let plugin {
            if try !plugin.compile(snapshot) { return false }
        } else {
            throw CLIError("no hot patch destination")
        }
        baseline = snapshot
        if !interactive { system.write("rune dev: patched \(keys.joined(separator: ", "))") }
        return true
    }
}
