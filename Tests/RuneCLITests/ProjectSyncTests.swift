import Foundation
import Testing
@testable import RuneCLI

@Suite("Workspace discovery and dependency pin synchronization")
struct ProjectSyncTests {
    let old = String(repeating: "1", count: 40)
    let current = String(repeating: "a", count: 40)
    let repository = ProjectToolchain.cargo.repository

    @Test func globsTreatDoubleStarAsComponentsAndQuestionAsUnicodeScalar() {
        #expect(ProjectGlob.normalize(#".\foo/test/../lib\./file.rs"#) == "foo/lib/file.rs")
        #expect(ProjectGlob.matches("src/row.rs", pattern: "src/**/*.rs"))
        #expect(ProjectGlob.matches("src/a/ui/views/row.rs", pattern: "src/**/ui/**/*.rs"))
        #expect(ProjectGlob.matches("src/a/b/a/ui/main.rs", pattern: "**/a/**/ui/*"))
        #expect(ProjectGlob.matches("src", pattern: "src/**"))
        #expect(ProjectGlob.matches("src/µ/δ_3.rs", pattern: "src/?/[α-ω]_[0-9].rs"))
        #expect(ProjectGlob.matches("wx/q.swift", pattern: "w[!a-d]/[^é].swift"))
        #expect(ProjectGlob.matches("src/[", pattern: "src/["))
        #expect(ProjectGlob.matches("src/[!", pattern: "src/[!"))
        #expect(!ProjectGlob.matches("src/a/b.rs", pattern: "src/*.rs"))
        #expect(!ProjectGlob.matches("a/b/c/d", pattern: "**/c"))
        #expect(!ProjectGlob.matches("é", pattern: "[!é]"))
        #expect(ProjectGlob.matchesAny("src/ui/row.swift", patterns: ["*.swift", "src/*/*.swift"]))
        #expect(ProjectGlob.matches(String(repeating: "a/", count: 6_000) + "b", pattern: "**/b"))
    }

    @Test func discoveryFallsBackToExplicitMembersAndSkipsExcludedSubtrees() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        for member in ["apps/demo", "apps/old", "vendor/fork", "vendor/kept", "tools/gen",
                       "crates/a", "crates/group/b", "crates/target/c", "crates/.git/hero", "crates/node_modules/c"] {
            try scratch.write("\(member)/Cargo.toml", "[package]\n")
        }
        try scratch.write("apps/notes/blank", "")
        let manifest = try ProjectTOML("""
        [workspace]
        members = ["apps/*", "vendor/*", "vendor/kept", "tools/gen", "crates/**"]
        exclude = ["vendor", "./apps/old/", "tools"]
        """)
        let found = try CargoWorkspace.fallbackMembers(scratch.directory, manifest: manifest)
            .map { String($0.deletingLastPathComponent().path.dropFirst(scratch.directory.path.count + 1)) }
        #expect(found.sorted() == ["apps/demo", "crates/a", "crates/group/b", "tools/gen", "vendor/kept"])
        #expect(throws: CLIError.self) {
            try CargoWorkspace.fallbackMembers(scratch.directory, manifest: ProjectTOML("[workspace]\nmembers = [1]"))
        }
    }

    private func offline(_ scratch: ProjectScratch) -> ProjectEnvironment {
        var system = scratch.environment()
        system.execute = { _ in .init(status: 1, output: "", diagnostic: "offline") }
        return system
    }

    @Test func completeWorkspaceEditRemovesStalePatchesAndKeepsUserChanges() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        let system = offline(scratch)
        try scratch.write("rune/Cargo.toml", """
        [workspace]
        [patch.crates-io]
        wgpu-hal = { path = "vendor/wgpu-hal" }
        winit = { path = "vendor/winit" }
        naga = { path = "vendor/naga" }
        """)
        try scratch.write("app/Cargo.toml", """
        [workspace]
        members = ["apps/*", "crates/*"]
        exclude = ["apps/ignored"]

        [workspace.dependencies]
        rune = { git = "\(repository).git", rev = "\(old)" }
        unrelated = { a.b = 'c', d = 1 }

        # Application-owned path and fork.
        [patch.crates-io]
        wgpu-hal = { git = "\(repository)", rev = "\(old)", version='*', default-features=false }
        accesskit_macos = { git = "\(repository)/", rev = "\(old)" }
        app-owned-sys = { path = "vendor/app-owned-sys" }
        forked-sys = { git = "https://github.com/example/forked-sys", rev = "abc1234" }

        [patch."https://github.com/example/lib"]
        rune = { git = "\(repository)", rev = "\(old)" }
        """)
        try scratch.write("app/apps/demo/Cargo.toml", """
        [dependencies]
        rune = { workspace = true }
        rune-ui = { git = "ssh://git@github.com/anomalyco/rune.git", rev = "\(old)" }
        """)
        try scratch.write("app/crates/shared/Cargo.toml", """
        [target.'cfg(unix)'.build-dependencies]
        rune-core = { git = "\(repository)/", branch = "dev" } # keep
        """)
        try scratch.write("app/apps/ignored/Cargo.toml", """
        [dependencies]
        rune = { git = "\(repository)", rev = "\(old)" }
        """)
        let args = SyncOptions(manifestPath: "app/apps/demo/Cargo.toml", rev: current.uppercased(), runeManifest: "rune")
        let plan = try PinSync.plan(args, using: system)
        #expect(plan.target.revision == current)
        #expect(plan.target.patches == ["naga", "wgpu-hal", "winit"])
        #expect(plan.manifests.count == 3)
        try plan.apply(dryRun: false, noLock: true, using: system)

        let root = try scratch.read("app/Cargo.toml")
        let doc = try ProjectTOML(root)
        #expect(root.contains("# Application-owned path and fork."))
        #expect(root.contains("unrelated = { a.b = 'c', d = 1 }"))
        #expect(root.contains(#"app-owned-sys = { path = "vendor/app-owned-sys" }"#))
        #expect(root.contains(#"forked-sys = { git = "https://github.com/example/forked-sys", rev = "abc1234" }"#))
        let patches = try #require(doc.root.at(["patch", "crates-io"]))
        #expect(patches["accesskit_macos"] == nil)
        #expect(patches["wgpu-hal"]?["version"] == nil)
        #expect(patches["wgpu-hal"]?["default-features"]?.bool == false)
        #expect(patches["naga"]?["rev"]?.string == current)
        #expect(patches["winit"]?["rev"]?.string == current)
        #expect(doc.root.at(["patch", "https://github.com/example/lib", "rune", "rev"])?.string == current)
        for path in ["app/Cargo.toml", "app/apps/demo/Cargo.toml", "app/crates/shared/Cargo.toml"] {
            let manifest = try ProjectTOML.read(scratch.url(path))
            for dep in CargoPins.entries(manifest) where dep.upstream {
                #expect(dep.git == repository)
                #expect(dep.rev == current)
                #expect(dep.spec["branch"] == nil)
            }
        }
        #expect(try scratch.read("app/crates/shared/Cargo.toml").contains("# keep"))
        #expect(try scratch.read("app/apps/ignored/Cargo.toml").contains(old))
        #expect(try scratch.read("app/.rune-pin.json") == RunePin(current, patches: plan.target.patches).render())
        let repeated = try PinSync.plan(args, using: system)
        #expect(repeated.manifests.isEmpty)
        #expect(repeated.pin == nil)
    }

    @Test func metadataIncludesUnlistedLocalMembersAndRefreshDoesNotRegenerateEverything() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        try scratch.write("rune/Cargo.toml", "[workspace]\n")
        try scratch.write("Cargo.toml", "[workspace]\nmembers=['app']\n")
        try scratch.write("app/Cargo.toml", "[dependencies]\nhelper = {path='../helper'}")
        try scratch.write("helper/Cargo.toml", "[dependencies]\nrune={git='\(repository)', tag='v0'}")
        var commands = [[String]](), system = offline(scratch)
        system.execute = { command in
            if command.executable == "git" { return .init(status: 1, output: "", diagnostic: "no git") }
            commands.append(command.arguments)
            if command.arguments.contains("--offline") {
                return .init(status: 0, output: """
                {"workspace_members":["lib","app"],"packages":[
                  {"id":"lib","manifest_path":"helper/Cargo.toml"},
                  {"id":"app","manifest_path":"app/Cargo.toml"},
                  {"id":"unrelated","manifest_path":"elsewhere/Cargo.toml"}]}
                """, diagnostic: "")
            }
            try scratch.write("Cargo.lock", "version = 4\n")
            return .init(status: 0, output: "{}", diagnostic: "warning: stub")
        }
        let options = SyncOptions(rev: current, runeManifest: "rune")
        try PinSync.run(options, using: system)
        #expect(try scratch.read("helper/Cargo.toml").contains(current))
        #expect(try scratch.read("Cargo.lock") == "version = 4\n")
        #expect(commands.map(\.first) == ["metadata", "metadata"])
        #expect(commands[0].contains("--offline"))
        #expect(!commands[1].contains("--offline"))
        #expect(throws: (any Error).self) {
            try CargoWorkspace.metadataMembers("not json", base: scratch.directory)
        }
    }

    @Test func stalePlansAndDryRunsNeverWriteManifestsPinOrLock() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        try scratch.write("rune/Cargo.toml", "[workspace]\n")
        let before = "[workspace]\nmembers=['child']\n[workspace.dependencies]\nrune={git='\(repository)',rev='\(old)'}\n"
        try scratch.write("Cargo.toml", before)
        try scratch.write("child/Cargo.toml", "[dependencies]\nrune={git='\(repository)',rev='\(old)'}\n")
        var messages = [String](), system = offline(scratch)
        system.write = { messages.append($0) }
        let options = SyncOptions(rev: current, runeManifest: "rune", dryRun: true)
        let plan = try PinSync.plan(options, using: system)
        try plan.apply(dryRun: true, noLock: false, using: system)
        #expect(messages.contains("would update child/Cargo.toml"))
        #expect(messages.contains("would write .rune-pin.json"))
        #expect(messages.contains("would refresh Cargo.lock"))
        try scratch.write("child/Cargo.toml", "# concurrent change")
        #expect(throws: CLIError.self) { try plan.apply(dryRun: false, noLock: true, using: system) }
        #expect(try scratch.read("Cargo.toml") == before)
        #expect(try scratch.read("child/Cargo.toml") == "# concurrent change")
        #expect(!ProjectEnvironment.isFile(scratch.url(".rune-pin.json")))
        #expect(!ProjectEnvironment.isFile(scratch.url("Cargo.lock")))
    }

    @Test func invalidRevisionsPathsAndForeignMirrorsAreRejected() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        try scratch.write("rune/Cargo.toml", "[workspace]\n")
        try scratch.write("Cargo.toml", "[dependencies]\nrune={git='https://example.com/fork',rev='\(old)'}\n")
        #expect(throws: CLIError.self) {
            try PinSync.plan(.init(rev: current, runeManifest: "rune"), using: offline(scratch))
        }
        for revision in ["short", String(repeating: "z", count: 40), String(repeating: "0", count: 39)] {
            #expect(throws: CLIError.self) { try PinSources.normalizedRevision(revision) }
        }
        for invalid in [
            "[patch.crates-io]\nnaga = { path = '../vendor/naga' }",
            "[patch]\ncrates-io = 'wrong'",
            "patch = 2"
        ] {
            #expect(throws: CLIError.self) {
                try ManifestRewrite.cargo(invalid, revision: current, requiredPatches: ["naga"], workspaceRoot: true)
            }
        }
    }

    @Test func swiftManifestKeepsAliasesAndResolvesOnlyPinnedSelectors() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        let swift = ProjectToolchain.swift.repository
        try scratch.write("Package.swift", """
        import PackageDescription
        let remote: String = "git@github.com:mweinbach/swift-rune.git"
        let ref = "\(old)"
        let package = Package(
          name: "Demo", dependencies: [
            .package(url: remote, branch: "main"), // keep this
            .package(name: "LocalRune", url: "\(swift)", .revision(ref)),
            .package(url: "https://example.invalid/acme/other", revision: ref),
            .package(path: "../Kit")
          ])
        """)
        var commands = [CLIProcess](), system = scratch.environment()
        system.execute = { command in
            commands.append(command)
            return .init(status: 0, output: "", diagnostic: "")
        }
        try PinSync.run(.init(rev: current), using: system)
        let text = try scratch.read("Package.swift")
        let doc = try SwiftProjectManifest(text)
        #expect(doc.dependencies.filter(\.upstream).map(\.revision) == [current, current])
        #expect(doc.dependencies.last?.path == "../Kit")
        #expect(text.contains("// keep this"))
        #expect(text.contains(#".package(url: "https://example.invalid/acme/other", revision: ref)"#))
        #expect(commands.count == 1)
        #expect(commands.first?.executable == system.swift)
        #expect(commands.first?.arguments == ["package", "resolve"])
        let pin = RunePin(current, patches: [], kind: .swift)
        #expect(try scratch.read(RunePin.filename) == pin.render())
        #expect(try doc.check(resolved: nil, pin: pin).isEmpty)
        let dynamic = try SwiftProjectManifest("""
        let repo = "\(swift)"
          + "-mirror"
        let package = Package(name: "Test", dependencies: [.package(url: repo, revision: "\(current)")])
        """)
        #expect(dynamic.dependencies.first?.source == nil)
        let next = try PinSync.plan(.init(rev: current), using: system)
        #expect(next.manifests.isEmpty)
        #expect(next.pin == nil)
    }

    @Test func selectedHistoricalManifestUsesCommittedForksAndSupportsLocalFilteredFetch() throws {
        let repo = try ProjectScratch(), app = try ProjectScratch()
        defer { repo.remove(); app.remove() }
        try repo.git("init", "-q", "-b", "dev")
        try repo.git("config", "uploadpack.allowFilter", "true")
        func record(_ table: String, parent: String?) throws -> String {
            try repo.write("Cargo.toml", table)
            try repo.git("add", "Cargo.toml")
            let tree = try repo.git("write-tree")
            let rev: String
            if let parent { rev = try repo.git("commit-tree", tree, "-p", parent, "-m", "fixture") }
            else { rev = try repo.git("commit-tree", tree, "-m", "fixture") }
            try repo.git("update-ref", "HEAD", rev)
            return rev
        }
        let before = "[workspace]\n[patch.crates-io]\nold = { path = 'vendor/old' }\n"
        let rev = try record(before, parent: nil)
        let latest = try record("[workspace]\n[patch.crates-io]\nnew = { path = 'vendor/new' }\n", parent: rev)
        try app.write("Cargo.toml", "[dependencies]\nrune={git='\(repository)',rev='\(old)'}\n")
        var system = app.environment()
        system.execute = { cmd in
            if cmd.executable == "git" { return try cmd.capture() }
            return .init(status: 1, output: "", diagnostic: "offline")
        }
        let args = SyncOptions(rev: rev, runeManifest: repo.directory.path)
        let plan = try PinSync.plan(args, using: system)
        #expect(plan.target.patches == ["old"])
        let fromHead = try PinSync.plan(.init(runeManifest: repo.directory.path), using: system)
        #expect(fromHead.target.patches == ["new"])
        #expect(fromHead.target.revision == latest)
        let fetched = try PinSources.fetchManifest(repo.directory.absoluteString, at: rev, using: system)
        #expect(fetched == before)
        #expect(throws: CLIError.self) {
            try PinSync.plan(.init(rev: old, runeManifest: repo.directory.path), using: system)
        }
    }

    @Test func peerCopiesRuneCommitAndOnlyMovesMatchingPeerDependencyOnRequest() throws {
        let peer = try ProjectScratch(), app = try ProjectScratch()
        defer { peer.remove(); app.remove() }
        try peer.git("init", "-q", "-b", "main")
        try peer.git("remote", "add", "origin", "git@github.com:acme/widgets.git")
        try peer.write("Cargo.toml", "[dependencies]\nrune={git='\(repository)',rev='\(current)'}\n")
        try app.write("rune/Cargo.toml", "[workspace]\n")
        try app.write("Cargo.toml", """
        [dependencies]
        rune = { git = "\(repository)", rev = "\(old)" }
        widgets = { git = "https://github.com/acme/widgets.git", branch = "dev" }
        unrelated = { git = "https://github.com/acme/other", branch = "dev" }
        """)
        var system = app.environment()
        system.execute = { cmd in
            if cmd.executable == "git" { return try cmd.capture() }
            return .init(status: 1, output: "", diagnostic: "offline")
        }
        var args = SyncOptions(runeManifest: "rune", fromPeer: peer.directory.path, noLock: true)
        try PinSync.run(args, using: system)
        let first = try ProjectTOML.read(app.url("Cargo.toml")).root
        #expect(first.at(["dependencies", "rune", "rev"])?.string == current)
        #expect(first.at(["dependencies", "widgets", "branch"])?.string == "dev")
        args.peerRev = old
        try PinSync.run(args, using: system)
        let second = try ProjectTOML.read(app.url("Cargo.toml")).root
        #expect(second.at(["dependencies", "widgets", "branch"]) == nil)
        #expect(second.at(["dependencies", "widgets", "rev"])?.string == old)
        #expect(second.at(["dependencies", "unrelated", "branch"])?.string == "dev")
        try peer.write("Cargo.toml", """
        [dev-dependencies]
        first = {git='\(repository)',rev='\(current)'}
        second = {git='\(repository)',rev='\(old)'}
        """)
        #expect(throws: CLIError.self) { try PinSync.plan(args, using: system) }
    }

    @Test func dottedInlineAndOrdinaryDeclarationsCanBeUpdatedRepeatedly() throws {
        for manifest in [
            "dependencies = { a = { git = '\(repository)', tag = 'v2' } }\npatch = {}",
            "dependencies.a.git = '\(repository)'\ndependencies.a.tag = 'v2'\n[patch.crates-io.stale]\ngit = '\(repository)'\n",
            "[dependencies.a]\ngit = '\(repository)'\nbranch = 'dev'\n[patch.crates-io.naga]\ngit='https://example.com'\n",
            "patch = { crates-io = { stale = { git='\(repository)' }, other = { path='.' } } }\n[dependencies]\na = { git='\(repository)' }",
            "[dependencies]\r\na.git = '\(repository)'\r\na.branch = 'dev'\r\n",
        ] {
            let change = try ManifestRewrite.cargo(manifest, revision: current,
                                                   requiredPatches: ["naga"], workspaceRoot: true)
            #expect(change.changed)
            #expect(change.runeDependencies == 1)
            let value = try ProjectTOML(change.text).root
            #expect(value.at(["dependencies", "a", "rev"])?.string == current)
            #expect(value.at(["dependencies", "a", "tag"]) == nil)
            #expect(value.at(["dependencies", "a", "branch"]) == nil)
            #expect(value.at(["patch", "crates-io", "naga", "rev"])?.string == current)
            #expect(value.at(["patch", "crates-io", "stale"]) == nil)
            if manifest.contains("\r\n") { #expect(!change.text.replacingOccurrences(of: "\r\n", with: "").contains("\n")) }
            let second = try ManifestRewrite.cargo(change.text, revision: current, requiredPatches: ["naga"], workspaceRoot: true)
            #expect(!second.changed)
        }
    }
}
