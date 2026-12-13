import Foundation

/// Reads upstream git `HEAD` metadata and writes `.upstream-sync.json`.
public enum SyncRecorder {
    /// Count the products available to consumers. An executable may have
    /// more than one product name (rune and rune-dev-guard share a target).
    static func productCounts(in manifest: Data) throws -> (libraries: Int, executables: Int) {
        guard let package = try JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              let products = package["products"] as? [[String: Any]] else {
            throw ParityError.invalidArguments("SwiftPM did not report a product list")
        }
        var libraries = 0, executables = 0
        for product in products {
            guard let type = product["type"] as? [String: Any] else {
                throw ParityError.invalidArguments("Missing SwiftPM product type")
            }
            if type.keys.contains("library") { libraries += 1 }
            if type.keys.contains("executable") { executables += 1 }
        }
        return (libraries, executables)
    }

    static func packageProducts(at root: URL) throws -> (libraries: Int, executables: Int) {
        #if os(macOS)
        let executable = "/usr/bin/xcrun"
        let command = ["swift", "package", "dump-package"]
        #else
        let executable = "swift"
        let command = ["package", "dump-package"]
        #endif
        let manifest = try ProcessRunner.runChecked(executable: executable, arguments: command, currentDirectory: root)
        return try productCounts(in: Data(manifest.utf8))
    }

    public static func recordSync(
        upstreamRoot: URL,
        syncURL: URL,
        swiftTargets: Int? = nil,
        swiftExecutables: Int? = nil,
        now: Date = Date()
    ) throws -> UpstreamSyncState {
        guard FileManager.default.fileExists(atPath: upstreamRoot.path) else {
            throw ParityError.fileNotFound(upstreamRoot.path)
        }

        let sha = try ProcessRunner.runChecked(
            executable: "git",
            arguments: ["-C", upstreamRoot.path, "rev-parse", "HEAD"]
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let date = try ProcessRunner.runChecked(
            executable: "git",
            arguments: ["-C", upstreamRoot.path, "show", "-s", "--format=%cI", "HEAD"]
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let subject = try ProcessRunner.runChecked(
            executable: "git",
            arguments: ["-C", upstreamRoot.path, "show", "-s", "--format=%s", "HEAD"]
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let existing = try? ParityMapper.loadSyncState(at: syncURL)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let syncedAt = formatter.string(from: now)

        let state = UpstreamSyncState(
            upstreamRepo: existing?.upstreamRepo ?? "https://github.com/anomalyco/rune",
            syncedCommit: sha,
            syncedCommitDate: date,
            syncedCommitSubject: subject,
            syncedAt: syncedAt,
            swiftTargets: swiftTargets ?? existing?.swiftTargets ?? 0,
            swiftExecutables: swiftExecutables ?? existing?.swiftExecutables ?? 0
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(state)
        data.append(0x0A) // trailing newline

        let parent = syncURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: syncURL, options: .atomic)

        return state
    }
}
