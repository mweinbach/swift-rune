import Foundation

extension ProjectEnvironment {
    /// Keep release passwords local to apksigner. Neither build scripts nor
    /// commands that run during discovery need signing credentials.
    var androidBuildEnvironment: Self {
        var copy = self
        for name in ["RUNE_ANDROID_STORE_PASS", "RUNE_ANDROID_KEYSTORE_PASS", "RUNE_ANDROID_KEY_PASS", "RUNE_APKSIGNER_KS_PASS", "RUNE_APKSIGNER_KEY_PASS"] {
            copy.environment.removeValue(forKey: name)
        }
        return copy
    }

    @discardableResult
    func androidTool(_ file: URL, _ arguments: [String], setting: [String: String] = [:],
                     label: String? = nil) throws -> String {
        try androidChecked(file.path, arguments, setting: setting, label: label ?? file.lastPathComponent)
    }

    @discardableResult
    func androidChecked(_ executable: String, _ arguments: [String], in directory: URL? = nil,
                        setting: [String: String] = [:], label: String) throws -> String {
        let output: ProjectOutput
        do {
            #if os(Windows)
            // The SDK ships d8, apksigner and NDK compiler drivers as
            // batch files. Expand separately quoted arguments from the
            // environment to avoid reinterpreting Foundation's argv quotes.
            if [".bat", ".cmd"].contains(where: { executable.lowercased().hasSuffix($0) }) {
                let invocation = try Self.androidBatch(executable, arguments)
                output = try run(environment["ComSpec"] ?? "cmd.exe", invocation.arguments, in: directory,
                                 setting: setting.merging(invocation.environment) { _, new in new })
            } else {
                output = try run(executable, arguments, in: directory, setting: setting)
            }
            #else
            output = try run(executable, arguments, in: directory, setting: setting)
            #endif
        } catch { throw CLIError("failed to run `\(label)`: \(error.localizedDescription)") }
        if output.status != 0 {
            var reason = output.failure
            for (key, secret) in setting where key.hasSuffix("_PASS") && !secret.isEmpty {
                reason = reason.replacingOccurrences(of: secret, with: "<redacted>")
            }
            throw CLIError("`\(label)` failed with exit status \(output.status): \(reason)")
        }
        return output.text
    }

    static func androidBatch(_ executable: String, _ arguments: [String]) throws
        -> (arguments: [String], environment: [String: String]) {
        var args = ["/D", "/V:OFF", "/C"], env = [String: String]()
        for (i, token) in ([executable] + arguments).enumerated() {
            guard !token.contains("\""), !token.contains("%"),
                  !token.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw CLIError("unsupported character in Android batch tool path or argument")
            }
            let key = "RUNE_ANDROID_BATCH_ARG_\(i)"
            env[key] = "\"\(token)\""
            args.append("%\(key)%")
        }
        return (args, env)
    }
}
