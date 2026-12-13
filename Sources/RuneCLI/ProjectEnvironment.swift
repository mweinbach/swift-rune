import Foundation

/// Build tools print warnings and progress on standard error. Keep that
/// stream separate from parseable Git, SwiftPM and Cargo output.
struct ProjectOutput {
    var status: Int32
    var output: String
    var diagnostic: String

    var text: String { output.trimmingCharacters(in: .whitespacesAndNewlines) }
    var failure: String {
        let reason = diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reason.isEmpty { return reason }
        return text.isEmpty ? "exit status \(status)" : text
    }
}

#if os(macOS) || os(Linux) || os(Windows)
private final class DiagnosticTail: @unchecked Sendable {
    private let done = DispatchGroup()
    private var data = Data()

    init(_ pipe: Pipe) {
        done.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { done.leave() }
            let input = pipe.fileHandleForReading
            while let bytes = try? input.read(upToCount: 65_536), !bytes.isEmpty {
                data.append(bytes)
                if data.count > 65_536 { data.removeFirst(data.count - 65_536) }
            }
        }
    }

    func finish() -> String {
        done.wait()
        return String(decoding: data, as: UTF8.self)
    }
}
#endif

extension CLIProcess {
    func capture(limit: Int = 32 * 1_024 * 1_024) throws -> ProjectOutput {
        #if os(macOS) || os(Linux) || os(Windows)
        let command = process()
        let output = Pipe(), diagnostic = Pipe()
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = output
        command.standardError = diagnostic
        try command.run()
        let tail = DiagnosticTail(diagnostic)
        var data = Data(), truncated = false
        do {
            while let part = try output.fileHandleForReading.read(upToCount: 65_536), !part.isEmpty {
                if !truncated && part.count <= limit - data.count { data.append(part) }
                else { truncated = true }
            }
        } catch {
            try? output.fileHandleForReading.close()
            if command.isRunning { command.terminate() }
            command.waitUntilExit()
            throw error
        }
        command.waitUntilExit()
        guard !truncated else { throw CLIError("\(executable) output exceeds \(limit) bytes") }
        return ProjectOutput(status: command.terminationStatus, output: String(decoding: data, as: UTF8.self),
                             diagnostic: tail.finish())
        #else
        throw CLIError("cannot launch \(executable) on this platform")
        #endif
    }
}

struct ProjectEnvironment {
    var directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    var environment = ProcessInfo.processInfo.environment
    var write: (String) -> Void = { RuneCLI.writeLine($0) }
    var warn: (String) -> Void = { RuneCLI.writeLine($0, to: .standardError) }
    var execute: (CLIProcess) throws -> ProjectOutput = { try $0.capture() }
    var hasGitMetadata: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".git").path) }

    var cargo: String { environment["CARGO"] ?? "cargo" }
    // SWIFT_EXEC can name swiftc. SwiftPM commands need the swift driver.
    var swift: String { environment["SWIFT"] ?? "swift" }

    func path(_ value: String, in root: URL? = nil) -> URL {
        let base = root ?? directory
        return URL(fileURLWithPath: value, relativeTo: base.appendingPathComponent("", isDirectory: true))
            .absoluteURL.standardizedFileURL
    }

    func run(_ tool: String, _ arguments: [String], in root: URL? = nil,
             setting extra: [String: String] = [:]) throws -> ProjectOutput {
        let cmd = CLIProcess(executable: tool, arguments: arguments, directory: root ?? directory,
                             environment: environment.merging(extra) { _, value in value })
        return try execute(cmd)
    }

    func git(_ arguments: [String], in root: URL? = nil) -> String? {
        guard let result = try? run("git", arguments, in: root, setting: ["GIT_TERMINAL_PROMPT": "0"]),
              result.status == 0, !result.text.isEmpty else { return nil }
        return result.text
    }

    static func isFile(_ file: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    static func read(_ file: URL) throws -> String {
        do { return try String(contentsOf: file, encoding: .utf8) }
        catch { throw CLIError("failed to read \(file.path): \(error.localizedDescription)") }
    }

    static func write(_ text: String, to file: URL) throws {
        do { try text.write(to: file, atomically: true, encoding: .utf8) }
        catch { throw CLIError("failed to write \(file.path): \(error.localizedDescription)") }
    }
}
