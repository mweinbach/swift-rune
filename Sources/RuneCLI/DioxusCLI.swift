import Foundation

/// Detection policy for the Rust app hot-patch driver. Several unrelated
/// tools install a binary called dx, so an automatic match needs both
/// Dioxus identification and a complete version token.
enum DioxusCLI: Equatable {
    case ready(path: URL, version: String)
    case wrongVersion(path: URL, version: String)
    case missing

    static let required = "0.7.10"
    static var installHint: String { "cargo install dioxus-cli --version \(required) --locked" }

    static func isRequiredVersion(_ text: String) -> Bool {
        guard isDioxus(text) else { return false }
        return text.split { c in
            !c.isASCII || !(c.isLetter || c.isNumber || c == ".")
        }.contains { $0 == required || $0.lowercased() == "v" + required }
    }

    static func isDioxus(_ text: String) -> Bool { text.lowercased().contains("dioxus") }

    static func accepts(_ version: String, explicit: Bool, unpinned: Bool) -> Bool {
        if explicit && unpinned { return !version.hasPrefix("failed to execute:") }
        if explicit || unpinned { return isDioxus(version) }
        return isRequiredVersion(version)
    }

    static func unpinned(_ value: String?) -> Bool {
        guard let value else { return false }
        return ["1", "true", "yes", "on"].contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func version(_ file: URL, using system: ProjectEnvironment) -> String {
        do {
            let result = try system.run(file.path, ["--version"])
            for stream in [result.text, result.diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)] {
                if let line = stream.split(whereSeparator: \.isNewline).first { return String(line) }
            }
            return "exit \(result.status)"
        } catch { return "failed to execute: \(error.localizedDescription)" }
    }

    static func candidates(using system: ProjectEnvironment) -> [URL] {
        #if os(Windows)
        let file = "dx.exe", separator: Character = ";"
        #else
        let file = "dx", separator: Character = ":"
        #endif
        let env = system.environment
        var seen = Set<String>(), result = [URL]()
        func append(_ directory: String) {
            let url = system.path(directory).appendingPathComponent(file)
            if seen.insert(url.path).inserted { result.append(url) }
        }
        if let home = env["CARGO_HOME"], !home.isEmpty { append(home + "/bin") }
        if let home = env["HOME"] ?? env["USERPROFILE"], !home.isEmpty { append(home + "/.cargo/bin") }
        if let path = env["PATH"] {
            for component in path.split(separator: separator, omittingEmptySubsequences: false) {
                append(String(component))
            }
        }
        return result
    }

    static func detect(using system: ProjectEnvironment) -> Self {
        let override = system.environment["RUNE_DX"].flatMap { $0.isEmpty ? nil : system.path($0) }
        let relaxed = unpinned(system.environment["RUNE_DX_UNPINNED"])
        var firstRejected: Self?
        let paths = override.map { [$0] } ?? candidates(using: system)
        for file in paths where ProjectEnvironment.isFile(file) {
            let description = version(file, using: system)
            if accepts(description, explicit: override != nil, unpinned: relaxed) {
                return .ready(path: file, version: description)
            }
            if firstRejected == nil { firstRejected = .wrongVersion(path: file, version: description) }
        }
        return firstRejected ?? .missing
    }
}
