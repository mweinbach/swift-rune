import Foundation

enum RuneSource: Equatable {
    case git(url: String, revision: String?)
    case path(URL)
}

struct ProjectScaffold {
    static let help = """
    Create a Rune application

    Usage
      rune new <directory> [options]

    Options
      --name <name>                  Override the package name
      --rev <revision>               Pin the Rune Git revision
      --git <url>                    Use a fork of Rune
      --path <checkout>              Use a local Rune checkout
      --toolchain <swift|cargo>      Choose SwiftPM or Cargo
      --force                        Replace project files in a nonempty directory
      --no-git                       Skip Git initialization
      --no-lockfile                  Skip dependency resolution

    SwiftPM is the default. A Rust Rune checkout or upstream URL selects Cargo.
    """

    let packageName: String
    let root: URL
    let kind: ProjectToolchain
    let source: RuneSource
    let patches: [String]

    var title: String {
        packageName.split { $0 == "-" || $0 == "_" }.map { part in
            part.prefix(1).uppercased() + part.dropFirst()
        }.joined(separator: " ")
    }

    private static let keywords: Set<Substring> = """
    as async await break const continue crate dyn else enum extern false fn for if impl in let loop
    match mod move mut pub ref return self Self static struct super trait true type unsafe use where
    while abstract become box do final macro override priv try typeof unsized virtual yield gen
    """.split(whereSeparator: \.isWhitespace).reduce(into: []) { $0.insert($1) }

    static func validate(_ name: String, kind: ProjectToolchain) throws {
        guard let first = name.first else { throw CLIError.usage("package name cannot be empty") }
        guard (first.isASCII && first.isLetter) || first == "_" else {
            throw CLIError.usage("invalid package name '\(name)': must start with an ASCII letter or '_'")
        }
        guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            throw CLIError.usage("invalid package name '\(name)': only ASCII letters, digits, '-' and '_' are allowed")
        }
        if kind == .cargo && keywords.contains(name[...]) {
            throw CLIError.usage("invalid package name '\(name)': Rust keyword cannot be used as a package name")
        }
    }

    init(_ options: NewProjectOptions, using system: ProjectEnvironment) throws {
        root = system.path(options.target)
        let inferred = root.lastPathComponent
        guard options.name != nil || (!inferred.isEmpty && inferred != "/") else {
            throw CLIError.usage("could not infer package name from path; pass --name <package>")
        }
        packageName = options.name ?? inferred
        let local = options.runePath.map { system.path($0).resolvingSymlinksInPath() }
        let rustCheckout = local.map { ProjectEnvironment.isFile($0.appendingPathComponent("crates/rune/Cargo.toml")) } ?? false
        let rustURL = options.git.map { GitRepository.upstream($0, .cargo) } ?? false
        kind = options.toolchain ?? ((rustCheckout || rustURL) ? .cargo : .swift)
        try Self.validate(packageName, kind: kind)

        let manager = FileManager.default
        if manager.fileExists(atPath: root.path), !options.force {
            let contents: [String]
            do { contents = try manager.contentsOfDirectory(atPath: root.path) }
            catch { throw CLIError("failed to inspect \(root.path): \(error.localizedDescription)") }
            guard contents.isEmpty else {
                throw CLIError("destination \(root.path) already exists and is not empty (pass --force to overwrite)")
            }
        }

        if let local {
            let manifest = kind == .swift ? "Package.swift" : "crates/rune/Cargo.toml"
            guard ProjectEnvironment.isFile(local.appendingPathComponent(manifest)) else {
                throw CLIError("--path \(local.path) does not look like a Rune repository (missing \(manifest))")
            }
            source = .path(local)
            if kind == .cargo,
               let names = try? ProjectTOML.read(local.appendingPathComponent("Cargo.toml")).requiredPatches,
               !names.isEmpty {
                patches = names
            } else { patches = kind.defaultPatches }
        } else {
            let url = options.git ?? kind.repository
            let revision = GitRevision.resolve(options.rev, repository: url, kind: kind, using: system)
            source = .git(url: url, revision: revision)
            patches = kind.defaultPatches
        }
    }

    static func run(_ options: NewProjectOptions, using system: ProjectEnvironment = .init()) throws {
        let project = try ProjectScaffold(options, using: system)
        try project.create(options, using: system)
    }

    private func create(_ options: NewProjectOptions, using system: ProjectEnvironment) throws {
        let manager = FileManager.default
        let files = (kind == .swift ? swiftFiles() : cargoFiles()) + [
            ("rune.toml", devConfig), (".gitignore", "/\(kind.buildDirectory)\n"), ("README.md", readme),
        ]
        // A forced replacement may overwrite project files but should never
        // follow a link in Sources/ or src/ into a different project.
        for (relative, _) in files {
            var directory = root
            for component in relative.split(separator: "/").dropLast() {
                directory.appendPathComponent(String(component), isDirectory: true)
                if (try? manager.destinationOfSymbolicLink(atPath: directory.path)) != nil {
                    throw CLIError("refusing to write through symlink \(directory.path)")
                }
            }
        }
        for (relative, content) in files {
            let file = root.appendingPathComponent(relative)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ProjectEnvironment.write(content, to: file)
        }
        if !options.noGit && !insideGitRepo(using: system) {
            _ = try? system.run("git", ["init", "-q"], in: root)
        }
        if !options.noLockfile {
            system.write("Generating \(kind.lockName)...")
            do { try kind.generateLockfile(in: root, using: system) }
            catch {
                system.warn("rune new: note: could not generate \(kind.lockName) (\(error.localizedDescription)); the project was created and the first build will resolve dependencies instead")
            }
        }
        system.write("""
        Created Rune app `\(packageName)` in \(options.target)

        Next steps:
          cd \(options.target)
          rune dev
        """)
    }

    private func insideGitRepo(using system: ProjectEnvironment) -> Bool {
        var current = root
        while true {
            if system.hasGitMetadata(current) { return true }
            let parent = current.deletingLastPathComponent()
            guard current.path != parent.path else { return false }
            current = parent
        }
    }

    var devConfig: String {
        let globs = kind == .swift
            ? ["Sources/App/View.swift", "Sources/App/UI/**/*.swift"]
            : ["src/view.rs", "src/ui/**/*.rs"]
        return """
        [dev]
        patch = [\(globs.map(ProjectTOML.quote).joined(separator: ", "))]
        features = []
        bin = \(ProjectTOML.quote(packageName))

        """
    }

    var readme: String {
        let note: String
        switch source {
        case .git(_, let revision?):
            note = "Pinned to Rune `\(kind.branch)` revision `\(revision.prefix(12))`. Run `rune check --pins-only` to verify the pin."
        case .git:
            note = "Tracks Rune `\(kind.branch)`. Pin a revision before shipping and verify with `rune check --pins-only`."
        case .path:
            note = "Uses a local Rune checkout."
        }
        let swift = kind == .swift
        return """
        # \(packageName)

        A Rune desktop application.

        ## Develop

        ```sh
        rune dev
        ```

        Edit `\(swift ? "Sources/App/View.swift" : "src/view.rs")` to see live updates. Changing state or function signatures triggers a rebuild and relaunch.

        ## Verify

        ```sh
        rune check
        \(swift ? "swift test" : "cargo test")
        \(swift ? "swift run " + packageName : "cargo run --") --snap preview.png --scene on
        ```

        ## Rune pin

        \(note)

        """
    }
}

extension ProjectToolchain {
    func generateLockfile(in directory: URL, using system: ProjectEnvironment) throws {
        let tool = self == .swift ? system.swift : system.cargo
        let arguments = self == .swift ? ["package", "resolve"]
            : ["generate-lockfile", "--manifest-path", directory.appendingPathComponent(manifestName).path]
        let result = try system.run(tool, arguments, in: directory)
        guard result.status == 0 else {
            throw CLIError("\(tool) \(arguments[0]) exited with status \(result.status): \(result.failure)")
        }
    }
}
