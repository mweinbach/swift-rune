import Foundation

struct PinSync {
    static let help = """
    Synchronize Rune pins across a workspace

    Usage
      rune pins sync [options]
      rune pins check [options]

    Sync options
      --manifest-path <path>         Select Package.swift or Cargo.toml
      --rev <sha>                    Pin a full 40-character commit
      --rune-manifest <path>         Read the requested revision from a local checkout
      --from-peer <path>             Copy a peer workspace's Rune pin
      --peer-rev <sha>               Also move the peer dependency to this commit
      --dry-run                      Print the plan without writing
      --no-lock                      Leave the lockfile unchanged

    Check runs `rune check --pins-only` and accepts its options.
    """

    struct Change {
        let file: URL
        let original: String?
        let text: String
    }
    let project: ProjectLocation
    let target: PinSources.Target
    let manifests: [Change]
    let pin: Change?

    static func run(_ options: SyncOptions, using system: ProjectEnvironment = .init()) throws {
        let plan = try Self.plan(options, using: system)
        try plan.apply(dryRun: options.dryRun, noLock: options.noLock, using: system)
    }

    static func plan(_ options: SyncOptions, using system: ProjectEnvironment) throws -> Self {
        let project = try ProjectLocation(options.manifestPath, using: system)
        let target = try PinSources.target(options, project: project, using: system)
        var files = [project.workspaceManifest]
        if project.kind == .cargo {
            let root = try ProjectTOML.read(project.workspaceManifest)
            files += try CargoWorkspace.members(project, manifest: root, using: system)
        }
        var seen = Set<String>(), updates = [Change](), count = 0
        for file in files {
            let path = file.resolvingSymlinksInPath()
            guard seen.insert(path.path).inserted else { continue }
            let text = try ProjectEnvironment.read(path)
            let result: ManifestRewrite
            switch project.kind {
            case .swift:
                result = try .swift(text, revision: target.revision, peer: target.peer)
            case .cargo:
                result = try .cargo(text, revision: target.revision, requiredPatches: target.patches,
                                    workspaceRoot: file.path == project.workspaceManifest.path,
                                    peer: target.peer, name: path.path)
            }
            count += result.runeDependencies
            if result.changed { updates.append(.init(file: path, original: text, text: result.text)) }
        }
        guard count > 0 else {
            throw CLIError("no \(project.kind.repository) git dependency found in \(project.workspaceManifest.path) or its workspace members; `rune pins sync` moves only upstream Git pins (pin a mirror or path dependency by hand)")
        }
        let metadata = try RunePin(target.revision, patches: target.patches, kind: project.kind).render()
        let existing = ProjectEnvironment.isFile(project.pinFile) ? try ProjectEnvironment.read(project.pinFile) : nil
        let pin = existing == metadata ? nil : Change(file: project.pinFile, original: existing, text: metadata)
        return Self(project: project, target: target, manifests: updates, pin: pin)
    }

    func apply(dryRun: Bool, noLock: Bool, using system: ProjectEnvironment) throws {
        let folder = project.workspace.path + "/"
        func display(_ file: URL) -> String {
            let path = file.path
            let relative = path.hasPrefix(folder) ? String(path.dropFirst(folder.count)) : path
            return relative.replacingOccurrences(of: "\\", with: "/")
        }
        let summary = "Rune \(target.revision.prefix(12)) (\(target.patches.count) patch(es))"
        if dryRun {
            for change in manifests { system.write("would update \(display(change.file))") }
            if pin != nil { system.write("would write \(RunePin.filename)") }
            if !noLock { system.write("would refresh \(project.kind.lockName)") }
            system.write("rune pins sync: would pin \(summary)")
            return
        }
        let changes = manifests + (pin.map { [$0] } ?? [])
        // A metadata invocation can take time. Do not replace a file that
        // has been edited since the plan was built.
        for change in changes {
            let current = ProjectEnvironment.isFile(change.file) ? try ProjectEnvironment.read(change.file) : nil
            guard current == change.original else {
                throw CLIError("\(change.file.path) changed during pin resolution, rerun `rune pins sync`")
            }
        }
        for change in changes {
            try ProjectEnvironment.write(change.text, to: change.file)
            system.write("  updated \(display(change.file))")
        }
        if !noLock { try refreshLockfile(using: system) }
        system.write("rune pins sync: \(summary)")
        if let peer = target.peer { system.write("  peer rev \(peer.revision.prefix(12)) for \(peer.url)") }
    }

    func refreshLockfile(using system: ProjectEnvironment) throws {
        let verb = ProjectEnvironment.isFile(project.lockfile) ? "refreshing" : "generating"
        system.write("  \(verb) \(project.kind.lockName)")
        switch project.kind {
        case .swift:
            try project.kind.generateLockfile(in: project.workspace, using: system)
        case .cargo:
            let command = try system.run(system.cargo, ["metadata", "--format-version", "1",
                "--manifest-path", project.workspaceManifest.path], in: project.workspace)
            if !command.diagnostic.isEmpty { system.warn(command.diagnostic) }
            if command.status != 0 {
                throw CLIError("cargo metadata failed (status \(command.status)) while \(verb) Cargo.lock; fix the error above and rerun `rune pins sync`", code: command.status)
            }
        }
    }
}
