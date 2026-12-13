import Foundation

/// Direct process launch without interpreting arguments through a shell.
struct CLIProcess {
    var executable: String
    var arguments: [String] = []
    var directory: URL?
    var environment: [String: String]?

    #if os(macOS) || os(Linux) || os(Windows)
    func process() -> Process {
        let command = Process()
        if executable.contains("/") || executable.contains("\\") {
            command.executableURL = URL(fileURLWithPath: executable)
            command.arguments = arguments
        } else {
            #if os(Windows)
            let paths = (environment?["PATH"] ?? ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ";")
            let file = executable.hasSuffix(".exe") ? executable : executable + ".exe"
            command.executableURL = paths.compactMap { component -> URL? in
                let candidate = URL(fileURLWithPath: String(component)).appendingPathComponent(file)
                return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
            }.first ?? URL(fileURLWithPath: file)
            command.arguments = arguments
            #else
            command.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            command.arguments = [executable] + arguments
            #endif
        }
        command.currentDirectoryURL = directory
        command.environment = environment
        return command
    }
    #endif

    /// Consume output while the child runs. A fixed diagnostic tail keeps a failed
    /// export from retaining an arbitrary build log or filling a blocked pipe.
    func output(limit: Int = 65536) throws -> (status: Int32, text: String) {
        #if os(macOS) || os(Linux) || os(Windows)
        let child = process()
        let pipe = Pipe()
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = pipe
        child.standardError = pipe
        try child.run()
        var data = Data()
        while let bytes = try pipe.fileHandleForReading.read(upToCount: 65536), !bytes.isEmpty {
            data.append(bytes)
            if data.count > limit { data.removeFirst(data.count - limit) }
        }
        child.waitUntilExit()
        return (child.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        #else
        throw CLIError("cannot launch \(executable) on this platform")
        #endif
    }

    static func gitRevision(in directory: URL? = nil) -> String? {
        let command = CLIProcess(executable: "git", arguments: ["rev-parse", "HEAD"], directory: directory)
        guard let result = try? command.output(limit: 4096), result.status == 0,
              [40, 64].contains(result.text.utf8.count), result.text.utf8.allSatisfy({
                  (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
              }) else { return nil }
        return result.text
    }
}
