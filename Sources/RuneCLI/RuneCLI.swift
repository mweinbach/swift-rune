import Foundation
import Rune

/// Command failures preserve the exit status used by CI and the editor integrations.
struct CLIError: Error, Equatable, LocalizedError {
    let message: String
    let code: Int32
    let output: String
    var errorDescription: String? { message }

    init(_ message: String, code: Int32 = 1, output: String = "") {
        self.output = output
        self.message = message
        self.code = max(1, min(255, code))
    }

    static func usage(_ message: String) -> Self { Self(message, code: 2) }
}

/// A help flag is meaningful only when the parser reaches it as an option.
/// Values and file names may themselves be "-h" or "--help".
struct CLIHelpRequested: Error {}

@main
enum RuneCLI {
    static let version = RuneInspectionProtocol.runeVersion

    static func main() {
        let tool = URL(fileURLWithPath: CommandLine.arguments[0]).deletingPathExtension().lastPathComponent
        do {
            if tool == "rune-dev-guard" {
                try DevGuardCommand.run(Array(CommandLine.arguments.dropFirst()))
                return
            }
            let response = try run(normalizedArguments(CommandLine.arguments))
            if !response.isEmpty { writeLine(response) }
        } catch {
            if let output = (error as? CLIError)?.output, !output.isEmpty { writeLine(output) }
            let message = (error as? CLIError)?.message ?? error.localizedDescription
            if !message.isEmpty { writeLine(tool == "rune-dev-guard" ? message : "rune: " + message, to: .standardError) }
            exit((error as? CLIError)?.code ?? 1)
        }
    }

    /// Cargo invokes a subcommand as `cargo-rune rune <command>`.
    static func normalizedArguments(_ argv: [String]) -> [String] {
        let tool = argv.first.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        let args = argv.dropFirst()
        if (tool == "cargo-rune" || tool == "swift-rune"), args.first == "rune" {
            return Array(args.dropFirst())
        }
        return Array(args)
    }

    static func writeLine(_ text: String, to stream: FileHandle = .standardOutput) {
        stream.write(Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
    }

    static func run(_ arguments: [String]) throws -> String {
        do {
            return try dispatch(arguments)
        } catch is CLIHelpRequested {
            return try help(arguments.first)
        }
    }

    private static func dispatch(_ arguments: [String]) throws -> String {
        let args = Array(arguments.dropFirst())
        switch arguments.first {
        case nil, "-h", "--help":
            return try help(nil)
        case "help":
            return try help(args.first)
        case "-V", "--version", "version":
            let revision = RuneInspectionProtocol.runeRevision.prefix(12)
            return revision.isEmpty ? "rune \(version)" : "rune \(version) (\(revision))"
        case "new", "dev", "check", "pins", "doctor":
            return try project(arguments[0], args)
        case "android":
            return try AndroidCommand(args).run()
        case "inspect":
            return try InspectCommand(args).run()
        case "capture":
            return try CaptureCommand(args).run()
        case "replay":
            return try ReplayCommand(args).run()
        case "preview":
            return try PreviewCommand(args).run()
        case let name?:
            throw CLIError.usage("unknown command '\(name)'. Run `rune --help` to see available commands.")
        }
    }

    static func project(_ name: String, _ args: [String], using system: ProjectEnvironment = .init()) throws -> String {
        switch try ProjectCommand.parse(name, args) {
        case .new(let options): try ProjectScaffold.run(options, using: system)
        case .dev(let options): try DevCommand(options, using: system).run()
        case .check(let options): try ProjectCheck.run(options, using: system)
        case .pinsSync(let options): try PinSync.run(options, using: system)
        case .doctor(let options): try ProjectDoctor.run(options, using: system)
        case .help(let command): return try help(command)
        }
        return ""
    }

    static func help(_ topic: String?) throws -> String {
        switch topic {
        case "new": return ProjectScaffold.help
        case "dev": return DevCommand.help
        case "check": return ProjectCheck.help
        case "pins": return PinSync.help
        case "doctor": return ProjectDoctor.help
        case "android": return AndroidCommand.help
        case "preview": return PreviewCommand.help
        case "capture": return CaptureCommand.help
        case "inspect": return InspectCommand.help
        case "replay": return ReplayCommand.help
        default:
            return """
            Rune developer tools

            Usage
              rune <command> [options]
              rune help <command>

            Commands
              new       Create a Rune app and headless test using SwiftPM or Cargo
              dev       Watch a Rune app and apply compatible source edits live
              check     Verify Rune dependency pins and check the build
              pins      Synchronize or validate workspace pins
              doctor    Check the toolchain, host and Rune project
              android   Build, sign, install and run Android APKs
              preview   Build or verify an offline story preview bundle
              capture   Inspect, compare, open or save diagnostic captures
              inspect   Query or drive a live --inspect-socket app over JSON-RPC or MCP
              replay    Check a deterministic fixture against its baseline
              help      Show help for a command

            Flags
              -h, --help      Show help
              -V, --version   Show the version and pinned Rune revision
            """
        }
    }
}

/// Accept both --option value and --option=value. A value beginning with a
/// hyphen can still be a file name or a signed number.
struct Arguments {
    private var values: ArraySlice<String>
    init(_ args: [String]) { values = args[...] }
    var rest: [String] { Array(values) }
    var first: String? { values.first }
    mutating func take() -> String? { values.popFirst() }
    mutating func next() -> (name: String, inline: String?)? {
        guard let raw = take() else { return nil }
        guard raw.hasPrefix("--"), let separator = raw.firstIndex(of: "=") else { return (raw, nil) }
        return (String(raw[..<separator]), String(raw[raw.index(after: separator)...]))
    }

    mutating func value(_ name: String, _ inline: String?) throws -> String {
        guard let value = inline ?? take() else { throw CLIError.usage("\(name) requires a value") }
        return value
    }

    mutating func bool(_ name: String, _ inline: String?) throws -> Bool {
        if let inline {
            guard let enabled = Bool(inline) else { throw CLIError.usage("invalid \(name) '\(inline)', expected true or false") }
            return enabled
        }
        if let first, let enabled = Bool(first) {
            _ = take()
            return enabled
        }
        return true
    }

    static func list(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
