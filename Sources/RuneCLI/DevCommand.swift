import Foundation

/// One development invocation owns the interrupt handlers and state
/// channel. Every restart re-reads package metadata and rune.toml before
/// discovering the dependency graph and starting a new child.
struct DevCommand {
    static let help = """
    Watch a Rune app, apply guarded edits and rebuild after structural changes.

    Usage
      rune dev [options] [-- <app arguments>...]

    Options
      --manifest-path <path>   Package.swift or Cargo.toml
      -p, --package <name>     Package to run
      --bin <name>             Executable product or Cargo binary
      -F, --features <list>    Comma-separated Swift traits or Cargo features
      --mode <mode>            auto, hot or restart (default auto)
      --patch <glob>           Reloadable source paths relative to the app, repeatable
      -j, --jobs <number>      Concurrent build jobs
      --target-dir <path>      Build output directory
      --port <number>          Dioxus development port (default 18745)
      --interactive [bool]     Enable dx terminal UI and keyboard shortcuts
      --no-interactive         Disable dx terminal UI and keyboard shortcuts

    Hot Swift apps share RuneDynamicRuntime and export rune_hot_create_plugin.
    Hot Cargo apps require the hot feature and dioxus-cli \(DioxusCLI.required).
    Use restart mode to watch an ordinary application.
    """

    let options: DevOptions
    let system: ProjectEnvironment

    init(_ options: DevOptions, using system: ProjectEnvironment) {
        self.options = options
        self.system = system
    }

    func run() throws {
        let config = try DevConfiguration(options, using: system)
        let probe = config.project.kind == .cargo && config.mode != .restart
        let dx = probe ? DioxusCLI.detect(using: system) : .missing
        let driver = try DevDriver.select(config.mode, kind: config.project.kind,
                                          supported: config.meta.hasHotFeature, dx: dx, appArgs: config.appArgs)
        try DevProcess.withInterrupts {
            try watch(config, driver: driver)
        }
    }

    func watch(_ initial: DevConfiguration, driver: DevDriver) throws {
        switch driver {
        case .restart(let reason):
            if let reason { system.warn("rune dev: \(reason)") }
            system.write("rune dev: watch-and-restart for `\(initial.package)`")
        case .cargoHot(_, let notice):
            if notice {
                system.warn("rune dev: --mode hot on Windows is opt-in while stock upstream dx \(DioxusCLI.required) has known Windows patching bugs (set RUNE_DX or RUNE_DX_UNPINNED=1 to use a patched/newer dx)")
            }
            system.write(initial.dxBanner(inputTTY: DevProcess.inputTTY, outputTTY: DevProcess.outputTTY))
        case .swiftHot:
            system.write("rune dev: guarded hot reload for `\(initial.package)` (Swift, patch: \(initial.patch.joined(separator: ", ")))")
        }
        var config = initial
        var clear = false
        var cache = ProjectFileCache()
        let handoff = try? DevStateHandoff(using: system)
        while !DevProcess.interrupted {
            var generation = try DevLaunch(config: config, driver: driver, clearFingerprints: clear,
                                           cache: &cache, handoff: handoff, using: system)
            guard let restart = try generation.run(cache: &cache, handoff: handoff) else { return }
            clear = restart
            do { config = try DevConfiguration(options, using: system) }
            catch { system.warn("rune dev: keeping previous config after reload error: \(error.localizedDescription)") }
        }
    }

    static func preview(_ keys: [String]) -> String {
        let summary = keys.prefix(3).joined(separator: ", ")
        return keys.count > 3 ? summary + " (+\(keys.count - 3) more)" : summary
    }
}

extension DevLaunch {
    /// A clean exit finishes the watch. A restart returns whether Cargo's
    /// manifest fingerprints need invalidation on the next launch.
    mutating func run(cache: inout ProjectFileCache, handoff: DevStateHandoff?) throws -> Bool? {
        let child = try DevProcess(command, interactive: interactive)
        defer {
            child.stop()
            syncLockfile()
        }
        var waitingAfterError = false
        var failedSnapshot: ProjectSnapshot?
        var lastNotice: String?
        while !DevProcess.interrupted {
            if !waitingAfterError, let status = try child.tryWait() {
                if status == 0 { return nil }
                if mirror != nil { throw CLIError("dx exited with status \(status)", code: status) }
                system.warn("rune dev: process exited with status \(status). Waiting for file changes (Ctrl+C to quit)...")
                waitingAfterError = true
            }

            guard events.wait(), !DevProcess.interrupted,
                  let current = try? cache.scan(layout.sourceEntries(skipping: excluded)),
                  current != failedSnapshot else { continue }
            let diff = ProjectSnapshotDiff(before: baseline, after: current)
            guard !diff.isEmpty else {
                if failedSnapshot != nil { plugin?.clearError() }
                failedSnapshot = nil
                lastNotice = nil
                continue
            }

            let reason: String
            if !isHot || waitingAfterError {
                reason = "changed \(DevCommand.preview(diff.allChanged))"
            } else {
                guard let decision = decide(current) else { continue }
                switch decision {
                case .patch(let keys):
                    if let plugin, !plugin.canApply(keys) || !plugin.isConnected {
                        reason = "edit outside the running Swift plugin"
                    } else {
                        lastNotice = nil
                        let success = try patch(keys, snapshot: current)
                        failedSnapshot = success ? nil : current
                        continue
                    }
                case .waitForSyntax(let file, let error):
                    let message = "\(file): \(error)"
                    if lastNotice != message { system.warn("rune dev: edit not ready in \(message)") }
                    lastNotice = message
                    failedSnapshot = current
                    continue
                case .restart(let detail):
                    reason = detail
                }
            }
            if !waitingAfterError { handoff?.requestSave() }
            child.stop()
            if isHot {
                system.write("rune dev: restart needed: \(reason)")
                system.write("rune dev: rebuilding and relaunching...")
            } else {
                system.write("rune dev: \(reason), rebuilding...")
            }
            return DevFingerprints.manifestChanged(diff.allChanged)
        }
        return nil
    }
}
