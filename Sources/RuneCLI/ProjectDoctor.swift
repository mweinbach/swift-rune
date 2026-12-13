import Foundation

enum ProjectDoctor {
    static let help = """
    Check the host, development tools, project configuration and Rune pins

    Usage
      rune doctor [--manifest-path <path>] [--rune-manifest <path>]

    The manifest selects SwiftPM or Cargo. Without one, doctor checks the
    Swift toolchain and reports available Cargo hot-patching tools.
    """

    static func run(_ options: DoctorOptions, using system: ProjectEnvironment = .init()) throws {
        let project: ProjectLocation?
        do { project = try ProjectLocation(options.manifestPath, using: system) }
        catch {
            if options.manifestPath != nil { throw error }
            project = nil
        }
        let kind = project?.kind ?? .swift
        var errors = 0
        func check(_ name: String, tool: String) -> String {
            if let version = toolOutput(tool, using: system),
               let line = version.split(whereSeparator: \.isNewline).first {
                system.write("[ok]   \(name): \(line)")
                return version
            }
            system.write("[err]  \(name): not found on PATH")
            errors += 1
            return ""
        }
        let target: String?
        switch kind {
        case .swift:
            let output = check("swift", tool: system.swift)
            target = host(output, prefix: "Target:")
        case .cargo:
            _ = check("rustc", tool: system.environment["RUSTC"] ?? "rustc")
            _ = check("cargo", tool: system.cargo)
            let verbose = toolOutput(system.environment["RUSTC"] ?? "rustc", ["-vV"], using: system)
            target = host(verbose ?? "", prefix: "host:")
        }
        if let target {
            system.write("[ok]   host target: \(target)")
            if target.contains("windows-gnu") {
                let available = ["dlltool", "as"].allSatisfy { toolOutput($0, using: system) != nil }
                system.write(available
                    ? "[ok]   windows-gnu binutils: dlltool and as found on PATH"
                    : "[warn] windows-gnu binutils: missing dlltool/as on PATH. Install mingw-w64-ucrt-x86_64-binutils or use x86_64-pc-windows-msvc.")
            }
            LinuxRuntimeLibrary.report(target, project: kind, using: system)
        }
        if kind == .cargo || project == nil || system.environment["RUNE_DX"] != nil {
            system.write(driverMessage(DioxusCLI.detect(using: system)))
        }
        if let project { errors += diagnose(project, options: options, using: system) }
        else { system.write("[info] project: no Package.swift or Cargo.toml found in current directory") }
        if errors > 0 { throw CLIError("doctor reported \(errors) error(s)") }
    }

    private static func toolOutput(_ tool: String, _ args: [String] = ["--version"],
                                   using system: ProjectEnvironment) -> String? {
        guard let command = try? system.run(tool, args), command.status == 0, !command.text.isEmpty else { return nil }
        return command.text
    }

    static func host(_ output: String, prefix: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix(prefix) {
            let triple = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !triple.isEmpty { return triple }
        }
        return nil
    }

    static func driverMessage(_ status: DioxusCLI) -> String {
        let required = DioxusCLI.required
        switch status {
        case .ready(let path, let version):
            let suffix = DioxusCLI.isRequiredVersion(version) ? "" : " [unpinned; default pin is \(required)]"
            #if os(Windows)
            return "[warn] dx: \(version) (\(path.path))\(suffix). Stock dx has known patching bugs on Windows. Use --mode hot with a patched version to opt in."
            #else
            return "[ok]   dx: \(version) (\(path.path))\(suffix)"
            #endif
        case .wrongVersion(let path, let version):
            return "[warn] dx: found '\(version)' at \(path.path), expected dioxus-cli \(required) (the Deno `dx` command is unrelated). Run `\(DioxusCLI.installHint)` or set RUNE_DX or RUNE_DX_UNPINNED=1."
        case .missing:
            return "[warn] dx: not found. Cargo apps will use watch-and-restart mode. For live function patching run `\(DioxusCLI.installHint)`."
        }
    }

    private static func diagnose(_ project: ProjectLocation, options: DoctorOptions,
                                 using system: ProjectEnvironment) -> Int {
        let metadata: DevMetadata
        do { metadata = try .init(project) }
        catch {
            system.write("[info] project: \(project.manifest.path) (\(error.localizedDescription))")
            return 0
        }
        var errors = 0
        system.write("[ok]   project: \(metadata.packageName) (\(project.manifest.path))")
        switch project.kind {
        case .cargo:
            system.write(metadata.hasHotFeature
                ? "[ok]   hot feature: [features] hot is defined"
                : "[warn] hot feature: missing in \(project.manifest.path). Add `hot = [\"rune/hot\"]` under [features] for live patching.")
            system.write(metadata.hasHotProfile
                ? "[ok]   hot profile: [profile.rune-hot] is defined"
                : "[info] hot profile: `rune dev` supplies one automatically when needed.")
        case .swift:
            system.write(metadata.hasHotFeature
                ? "[ok]   hot runtime: RuneDynamicRuntime declared"
                : "[info] hot runtime: declare a RuneDynamicRuntime dependency to enable live view replacement.")
        }
        do {
            let (source, _) = try metadata.configuration()
            if let source { system.write("[ok]   config: \(source.path)") }
            else { system.write("[info] config: no rune.toml (using \(project.kind.manifestName) metadata and defaults)") }
        } catch {
            system.write("[err]  config: \(error.localizedDescription)")
            errors += 1
        }
        if !ProjectEnvironment.isFile(project.lockfile) {
            let command = project.kind == .swift ? "swift package resolve" : "cargo generate-lockfile"
            system.write("[info] lockfile: no \(project.kind.lockName) yet. Run `\(command)` or `rune dev` to generate one.")
        }
        do {
            let check = CheckOptions(runeManifest: options.runeManifest, pinsOnly: true)
            let issues = try ProjectCheck.issues(check, project: project, using: system)
            if issues.isEmpty {
                let detail = project.kind == .swift ? "URL, revision and resolved pins agree" : "URL, rev, and [patch.crates-io] agree"
                system.write("[ok]   Rune pins: \(detail)")
            } else {
                for issue in issues { system.write("[warn] Rune pins: \(issue)") }
            }
        } catch {
            system.write("[err]  Rune pins: \(error.localizedDescription)")
            errors += 1
        }
        return errors
    }
}
