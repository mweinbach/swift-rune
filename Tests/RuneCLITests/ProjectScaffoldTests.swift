import Foundation
import Testing
@testable import RuneCLI

@Suite("Rune app scaffolding")
struct ProjectScaffoldTests {
    @Test func swiftTemplateUsesOneRuntimeAndLiveFactory() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        try scratch.write("Swift Rune/Package.swift", "// swift-tools-version: 6.4\n")
        var calls: [CLIProcess] = []
        var system = scratch.environment()
        system.environment["SWIFT_EXEC"] = "swiftc"
        system.execute = { command in
            calls.append(command)
            return .init(status: 0, output: "", diagnostic: "")
        }
        let options = NewProjectOptions(target: "my-light_switch", runePath: "Swift Rune", noGit: true)
        try ProjectScaffold.run(options, using: system)
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.executable == "swift")
        #expect(call.arguments == ["package", "resolve"])
        #expect(call.directory?.path == scratch.url("my-light_switch").path)
        let manifest = try scratch.read("my-light_switch/Package.swift")
        #expect(manifest.contains(".package(path: \(String(reflecting: scratch.url("Swift Rune").path)))"))
        #expect(manifest.contains("RuneDynamicRuntime"))
        #expect(manifest.contains("RUNE_DEV_HOT"))
        #expect(manifest.contains(".testTarget(name: \"AppTests\""))
        let plugin = try scratch.read("my-light_switch/Sources/App/Plugin.swift")
        #expect(plugin.contains("rune_hot_create_plugin"))
        #expect(plugin.contains("title: \"My Light Switch\""))
        let config = try ProjectTOML.read(scratch.url("my-light_switch/rune.toml"))
        #expect(config.root["dev"]?["patch"]?.strings == ["Sources/App/View.swift", "Sources/App/UI/**/*.swift"])
        #expect(config.root["dev"]?["bin"]?.string == "my-light_switch")
        #expect(try scratch.read("my-light_switch/Sources/App/App.swift").contains(".scene(\"on\")"))
        #expect(try scratch.read("my-light_switch/Tests/AppTests/AppTests.swift").contains("off < mid && mid < on"))
        #expect(try scratch.read("my-light_switch/.gitignore") == "/.build\n")
    }

    @Test func defaultSwiftSourceEscapesTheRevisionAndForkURL() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        var system = scratch.environment()
        system.execute = { command in throw CLIError("unexpected call to \(command.executable)") }
        let options = NewProjectOptions(target: "hello", rev: #"bad"\(trap())"#,
                                        git: "https://example.invalid/Custom.git",
                                        noGit: true, noLockfile: true)
        let project = try ProjectScaffold(options, using: system)
        #expect(project.kind == .swift)
        #expect(project.swiftManifest.contains(#"revision: "bad\"\\(trap())""#))
        #expect(project.swiftManifest.contains(#"package: "custom""#))
    }

    @Test func cargoWorkspaceGetsEveryPatchAndAPinnedHotProfile() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        let system = scratch.environment()
        let revision = String(repeating: "a", count: 40)
        let options = NewProjectOptions(target: "good-app_1", rev: revision, git: "git@github.com:anomalyco/rune.git",
                                        noGit: true, noLockfile: true)
        try ProjectScaffold.run(options, using: system)
        for file in ["Cargo.toml", "rune.toml", "src/main.rs", "src/view.rs", ".gitignore", "README.md"] {
            #expect(ProjectEnvironment.isFile(scratch.url("good-app_1/" + file)))
        }
        let manifest = try ProjectTOML.read(scratch.url("good-app_1/Cargo.toml"))
        #expect(manifest.root["package"]?["name"]?.string == "good-app_1")
        #expect(manifest.root["features"]?["hot"]?.strings == ["rune/hot"])
        #expect(manifest.root.at(["profile", "rune-hot", "package", "png", "opt-level"])?.integer == 3)
        #expect(manifest.root.at(["profile", "rune-hot", "incremental"])?.bool == true)
        #expect(manifest.root.at(["dependencies", "rune", "rev"])?.string == revision)
        #expect(manifest.requiredPatches == ["wgpu-hal", "naga", "winit", "sctk-adwaita", "parley_engine"])
        for name in manifest.requiredPatches {
            #expect(manifest.root.at(["patch", "crates-io", name, "rev"])?.string == revision)
        }
        #expect(try scratch.read("good-app_1/src/main.rs").contains("Good App 1"))
        #expect(try scratch.read("good-app_1/src/view.rs").contains(".checked(s.on)"))
        #expect(throws: CLIError.self) { try ProjectScaffold.run(options, using: system) }
        var force = options
        force.force = true
        try scratch.write("good-app_1/keep", "retained")
        try ProjectScaffold.run(force, using: system)
        #expect(try scratch.read("good-app_1/keep") == "retained")
    }

    @Test func localCargoPatchesAndOptionalBestEffortLock() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        try scratch.write("repo/crates/rune/Cargo.toml", "[package]\nname = 'rune'\n")
        try scratch.write("repo/Cargo.toml", """
        [workspace]
        [patch.crates-io]
        first = { path = 'vendor/first' }
        [patch.crates-io."second.name"]
        path = 'vendor/second.name'
        """)
        var calls = [CLIProcess](), warnings = [String]()
        var system = scratch.environment()
        system.warn = { warnings.append($0) }
        system.environment["CARGO"] = "fixture-cargo"
        system.execute = { command in
            calls.append(command)
            return .init(status: 2, output: "", diagnostic: "simulated registry failure")
        }
        let options = NewProjectOptions(target: "app", runePath: "repo", noGit: true)
        try ProjectScaffold.run(options, using: system)
        #expect(calls.count == 1)
        let command = try #require(calls.first)
        #expect(command.executable == "fixture-cargo")
        #expect(command.arguments == ["generate-lockfile", "--manifest-path", scratch.url("app/Cargo.toml").path])
        #expect(warnings.count == 1 && warnings[0].contains("simulated registry failure"))
        let manifest = try ProjectTOML.read(scratch.url("app/Cargo.toml"))
        #expect(manifest.requiredPatches == ["first", "second.name"])
        #expect(manifest.root.at(["patch", "crates-io", "first", "path"])?.string?.hasSuffix("/repo/vendor/first") == true)
        #expect(ProjectEnvironment.isFile(scratch.url("app/src/view.rs")))
        try ProjectScaffold.run(.init(target: "app2", runePath: "repo", noGit: true, noLockfile: true), using: system)
        #expect(calls.count == 1)
    }

    @Test func gitInitializationRespectsAncestorsAndNameValidation() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        var commands = [CLIProcess]()
        var system = scratch.environment()
        // The OS temporary folder can itself be a checkout.
        let probe = system.hasGitMetadata
        system.hasGitMetadata = { directory in
            directory.path.hasPrefix(scratch.directory.path) && probe(directory)
        }
        system.execute = { command in
            commands.append(command)
            return .init(status: 0, output: "", diagnostic: "")
        }
        let sync = NewProjectOptions(target: "first", rev: "abcdef1", noLockfile: true)
        try ProjectScaffold.run(sync, using: system)
        #expect(commands.count == 1 && commands[0].arguments == ["init", "-q"])
        try scratch.write(".git", "gitdir: fixture")
        try ProjectScaffold.run(.init(target: "nested", rev: "abcdef1", noLockfile: true), using: system)
        #expect(commands.count == 1)
        for name in ["", "1bad", "match", "bad name", "🚨", "bad/name"] {
            #expect(throws: CLIError.self) { try ProjectScaffold.validate(name, kind: .cargo) }
        }
        try ProjectScaffold.validate("good-app_1", kind: .cargo)
        #expect(throws: CLIError.self) {
            try ProjectScaffold.run(.init(target: "app", runePath: "not-a-rune-checkout"), using: system)
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.url("app").path))
    }

    @Test func subcommandPrefix() {
        #expect(RuneCLI.normalizedArguments(["cargo-rune", "rune", "dev", "--port=19000"]) == ["dev", "--port=19000"])
        #expect(RuneCLI.normalizedArguments(["/tools/cargo-rune.exe", "rune", "check"]) == ["check"])
        #expect(RuneCLI.normalizedArguments(["rune", "rune", "new"]) == ["rune", "new"])
    }
}
