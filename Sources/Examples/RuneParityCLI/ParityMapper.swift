import Foundation
import Rune

/// Helper for running subprocesses (`git`, `cargo`, `xcrun`) and capturing stdout/stderr.
public enum ProcessRunner {
    public struct Output: Sendable, Equatable {
        public var exitCode: Int32
        public var stdout: String
        public var stderr: String
    }

    public static func run(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil
    ) throws -> Output {
        #if os(macOS) || os(Linux) || os(Windows)
        let proc = Process()
        if executable.contains("/") || executable.contains("\\") {
            proc.executableURL = URL(fileURLWithPath: executable)
        } else if let path = RuneExecutableSearch.find(executable) {
            proc.executableURL = URL(fileURLWithPath: path)
        } else {
            throw ParityError.commandFailed(command: executable, exitCode: 127, stderr: "Executable missing from PATH")
        }
        proc.arguments = arguments
        if let dir = currentDirectory {
            proc.currentDirectoryURL = dir
        }

        let outPipe = Pipe()
        // Cargo and SwiftPM can fill stderr before producing any stdout. Spool
        // diagnostics so the child can always write while we drain stdout.
        let diagnosticsURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-parity-\(UUID().uuidString).log")
        try Data().write(to: diagnosticsURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: diagnosticsURL) }
        let diagnostics = try FileHandle(forUpdating: diagnosticsURL)
        defer { try? diagnostics.close() }
        proc.standardOutput = outPipe
        proc.standardError = diagnostics

        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        try diagnostics.seek(toOffset: 0)
        let errData = try diagnostics.readToEnd() ?? Data()

        return Output(
            exitCode: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
        #else
        let cmd = ([executable] + arguments).joined(separator: " ")
        throw ParityError.commandFailed(command: cmd, exitCode: -1, stderr: "Subprocess execution is unavailable on this platform")
        #endif
    }

    public static func runChecked(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil
    ) throws -> String {
        let out = try run(executable: executable, arguments: arguments, currentDirectory: currentDirectory)
        guard out.exitCode == 0 else {
            let cmd = ([executable] + arguments).joined(separator: " ")
            throw ParityError.commandFailed(command: cmd, exitCode: out.exitCode, stderr: out.stderr)
        }
        return out.stdout
    }
}

/// Summary of `pub` Rust symbol counts discovered during `status`.
public struct SymbolSummary: Codable, Sendable, Equatable {
    public var structs: Int
    public var enums: Int
    public var traits: Int
    public var functions: Int
    public var total: Int

    public init(structs: Int, enums: Int, traits: Int, functions: Int) {
        self.structs = structs
        self.enums = enums
        self.traits = traits
        self.functions = functions
        self.total = structs + enums + traits + functions
    }
}

/// Result of `rune-parity status`.
public struct ParityStatusReport: Codable, Sendable, Equatable {
    public var upstreamPath: String
    public var mapPath: String
    public var mappedCrates: Int
    public var mappedThemes: Int
    public var mappedExamples: Int
    public var totalRustFiles: Int
    public var totalWgslFiles: Int
    public var symbolSummary: SymbolSummary
    public var unmappedCrates: [String]
    public var unmappedThemes: [String]
    public var unmappedExamples: [String]
    public var unmappedFiles: [String]
    public var missingSwiftPaths: [String]
    public var passed: Bool

    public init(
        upstreamPath: String,
        mapPath: String,
        mappedCrates: Int,
        mappedThemes: Int,
        mappedExamples: Int,
        totalRustFiles: Int,
        totalWgslFiles: Int,
        symbolSummary: SymbolSummary,
        unmappedCrates: [String],
        unmappedThemes: [String],
        unmappedExamples: [String],
        unmappedFiles: [String],
        missingSwiftPaths: [String],
        passed: Bool
    ) {
        self.upstreamPath = upstreamPath
        self.mapPath = mapPath
        self.mappedCrates = mappedCrates
        self.mappedThemes = mappedThemes
        self.mappedExamples = mappedExamples
        self.totalRustFiles = totalRustFiles
        self.totalWgslFiles = totalWgslFiles
        self.symbolSummary = symbolSummary
        self.unmappedCrates = unmappedCrates
        self.unmappedThemes = unmappedThemes
        self.unmappedExamples = unmappedExamples
        self.unmappedFiles = unmappedFiles
        self.missingSwiftPaths = missingSwiftPaths
        self.passed = passed
    }
}

/// A single changed file from `git diff --name-status` mapped to its Swift target(s).
public struct MappedCommitChange: Codable, Sendable, Equatable {
    public var gitStatus: String
    public var upstreamFile: String
    public var swiftTarget: String?
    public var swiftFiles: [String]
    public var testCommand: String?
    public var mapped: Bool

    public init(
        gitStatus: String,
        upstreamFile: String,
        swiftTarget: String?,
        swiftFiles: [String],
        testCommand: String?,
        mapped: Bool
    ) {
        self.gitStatus = gitStatus
        self.upstreamFile = upstreamFile
        self.swiftTarget = swiftTarget
        self.swiftFiles = swiftFiles
        self.testCommand = testCommand
        self.mapped = mapped
    }
}

/// Result of `rune-parity diff-commits`.
public struct CommitDiffReport: Codable, Sendable, Equatable {
    public var since: String
    public var to: String
    public var commits: [String]
    public var changes: [MappedCommitChange]
    public var affectedTargets: [String]
    public var testCommands: [String]
    public var unmappedChanges: [String]

    public init(
        since: String,
        to: String,
        commits: [String],
        changes: [MappedCommitChange],
        affectedTargets: [String],
        testCommands: [String],
        unmappedChanges: [String]
    ) {
        self.since = since
        self.to = to
        self.commits = commits
        self.changes = changes
        self.affectedTargets = affectedTargets
        self.testCommands = testCommands
        self.unmappedChanges = unmappedChanges
    }
}

/// Loads `upstream-map.json` and `.upstream-sync.json`, runs parity `status` and `diff-commits`.
public enum ParityMapper {
    public static func loadMap(at url: URL) throws -> UpstreamMap {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ParityError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(UpstreamMap.self, from: data)
        } catch {
            throw ParityError.invalidJSON("\(url.path): \(error)")
        }
    }

    public static func loadSyncState(at url: URL) throws -> UpstreamSyncState {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ParityError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(UpstreamSyncState.self, from: data)
        } catch {
            throw ParityError.invalidJSON("\(url.path): \(error)")
        }
    }

    public static func checkStatus(
        upstreamRoot: URL,
        swiftRoot: URL,
        mapURL: URL
    ) throws -> ParityStatusReport {
        let map = try loadMap(at: mapURL)
        let scan = try RustScanner.scanUpstream(at: upstreamRoot)
        let fm = FileManager.default

        let mappedCratePaths = Set(map.crates.map(\.upstreamPath))
        let mappedThemePaths = Set((map.themes ?? []).map(\.upstreamPath))
        let mappedExamplePaths = Set(map.examples.map(\.upstreamPath))

        let unmappedCrates = scan.crates.filter { !mappedCratePaths.contains($0) }
        let unmappedThemes = scan.themes.filter { !mappedThemePaths.contains($0) }
        let unmappedExamples = scan.examples.filter { !mappedExamplePaths.contains($0) }

        let index = ParityIndex(map)
        let missingSwiftPaths = index.swiftPaths.filter {
            !fm.fileExists(atPath: swiftRoot.appendingPathComponent($0).path)
        }
        let allSourceFiles = scan.rustFiles + scan.wgslFiles + (scan.supportingFiles ?? [])
        let unmappedFiles = allSourceFiles.filter { !index.resolve($0).mapped }

        let structs = scan.symbols.filter { $0.kind == .struct }.count
        let enums = scan.symbols.filter { $0.kind == .enum }.count
        let traits = scan.symbols.filter { $0.kind == .trait }.count
        let fns = scan.symbols.filter { $0.kind == .fn }.count
        let summary = SymbolSummary(structs: structs, enums: enums, traits: traits, functions: fns)

        let uniqueMissing = missingSwiftPaths.sorted()
        let uniqueUnmappedFiles = unmappedFiles.sorted()
        let passed = unmappedCrates.isEmpty
            && unmappedThemes.isEmpty
            && unmappedExamples.isEmpty
            && uniqueUnmappedFiles.isEmpty
            && uniqueMissing.isEmpty

        return ParityStatusReport(
            upstreamPath: upstreamRoot.path,
            mapPath: mapURL.path,
            mappedCrates: map.crates.count,
            mappedThemes: map.themes?.count ?? 0,
            mappedExamples: map.examples.count,
            totalRustFiles: scan.rustFiles.count,
            totalWgslFiles: scan.wgslFiles.count,
            symbolSummary: summary,
            unmappedCrates: unmappedCrates,
            unmappedThemes: unmappedThemes,
            unmappedExamples: unmappedExamples,
            unmappedFiles: uniqueUnmappedFiles,
            missingSwiftPaths: uniqueMissing,
            passed: passed
        )
    }

    public static func diffCommits(
        upstreamRoot: URL,
        mapURL: URL,
        syncURL: URL,
        since: String?,
        to: String = "HEAD"
    ) throws -> CommitDiffReport {
        let map = try loadMap(at: mapURL)
        let resolvedSince: String
        if let explicit = since, !explicit.isEmpty {
            resolvedSince = explicit
        } else {
            let syncState = try loadSyncState(at: syncURL)
            resolvedSince = syncState.syncedCommit
        }

        let range = "\(resolvedSince)..\(to)"
        let logOut = try ProcessRunner.runChecked(
            executable: "git",
            arguments: ["-C", upstreamRoot.path, "log", "--oneline", range]
        )
        let commits = logOut
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let diffOut = try ProcessRunner.runChecked(
            executable: "git",
            arguments: ["-C", upstreamRoot.path, "diff", "--name-status", "-z", range]
        )

        var changes: [MappedCommitChange] = []
        var targetSet: Set<String> = []
        var testCmdSet: Set<String> = []
        var unmappedChanges: [String] = []

        let index = ParityIndex(map)
        // -z leaves non-ASCII names and embedded tabs/newlines intact. Renames
        // and copies have a second path, which is the destination to look up.
        var fields = diffOut.split(separator: "\0").makeIterator()
        while let statusField = fields.next(), let firstPath = fields.next() {
            let status = String(statusField)
            let destination = (status.hasPrefix("R") || status.hasPrefix("C")) ? fields.next() : firstPath
            guard let destination else { break }
            let filePath = String(destination)
            let mapped = index.resolve(filePath)
            let test = mapped.tests.map(testCommand)
            changes.append(MappedCommitChange(
                gitStatus: status,
                upstreamFile: filePath,
                swiftTarget: mapped.target,
                swiftFiles: mapped.files,
                testCommand: test,
                mapped: mapped.mapped
            ))

            if let target = mapped.target {
                targetSet.insert(target)
            }
            if let cmd = test {
                testCmdSet.insert(cmd)
            }
            if !mapped.mapped && isTrackableFile(filePath) {
                unmappedChanges.append(filePath)
            }
        }

        return CommitDiffReport(
            since: resolvedSince,
            to: to,
            commits: commits,
            changes: changes,
            affectedTargets: targetSet.sorted(),
            testCommands: testCmdSet.sorted(),
            unmappedChanges: unmappedChanges.sorted()
        )
    }

    /// Maps a single upstream file path to its Swift target, Swift source files, and test command.
    public static func mapUpstreamFile(
        _ filePath: String,
        using map: UpstreamMap
    ) -> (swiftTarget: String?, swiftFiles: [String], testCommand: String?, mapped: Bool) {
        let result = ParityIndex(map).resolve(filePath)
        return (result.target, result.files, result.tests.map(testCommand), result.mapped)
    }

    private static func testCommand(_ target: String) -> String {
        #if os(macOS)
        "xcrun swift test --filter \(target)"
        #else
        "swift test --filter \(target)"
        #endif
    }

    private static func isTrackableFile(_ path: String) -> Bool {
        let lower = path.lowercased()
        return RustScanner.isSourceFile(lower)
            || lower.hasPrefix("crates/")
            || lower.hasPrefix("themes/")
            || lower.hasPrefix("examples/")
    }
}
