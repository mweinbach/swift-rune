import Foundation
import Testing
@testable import RuneCLI

@Suite("Offline manifest and lock verification")
struct ProjectPinTests {
    let rust = ProjectToolchain.cargo.repository
    let swiftURL = ProjectToolchain.swift.repository
    let commit = String(repeating: "a1", count: 20)
    let other = String(repeating: "bc", count: 20)
    let required = ["wgpu-hal", "winit"]

    func manifest(_ revision: String, extra: String = "") throws -> ProjectTOML {
        try ProjectTOML("""
        [dependencies]
        gui = { package = "rune", git = "\(rust).git/", rev = "\(revision)" }
        [patch.crates-io]
        winit = { git = "\(rust)", rev = "\(revision)" }
        wgpu-hal = { git = "\(rust)", rev = "\(revision)" }
        \(extra)
        """)
    }
    func lock(_ extra: String = "") throws -> ProjectTOML {
        try ProjectTOML("""
        version = 4
        [[package]]
        name = "rune"
        version = "0.0.1"
        source = "git+\(rust)?rev=\(commit)#\(commit)"

        [[package]]
        name = "winit"
        version = "0.30.13"
        source = "git+\(rust)?rev=\(commit)#\(commit)"
        \(extra)
        """)
    }
    func published(_ name: String, _ version: String, sparse: Bool = false) -> String {
        let registry = sparse ? "sparse+https://index.crates.io" : "registry+https://github.com/rust-lang/crates.io-index"
        return """
        [[package]]
        name = "\(name)"
        version = "\(version)"
        source = "\(registry)"

        """
    }

    @Test func pinFileUsesCanonicalPatchesAndRejectsUntrustedMetadata() throws {
        let pin = RunePin(commit, patches: ["winit", "wgpu-hal", "winit"])
        let rendered = try pin.render()
        #expect(rendered == """
        {
          "repo": "\(rust)",
          "rev": "\(commit)",
          "required_patches": [
            "wgpu-hal",
            "winit"
          ]
        }

        """)
        #expect(try RunePin.parse(rendered) == pin)
        #expect(try RunePin.parse(RunePin(commit, patches: []).render()).requiredPatches.isEmpty)
        for invalid in ["", "[]", "{}", rendered.replacingOccurrences(of: rust, with: "file:///fork"),
                        rendered.replacingOccurrences(of: commit, with: "abcdef1"),
                        rendered.replacingOccurrences(of: "\"winit\"", with: "false")] {
            #expect(throws: CLIError.self) { try RunePin.parse(invalid) }
        }
        let abbreviated = String(commit.prefix(7)).uppercased()
        #expect(try CargoPins.check(manifest(abbreviated), required: required, lock: lock(), pin: pin).isEmpty)
        #expect(!pin.issues(for: [String(commit.prefix(6))]).isEmpty)
        let moved = try CargoPins.check(manifest(other), required: required, lock: lock(), pin: pin)
        #expect(moved.contains { $0.contains("Cargo.lock") && $0.contains(commit) })
        #expect(moved.contains { $0.contains(".rune-pin.json") && $0.contains("rune pins sync") })
    }

    @Test func registryLeakCheckUnderstandsMajorMinorAndMissingPatchedCopies() throws {
        let data = try manifest(commit)
        for compatible in ["0.30.0", "0.30.13", "0.30.99-alpha.2", "0.30.14+local"] {
            let issues = try CargoPins.check(data, required: required, lock: lock(published("winit", compatible, sparse: true)))
            #expect(issues.count == 1)
            #expect(issues[0].contains("resolves from crates.io"))
        }
        let okay = try lock(published("winit", "0.29.15") + published("winit", "1.0.1") + published("other", "2"))
        #expect(CargoPins.check(data, required: required, lock: okay).isEmpty)
        let absent = try lock(published("wgpu-hal", "76.0.0"))
        #expect(CargoPins.check(data, required: required, lock: absent).contains { $0.contains("wgpu-hal 76.0.0") })
    }

    @Test func aSplitLockMissingPatchAndStaleWasmCLIProduceIndependentIssues() throws {
        let data = try manifest(commit, extra: """
        old = { git = "\(rust)", rev = "\(other)" }
        [target.'cfg(unix)'.dev-dependencies.rune-test]
        git = "\(rust)"
        branch = "dev"
        """)
        let value = try lock("""
        [[package]]
        name = "rune-test"
        source = "git+\(rust)#\(other)"
        """ + "\n" + published("wasm-bindgen", "0.2.115"))
        let issues = CargoPins.check(data, required: required + ["naga"], lock: value, wasmBindgenCLI: "0.2.116")
        for needle in ["Rune git lines differ", "old: Rune no longer", "naga: missing", "target.cfg(unix).dev-dependencies.rune-test: no",
                       "more than one commit", "0.2.116"] {
            #expect(issues.contains { $0.contains(needle) })
        }
    }

    @Test func swiftChecksLiteralAndRawAliasesWithoutRunningPackageCode() throws {
        let doc = try SwiftProjectManifest("""
        let location: String = #"\(swiftURL)"#
        // .package(url: "\(swiftURL)", revision: "stale")
        /* nested /* .package(...) */ block */
        let revision = "\(commit)"
        let text = "sample \\(nested("ignored"))"
        let package = Package(name: "Lights", dependencies: [
            .package(url: location, revision: revision),
            .package(url: "https://example.invalid/test", from: "1.0.0")
        ])
        """)
        let lock = """
        {"version":3,"pins":[{"identity":"swift-rune","location":"\(swiftURL)","state":{"revision":"\(commit)"}}]}
        """
        let pin = RunePin(commit, patches: [], kind: .swift)
        #expect(doc.packageName == "Lights")
        #expect(doc.dependencies.count == 2)
        #expect(try doc.check(resolved: lock, pin: pin).isEmpty)
        let old = lock.replacingOccurrences(of: commit, with: other)
        #expect(try doc.check(resolved: old, pin: pin).contains { $0.contains(other) })
        let v1 = """
        {"version":1,"object":{"pins":[{"repositoryURL":"\(swiftURL)","state":{"revision":"\(commit)"}}]}}
        """
        #expect(try doc.check(resolved: v1, pin: pin).isEmpty)
        #expect(throws: CLIError.self) { try doc.check(resolved: "{}", pin: pin) }
        let dynamic = try SwiftProjectManifest(#".package(url: "https://github.com/mweinbach/swift-rune.git", branch: env)"#)
        #expect(try dynamic.check(resolved: nil, pin: nil).count == 1)
    }

    @Test func commandsReadWorkspacePinsAndOnlyRunTheRequestedTool() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        let document = try manifest(commit)
        let split = String(decoding: document.bytes, as: UTF8.self).components(separatedBy: "[patch.crates-io]")
        try scratch.write("Cargo.toml", "[workspace]\nmembers = ['app']\n[patch.crates-io]" + split[1])
        try scratch.write("app/Cargo.toml", "[package]\nname = 'app'\n" + split[0])
        try scratch.write("app/src/main.rs", "fn main() {}\n")
        try scratch.write(RunePin.filename, RunePin(commit, patches: required).render())
        var system = scratch.environment()
        system.directory = scratch.url("app/src")
        var lines = [String](), invoked = [CLIProcess]()
        system.write = { lines.append($0) }
        system.execute = { command in
            invoked.append(command)
            return .init(status: 43, output: "", diagnostic: "simulated build failure")
        }
        _ = try RuneCLI.project("pins", ["check"], using: system)
        _ = try RuneCLI.project("check", ["--pins-only"], using: system)
        #expect(lines == ["rune check: Rune pins agree", "rune check: Rune pins agree"])
        #expect(invoked.isEmpty)
        #expect(throws: CLIError("", code: 43)) {
            try RuneCLI.project("check", ["--", "--all-features"], using: system)
        }
        #expect(invoked.count == 1)
        #expect(invoked[0].arguments == ["check", "--manifest-path", scratch.url("app/Cargo.toml").path, "--all-features"])
        try scratch.write(RunePin.filename, RunePin(other, patches: required).render())
        #expect(throws: CLIError.self) { try ProjectCheck.run(.init(), using: system) }
        #expect(invoked.count == 1)
    }

    @Test func tomlSupportsDottedKeysArraysUnicodeAndCommentsAndRejectsMalformedInput() throws {
        let text = """
        [workspace]
        members = [
          "crates/*", # inline comment
          'apps/cli',
        ]
        dependencies.rune.git = "\(rust)"
        dependencies.rune.rev = "\(commit)"
        [package.metadata.rune.dev]
        features = ["\\u03B1", "\u{1F4A1}"]
        port = 18_745
        notes = '''
        a # b
        '''
        """
        let doc = try ProjectTOML(text)
        #expect(doc.root["workspace"]?["members"]?.strings == ["crates/*", "apps/cli"])
        #expect(CargoPins.entries(doc).map(\.rev) == [commit])
        let dev = try #require(doc.root.at(["package", "metadata", "rune", "dev"]))
        #expect(dev["port"]?.integer == 18745)
        #expect(dev["features"]?.strings == ["α", "\u{1F4A1}"])
        #expect(dev["notes"]?.string == "a # b\n")
        for broken in ["a =", "[bad", "[a]\n[a]", "x = false\nx = true", "x = {t=1,t=2}",
                       #"x = "bad \q""#, "x = 0b999", "x = [2 3]", "x = 'missing"] {
            #expect(throws: CLIError.self) { try ProjectTOML(broken) }
        }
    }
}
