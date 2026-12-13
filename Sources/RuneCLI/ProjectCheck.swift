import Foundation

enum ProjectCheck {
    static let help = """
    Verify Rune pins and check the build

    Usage
      rune check [options] [-- build-flags...]
      rune pins check [options]

    Options
      --manifest-path <path>         Select Package.swift or Cargo.toml
      --lock <path>                  Override Package.resolved or Cargo.lock
      --rune-manifest <path>         Check against a local Rune manifest
      --wasm-bindgen-cli <version>   Verify the version in Cargo.lock
      --pins-only                    Check dependencies without building
    """

    static func issues(_ options: CheckOptions, project: ProjectLocation, using system: ProjectEnvironment) throws -> [String] {
        let override = try options.runeManifest.map { try project.resolveManifest($0, using: system) }
        let pin = try override == nil ? RunePin.read(project.pinFile, kind: project.kind) : nil
        let lock = options.lockPath.map { system.path($0) } ?? project.lockfile
        let hasLock = ProjectEnvironment.isFile(lock)
        switch project.kind {
        case .swift:
            if options.wasmBindgenCLI != nil {
                throw CLIError.usage("--wasm-bindgen-cli requires a Cargo workspace")
            }
            let manifest = try SwiftProjectManifest(ProjectEnvironment.read(project.manifest))
            return try manifest.check(resolved: hasLock ? ProjectEnvironment.read(lock) : nil, pin: pin)
        case .cargo:
            let required = try override.map { try ProjectTOML.read($0).requiredPatches }
                ?? pin?.requiredPatches ?? project.kind.defaultPatches
            let main = try ProjectTOML.read(project.workspaceManifest)
            let member = project.manifest == project.workspaceManifest ? nil : try ProjectTOML.read(project.manifest)
            return try CargoPins.check(main, required: required, member: member,
                                       lock: hasLock ? ProjectTOML.read(lock) : nil, pin: pin,
                                       wasmBindgenCLI: options.wasmBindgenCLI)
        }
    }

    static func run(_ options: CheckOptions, using system: ProjectEnvironment = .init()) throws {
        let project = try ProjectLocation(options.manifestPath, using: system)
        let problems = try issues(options, project: project, using: system)
        guard problems.isEmpty else {
            for problem in problems { system.warn("rune check: " + problem) }
            throw CLIError("found \(problems.count) Rune pin issue(s)")
        }
        system.write("rune check: Rune pins agree")
        if options.pinsOnly { return }
        let command: ProjectOutput
        switch project.kind {
        case .swift:
            command = try system.run(system.swift, ["build", "--package-path", project.directory.path] + options.buildArgs,
                                     in: project.directory)
        case .cargo:
            command = try system.run(system.cargo, ["check", "--manifest-path", project.manifest.path] + options.buildArgs)
        }
        if !command.output.isEmpty { system.write(command.output) }
        if !command.diagnostic.isEmpty { system.warn(command.diagnostic) }
        if command.status != 0 { throw CLIError("", code: command.status) }
    }
}
