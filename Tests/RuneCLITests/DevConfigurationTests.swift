import Foundation
import Testing
@testable import RuneCLI

@Suite("Development settings and command construction")
struct DevConfigurationTests {
    @Test func mergeMetadataWorkspaceLocalConfigAndFlags() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("Cargo.toml", """
        [workspace]
        members = ['apps/demo']
        [workspace.package]
        version = '1.4.5'
        [profile.rune-hot]
        inherits = 'dev'
        """)
        try tmp.write("apps/demo/Cargo.toml", """
        [package]
        name = 'demo'
        version.workspace = true
        [features]
        hot = []
        [package.metadata.rune.dev]
        features = ['from-meta']
        patch = ['src/lib.rs']
        bin = 'meta-bin'
        interactive = true
        port = 18001
        """)
        var system = tmp.environment()
        system.environment["RUNE_DEV_JOBS"] = "0"
        system.environment["CARGO_BUILD_JOBS"] = " 3 "
        system.environment["RUNE_DEV_TARGET_DIR"] = "alt"
        let base = DevOptions(manifestPath: "apps/demo/Cargo.toml")
        let first = try DevConfiguration(base, using: system)
        #expect(first.meta.packageSpec == "demo@1.4.5")
        #expect(first.jobs == 3)
        #expect(first.meta.hasHotFeature)
        #expect(first.meta.hasHotProfile)
        #expect(first.targetDir == "alt")
        #expect(first.bin == "meta-bin")
        #expect(first.port == 18001)
        #expect(first.patch == ["src/lib.rs"])
        try tmp.write("rune.toml", "[dev]\npatch = ['src/view.rs']\nport = 18002\nmode = 'restart'\n")
        let second = try DevConfiguration(base, using: system)
        #expect(second.mode == .restart)
        #expect(second.port == 18002)
        #expect(second.bin == "meta-bin")
        #expect(second.interactive == true)
        try tmp.write("apps/demo/rune.toml", "[dev]\npatch=[]\ninteractive=false\n")
        let local = try DevConfiguration(base, using: system)
        #expect(local.patch == [])
        #expect(local.port == 18001)
        #expect(local.interactive == false)
        var flags = base
        flags.bin = "cli-bin"
        flags.port = 18003
        flags.mode = .hot
        flags.interactive = true
        flags.features = ["extra", "extra", "from-meta"]
        flags.patch = ["src/custom/**/*.rs"]
        flags.appArgs = ["--scene", "on"]
        flags.jobs = 12
        flags.targetDir = "override"
        let final = try DevConfiguration(flags, using: system)
        #expect(final.bin == "cli-bin")
        #expect(final.port == 18003)
        #expect(final.mode == .hot)
        #expect(final.jobs == 12)
        #expect(final.targetDir == "override")
        #expect(final.patch == ["src/custom/**/*.rs"])
        #expect(final.features == ["from-meta", "extra"])
        let dx = final.dxArgs(inputTTY: false, outputTTY: false)
        #expect(dx.contains("--hot-patch"))
        #expect(dx.contains("hot,from-meta,extra"))
        #expect(!dx.contains { $0.hasPrefix("--cargo-args=") })
        #expect(dx.contains("--args=--scene on"))
        #expect(final.cargoRunArgs() == [
            "run", "--manifest-path", tmp.url("apps/demo/Cargo.toml").resolvingSymlinksInPath().path, "--package", "demo",
            "--bin", "cli-bin", "--features", "from-meta,extra", "--", "--scene", "on",
        ])
    }

    @Test func metadataSettingsValidateTypesAndRespectExplicitWorkspacePaths() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("workspace/Cargo.toml", "[workspace]\n")
        try tmp.write("app/Cargo.toml", "[package]\nname='demo'\nworkspace='../workspace'\n")
        let options = DevOptions(manifestPath: "app/Cargo.toml")
        let base = try DevConfiguration(options, using: tmp.environment())
        #expect(base.project.workspace.path == tmp.url("workspace").resolvingSymlinksInPath().path)
        #expect(base.meta.packageSpec == "demo")
        #expect(base.port == 18745)
        #expect(base.mode == .auto)
        #expect(base.patch == ["src/view.rs", "src/ui/**/*.rs", "src/main.rs"])
        for setting in ["patch=5", "patch=[true]", "features='x'", "features=['y',1]", "port=0", "port=65536",
                        "port='x'", "mode='invalid'", "mode=6", "interactive='true'", "package=true", "bin=[1]"] {
            try tmp.write("app/rune.toml", "[dev]\n\(setting)")
            #expect(throws: CLIError.self) { try DevConfiguration(options, using: tmp.environment()) }
        }
        #expect(DevConfiguration.defaultJobs([:]) == 2)
        #expect(DevConfiguration.defaultJobs(["RUNE_DEV_JOBS":"-1", "CARGO_BUILD_JOBS":"4"]) == 4)
        #expect(DevConfiguration.defaultJobs(["RUNE_DEV_JOBS":"5", "CARGO_BUILD_JOBS":"4"]) == 5)
    }

    @Test func modeSelectionPreservesEveryArgumentAndPlatformOptIn() throws {
        let path = URL(fileURLWithPath: "/tool/dx")
        let ready = DioxusCLI.ready(path: path, version: "dioxus 0.7.10")
        func pick(_ request: DevMode, windows: Bool = false, hasHot: Bool = true, dx: DioxusCLI? = nil,
                  args: [String] = []) throws -> DevDriver {
            try .select(request, kind: .cargo, windows: windows, supported: hasHot, dx: dx ?? ready, appArgs: args)
        }
        #expect(try pick(.restart) == .restart(reason: nil))
        #expect(try pick(.hot) == .cargoHot(dx: path, windowsOptInNotice: false))
        #expect(try pick(.hot, windows: true) == .cargoHot(dx: path, windowsOptInNotice: true))
        for fallback in [try pick(.auto, windows: true), try pick(.auto, hasHot: false),
                         try pick(.auto, dx: .missing), try pick(.auto, args: ["two words"]),
                         try pick(.auto, dx: .wrongVersion(path: path, version: "deno 1.0"))] {
            if case .restart(.some) = fallback {} else { Issue.record("unexpected \(fallback)") }
        }
        #expect(throws: CLIError.self) { try pick(.hot, hasHot: false) }
        #expect(throws: CLIError.self) { try pick(.hot, dx: .missing) }
        for arg in ["", "two words", "a\nb", "a\tb"] {
            #expect(throws: CLIError.self) { try pick(.hot, args: [arg]) }
        }
        #expect(try DevDriver.select(.auto, kind: .swift, supported: true, appArgs: ["two words"]) == .swiftHot)
        #expect(throws: CLIError.self) { try DevDriver.select(.hot, kind: .swift, supported: false) }
    }

    @Test func driverUsesPosixQuotingAndOnlyEnablesTuiOnTwoTerminals() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("Cargo.toml", "[package]\nname='demo'\n")
        let base = try DevConfiguration(.init(), using: tmp.environment())
        #expect(DevConfiguration.join(["safe", "--opt=2", "", "a b", "o'clock"]) == #"safe --opt=2 '' 'a b' 'o'\''clock'"#)
        for input in [true, false] {
            for output in [true, false] {
                let args = base.dxArgs(inputTTY: input, outputTTY: output)
                let flag = try #require(args.firstIndex(of: "--interactive"))
                #expect(args[flag + 1] == (input && output ? "true" : "false"))
                #expect(base.dxBanner(inputTTY: input, outputTTY: output).contains("non-TTY") == !(input && output))
                #expect(args.contains { $0.hasPrefix(#"--cargo-args=--config 'profile.rune-hot.inherits="dev"'"#) })
            }
        }
        let custom = try DevConfiguration(.init(interactive: false), using: tmp.environment())
        #expect(!custom.dxInteractive(inputTTY: true, outputTTY: true))
        #expect(!custom.dxBanner(inputTTY: false, outputTTY: false).contains("non-TTY"))
    }

    @Test func missingWorkspaceLockfileIsCreatedExactlyOnceAndFailureCodeIsPreserved() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("Cargo.toml", "[package]\nname='demo'\n")
        var system = tmp.environment()
        let config = try DevConfiguration(.init(), using: system)
        var calls = 0
        system.execute = { command in
            #expect(command.arguments == ["generate-lockfile", "--manifest-path", config.project.manifest.path])
            calls += 1
            if calls == 1 { return .init(status: 17, output: "", diagnostic: "fixture error") }
            try tmp.write("Cargo.lock", "version=4")
            return .init(status: 0, output: "", diagnostic: "")
        }
        do {
            _ = try config.ensureWorkspaceLockfile(using: system)
            Issue.record("child failure was ignored")
        } catch let error as CLIError { #expect(error.code == 17) }
        #expect(try config.ensureWorkspaceLockfile(using: system))
        #expect(try !config.ensureWorkspaceLockfile(using: system))
        #expect(calls == 2)
    }
}
