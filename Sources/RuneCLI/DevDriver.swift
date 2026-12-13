import Foundation

enum DevDriver: Equatable {
    case swiftHot
    case cargoHot(dx: URL, windowsOptInNotice: Bool)
    case restart(reason: String?)

    static var windows: Bool {
        #if os(Windows)
        true
        #else
        false
        #endif
    }

    /// Resolve the requested mode before starting a child process. An
    /// explicit hot request reports a missing prerequisite as an error.
    static func select(_ requested: DevMode, kind: ProjectToolchain, windows: Bool = Self.windows,
                       supported: Bool, dx: DioxusCLI = .missing,
                       appArgs: [String] = []) throws -> Self {
        if requested == .restart { return .restart(reason: nil) }
        func fallback(_ detail: String) throws -> Self {
            if requested == .hot { throw CLIError("\(detail) Run `rune dev --mode restart` to use watch-and-restart.") }
            return .restart(reason: "\(detail) Running in watch-and-restart mode.")
        }
        if kind == .swift {
            if supported { return .swiftHot }
            return try fallback("Live Swift patching requires RuneDynamicRuntime and a RuneHot plugin factory.")
        }
        if windows && requested == .auto {
            return try fallback("Stock dx \(DioxusCLI.required) has known Windows patching bugs. Pass --mode hot with a patched dx via RUNE_DX to opt in.")
        }
        guard supported else {
            return try fallback("Live hot patching requires `hot = [\"rune/hot\"]` under [features] in Cargo.toml.")
        }
        switch dx {
        case .ready(let path, _):
            // dx splits --args on whitespace and does not interpret quoting.
            // Cargo and SwiftPM can pass the original arguments directly.
            if let arg = appArgs.first(where: { $0.isEmpty || $0.contains(where: \.isWhitespace) }) {
                return try fallback("dx \(DioxusCLI.required) splits app arguments on whitespace and cannot pass \(String(reflecting: arg)) intact.")
            }
            return .cargoHot(dx: path, windowsOptInNotice: windows)
        case .wrongVersion(let path, let version):
            return try fallback("Expected dioxus-cli \(DioxusCLI.required), found '\(version)' at \(path.path). Try `\(DioxusCLI.installHint)` or set RUNE_DX.")
        case .missing:
            return try fallback("dioxus-cli \(DioxusCLI.required) is required for `--mode hot`. Install with `\(DioxusCLI.installHint)`.")
        }
    }
}

extension DevConfiguration {
    static let hotProfile = "rune-hot"
    static let profileConfig = [
        #"profile.rune-hot.inherits="dev""#,
        "profile.rune-hot.debug=0",
        "profile.rune-hot.incremental=true",
        "profile.rune-hot.package.png.opt-level=3",
        "profile.rune-hot.package.fdeflate.opt-level=3",
    ]

    /// POSIX token quoting applies only to dx's --cargo-args, parsed using
    /// shell_words. All other child arguments are passed directly.
    static func quote(_ argument: String) -> String {
        if argument.isEmpty { return "''" }
        if argument.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || "_@%+=:,./-".utf8.contains(byte)
        }) { return argument }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func join(_ arguments: [String]) -> String {
        arguments.map(quote).joined(separator: " ")
    }

    func dxInteractive(inputTTY: Bool, outputTTY: Bool) -> Bool {
        interactive ?? (inputTTY && outputTTY)
    }

    func dxBanner(inputTTY: Bool, outputTTY: Bool) -> String {
        let active = dxInteractive(inputTTY: inputTTY, outputTTY: outputTTY)
        let state = active ? "on" : (interactive == nil
            ? "off [non-TTY; dx TUI and shortcuts disabled]"
            : "off [dx TUI and shortcuts disabled]")
        return "rune dev: guarded hot reload for `\(package)` (port \(port), interactive: \(state), patch: \(patch.joined(separator: ", ")))"
    }

    func dxArgs(inputTTY: Bool, outputTTY: Bool) -> [String] {
        let active = dxInteractive(inputTTY: inputTTY, outputTTY: outputTTY)
        var requested = ["hot"]
        for feature in features where !requested.contains(feature) { requested.append(feature) }
        var args = ["serve", "--hot-patch", "--platform", "server", "--open", "false",
                    "--interactive", active ? "true" : "false", "--addr", "127.0.0.1",
                    "--port", String(port), "--package", package, "--features", requested.joined(separator: ","),
                    "--profile", Self.hotProfile]
        if let bin { args += ["--bin", bin] }
        if !meta.hasHotProfile {
            args.append("--cargo-args=" + Self.join(Self.profileConfig.flatMap { ["--config", $0] }))
        }
        if !appArgs.isEmpty { args.append("--args=" + appArgs.joined(separator: " ")) }
        return args
    }

    func cargoRunArgs() -> [String] {
        var args = ["run", "--manifest-path", project.manifest.path, "--package", package]
        if let bin { args += ["--bin", bin] }
        if !features.isEmpty { args += ["--features", features.joined(separator: ",")] }
        if !appArgs.isEmpty { args += ["--"] + appArgs }
        return args
    }

    /// Resolve against the real workspace before preparing a hot mirror.
    /// Otherwise dx can time out in its internal cargo metadata invocation.
    @discardableResult
    func ensureWorkspaceLockfile(using system: ProjectEnvironment) throws -> Bool {
        if ProjectEnvironment.isFile(project.lockfile) { return false }
        switch project.kind {
        case .swift:
            try project.kind.generateLockfile(in: project.workspace, using: system)
        case .cargo:
            system.write("rune dev: no Cargo.lock in \(project.workspace.path). Running `cargo generate-lockfile` before starting dx.")
            let result: ProjectOutput
            do {
                result = try system.run(system.cargo, ["generate-lockfile", "--manifest-path", project.manifest.path],
                                        in: project.workspace)
            } catch { throw CLIError("failed to invoke cargo generate-lockfile: \(error.localizedDescription)") }
            if !result.text.isEmpty { system.write(result.text) }
            if !result.diagnostic.isEmpty { system.warn(result.diagnostic) }
            guard result.status == 0 else {
                throw CLIError("cargo generate-lockfile failed (status \(result.status)). Check the manifest and registry access. Offline mode needs all dependencies cached.", code: result.status)
            }
        }
        return true
    }
}
