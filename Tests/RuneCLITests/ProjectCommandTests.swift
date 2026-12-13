import Foundation
import Testing
import Rune
@testable import RuneCLI

struct ProjectScratch {
    let directory: URL
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rune-project-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    func url(_ relative: String) -> URL { directory.appendingPathComponent(relative) }
    func remove() { try? FileManager.default.removeItem(at: directory) }
    func read(_ name: String) throws -> String { try ProjectEnvironment.read(url(name)) }
    func write(_ name: String, _ content: String) throws {
        let file = url(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ProjectEnvironment.write(content, to: file)
    }

    func environment() -> ProjectEnvironment {
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["GIT_CONFIG_GLOBAL"] = url("empty.gitconfig").path
        env["GIT_CEILING_DIRECTORIES"] = directory.deletingLastPathComponent().path
        env["GIT_AUTHOR_NAME"] = "Rune Test"
        env["GIT_AUTHOR_EMAIL"] = "rune@example.invalid"
        env["GIT_COMMITTER_NAME"] = env["GIT_AUTHOR_NAME"]
        env["GIT_COMMITTER_EMAIL"] = env["GIT_AUTHOR_EMAIL"]
        return ProjectEnvironment(directory: directory, environment: env, write: { _ in }, warn: { _ in })
    }

    @discardableResult func git(_ args: String...) throws -> String {
        let result = try environment().run("git", args)
        guard result.status == 0 else { throw CLIError(result.failure) }
        return result.text
    }
}

@Suite("Project commands and Git revision selection")
struct ProjectCommandTests {
    @Test func helpFollowsCommandParsingAndNeverConsumesAFlagValue() throws {
        #expect(try RuneCLI.run(["capture"]) == CaptureCommand.help)
        #expect(try RuneCLI.run(["inspect", "--socket", "local"]) == InspectCommand.help)
        for topic in ["android", "capture", "inspect", "preview", "replay"] {
            let expected = try RuneCLI.help(topic)
            #expect(try RuneCLI.run([topic, "--help", "--bad"]) == expected)
            #expect(throws: CLIError.self) { try RuneCLI.run([topic, "--bad", "--help"]) }
        }
        #expect(try RuneCLI.run(["capture", "view", "-h"]) == CaptureCommand.help)
        for invocation in [["android"], ["help", "android"], ["android", "build", "-h"], ["android", "run", "--help"]] {
            let help = try RuneCLI.run(invocation)
            #expect(help == AndroidCommand.help)
            for flag in ["rune android build", "rune android run", "--split-per-abi", "--res", "--keystore", "--swift-sdk"] {
                #expect(help.contains(flag))
            }
        }
        #expect(throws: CLIError.self) {
            try RuneCLI.run(["capture", "inspect", "one", "two", "-h"])
        }
        #expect(throws: CLIError.self) {
            try RuneCLI.run(["capture", "save", "--socket", "--help"])
        }
        #expect(throws: CLIError.self) {
            try RuneCLI.run(["replay", "--actual-revisions", "-h"])
        }
        #expect(try CaptureCommand(["view", "--", "--help"]).paths == ["--help"])
        #expect(try CaptureCommand(["view", "--viewer-bin", "-h", "a.runecap"]).viewer == "-h")
    }

    @Test func rootHelpIsIndependentOfExtraFlagsAndVersionMatchesTheInspector() throws {
        let root = try RuneCLI.run([])
        for arguments in [["--help", "dev"], ["-h", "capture"], ["help", "unknown"]] {
            #expect(try RuneCLI.run(arguments) == root)
        }
        #expect(root.contains("--inspect-socket"))
        #expect(root.contains("--version"))
        #expect(try RuneCLI.run(["help", "dev"]) == DevCommand.help)
        for flag in ["--version", "-V", "version"] {
            let actual = try RuneCLI.run([flag])
            let pin = RuneInspectionProtocol.runeRevision.prefix(12)
            #expect(actual == "rune \(RuneInspectionProtocol.runeVersion) (\(pin))")
        }
        #expect(throws: CLIError.usage("unknown command 'nonesuch'. Run `rune --help` to see available commands.")) {
            try RuneCLI.run(["nonesuch"])
        }
    }

    @Test func argumentsAndForwarding() throws {
        #expect(try ProjectCommand.parse("new", ["my-app", "--rev", "abc1234", "--no-git", "--no-lockfile"])
                == .new(.init(target: "my-app", rev: "abc1234", noGit: true, noLockfile: true)))
        #expect(try ProjectCommand.parse("dev", [
            "--port=19000", "--mode", "hot", "--patch", "src/ui/**/*.rs", "-F", "a,b", "--", "--scene", "on",
        ]) == .dev(.init(features: ["a", "b"], patch: ["src/ui/**/*.rs"], port: 19000, mode: .hot, appArgs: ["--scene", "on"])))
        #expect(try ProjectCommand.parse("dev", [
            "-p", "example", "--bin=my-bin", "--features", " a , ,b ", "-F", "c", "-j", "4",
            "--interactive", "false", "--target-dir", "other",
        ]) == .dev(.init(package: "example", bin: "my-bin", features: ["a", "b", "c"], interactive: false, jobs: 4, targetDir: "other")))
        #expect(try ProjectCommand.parse("check", ["--manifest-path=A", "--wasm-bindgen-cli", "B", "--", "--release"])
                == .check(.init(manifestPath: "A", wasmBindgenCLI: "B", buildArgs: ["--release"])))
        #expect(try ProjectCommand.parse("pins", ["check", "--lock", "L"])
                == .check(.init(lockPath: "L", pinsOnly: true)))
        #expect(try ProjectCommand.parse("pins", ["sync", "--dry-run", "--peer-rev=HEAD", "--from-peer", "peer"])
                == .pinsSync(.init(fromPeer: "peer", peerRev: "HEAD", dryRun: true)))
        #expect(try ProjectCommand.parse("doctor", ["--rune-manifest=R"]) == .doctor(.init(runeManifest: "R")))
        #expect(try ProjectCommand.parse("pins", ["--help"]) == .help("pins"))
    }

    @Test func invalidCommandsHaveUsageStatus() {
        for args in [["new", "app", "--path", ".", "--rev", "deadbeef"], ["new"], ["new", "a", "b"],
                     ["dev", "--port", "0"], ["dev", "--port", "65536"], ["dev", "--jobs=0"],
                     ["dev", "--mode", "bogus"], ["dev", "--interactive=maybe"], ["dev", "--no-interactive=false"],
                     ["pins", "sync", "--peer-rev", "unused"], ["pins", "sync", "--from-peer", "a", "--rev", "b"],
                     ["pins", "garbage"], ["check", "--lock"], ["doctor", "--other"], ["unknown"]] {
            do {
                _ = try ProjectCommand.parse(args[0], Array(args.dropFirst()))
                Issue.record("accepted \(args)")
            } catch { #expect((error as? CLIError)?.code == 2) }
        }
    }

    @Test func upstreamURLAndRemoteRefs() {
        for url in ["https://github.com/anomalyco/rune", "https://github.com/anomalyco/rune.git",
                    "https://github.com/anomalyco/rune/", "https://x-access-token:tok@github.com/anomalyco/rune.git",
                    "http://github.com/anomalyco/rune.git", "ssh://git@github.com/anomalyco/rune.git",
                    "git@github.com:anomalyco/rune.git", "git@github.com:ANOMALYCO/RUNE", "git://github.com/anomalyco/rune.git"] {
            #expect(GitRepository.upstream(url, .cargo))
            #expect(GitRepository.same(url, ProjectToolchain.cargo.repository))
        }
        for url in ["https://github.com/someone/rune.git", "https://github.com/anomalyco/rune-fork.git",
                    "https://github.com/anomalyco/rune/extra", "https://evil.example.com/github.com/anomalyco/rune.git",
                    "file:///tmp/cargo/git/db/rune-0123456789abcdef", #"Z:\work\rune"#, ""] {
            #expect(!GitRepository.upstream(url, .cargo))
        }
        #expect(GitRepository.upstream("ssh://git@github.com/mweinbach/swift-rune.git", .swift))
        let remote = """
        1111111111111111111111111111111111111111\trefs/heads/main
        2222222222222222222222222222222222222222\trefs/heads/dev
        3333333333333333333333333333333333333333\trefs/heads/dev-other
        """
        #expect(GitRevision.remoteBranch(remote, branch: "dev") == String(repeating: "2", count: 40))
        #expect(GitRevision.remoteBranch(remote, branch: "missing") == nil)
        var called = false
        var system = ProjectEnvironment(environment: [:]) { _ in } warn: { _ in } execute: { command in
            called = true
            #expect(command.executable == "git")
            #expect(command.arguments.suffix(2) == ["https://example.invalid/fork", "dev"])
            return .init(status: 0, output: remote, diagnostic: "")
        }
        let source = ProjectToolchain.cargo.repository
        #expect(GitRevision.resolve("abc1234", repository: source, kind: .cargo, using: system) == "abc1234")
        #expect(GitRevision.resolve(nil, repository: source, kind: .cargo, using: system) == RuneInspectionProtocol.runeRevision)
        system.environment["RUNE_CLI_REV"] = "eb55b61"
        #expect(GitRevision.resolve(nil, repository: source, kind: .cargo, using: system) == "eb55b61")
        #expect(!called)
        #expect(GitRevision.resolve(nil, repository: "https://example.invalid/fork", kind: .cargo, using: system)
                == String(repeating: "2", count: 40))
        #expect(called)
    }

    @Test func verifiedTrackingBranchExcludesUnpushedAndForkCommits() throws {
        let temp = try ProjectScratch()
        defer { temp.remove() }
        let system = temp.environment()
        try temp.git("init", "-q", "-b", "dev")
        let tree = try temp.git("mktree")
        let base = try temp.git("commit-tree", tree, "-m", "base")
        let local = try temp.git("commit-tree", tree, "-p", base, "-m", "local change")
        try temp.git("update-ref", "HEAD", base)
        try temp.git("remote", "add", "origin", "https://github.com/anomalyco/rune.git")
        try temp.git("update-ref", "refs/remotes/origin/dev", base)
        func lookup() -> GitRevision.Lookup { GitRevision.upstream(temp.directory, kind: .cargo, using: system) }
        #expect(lookup().revision == base)
        try temp.git("update-ref", "HEAD", local)
        #expect(GitRevision.head(temp.directory, using: system) == local)
        #expect(lookup().revision == base)
        #expect(lookup().watchedPaths.contains { $0.lastPathComponent == "HEAD" })
        try temp.git("remote", "set-url", "origin", "https://github.com/fork-user/rune.git")
        try temp.git("update-ref", "refs/remotes/origin/dev", local)
        #expect(lookup().revision == nil)
        try temp.git("remote", "add", "upstream", "git@github.com:anomalyco/rune.git")
        try temp.git("update-ref", "refs/remotes/upstream/dev", base)
        #expect(lookup().revision == base)
        try temp.git("remote", "set-url", "upstream", "file:///tmp/cargo-git-db/rune-0123456789abcdef")
        #expect(lookup().revision == nil)
        #expect(GitRevision.remote(temp.directory.path, branch: "dev", using: system) == local)
    }
}
