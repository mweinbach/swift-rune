import Foundation
import Rune
import RunePreview

struct InspectCommand {
    typealias Object = [String: Any]
    typealias Forward = (Object) throws -> Object
    static let help = """
    Send JSON-RPC commands to a live Rune inspector.

    Usage
      rune inspect --socket <path> [--compact] <command> [options]

    Commands
      mcp           Serve the stdio MCP adapter
      hello         Query protocol, capabilities, transport and windows
      windows       List windows, revisions and clocks
      tree          Read the element tree
      tree-diff     [--since-revision <n>] [--allow-key <k> ...]
      action        --revision <n> (--node-id <id> | --key <key>) <action> [--custom-id <id>]
      input         <events-json> | --file <path> | --stdin
      snap          <out.png> [--rect X,Y,W,H]
      capture-save  <out.runecap> [--max-bytes <n>] [--build-id <id>] [--allow-key <k> ...]
      wait          [--key <key>] [--text <substring>] [--idle] [--frame <n>] [--timeout <s>]
      clock         [--mode wall|virtual] [--advance <s>]
      call          <method> [<params-json> | --params <json> | --file <path> | --stdin]

    Use --window <key> to select a target. Input, action and clock accept
    --no-await-frame and --timeout <seconds>. Use a Unix path or a local Windows pipe.
    For a forwarded mobile connection, use tcp://127.0.0.1:<port> or tcp://[::1]:<port>.
    """
    enum Source {
        case inline(String)
        case file(String)
        case stdin

        func load(stdin: () throws -> Data) throws -> Any {
            let bytes: Data
            switch self {
            case .inline(let raw): bytes = Data(raw.utf8)
            case .file(let path):
                bytes = try Data(readFileBounded(URL(fileURLWithPath: path), limit: UInt64(InspectCommand.maxPayload)))
            case .stdin: bytes = try stdin()
            }
            guard bytes.count <= InspectCommand.maxPayload else { throw CLIError("inspector JSON payload exceeds 4 MiB") }
            do { return try JSONSerialization.jsonObject(with: bytes, options: .fragmentsAllowed) }
            catch { throw CLIError.usage("invalid inspector JSON: \(error.localizedDescription)") }
        }
    }

    static let maxPayload = 4 * 1024 * 1024
    var socket = ""
    var compact = false
    var command = ""
    var method = ""
    var parameters: Object = [:]
    var source: Source?

    init(_ raw: [String]) throws {
        var args = Arguments(raw)
        var allowKeys: [String] = []
        var output: String?
        let windowCommands = ["tree", "tree-diff", "action", "input", "snap", "capture-save", "wait", "clock"]
        let frameCommands = ["action", "input", "clock"]
        let jsonCommands = ["input", "call"]
        while let (flag, inline) = args.next() {
            func nonempty(_ value: String) throws -> String {
                guard !value.isEmpty else { throw CLIError.usage("\(flag) requires a non-empty value") }
                return value
            }
            func integer(_ value: String) throws -> UInt64 {
                guard let number = UInt64(value) else { throw CLIError.usage("\(flag) requires a non-negative integer") }
                return number
            }
            func seconds(_ value: String, max: Double) throws -> Double {
                guard let number = Double(value), number.isFinite, (0...max).contains(number) else {
                    throw CLIError.usage("\(flag) must be a finite value between 0 and \(max) seconds")
                }
                return number
            }
            switch flag {
            case "-h", "--help": throw CLIHelpRequested()
            case "--socket":
                socket = try args.value(flag, inline)
            case "--compact" where inline == nil:
                compact = true
            case "--window" where windowCommands.contains(command):
                parameters["window"] = try nonempty(args.value(flag, inline))
            case "--await-frame" where frameCommands.contains(command):
                parameters["awaitFrame"] = try args.bool(flag, inline)
            case "--no-await-frame" where inline == nil && frameCommands.contains(command):
                parameters["awaitFrame"] = false
            case "--timeout" where command == "wait" || frameCommands.contains(command):
                parameters["timeout"] = try seconds(args.value(flag, inline), max: RuneInspectionProtocol.maxWaitTimeout)
            case "--allow-key" where command == "tree-diff" || command == "capture-save":
                let names = Arguments.list(try args.value(flag, inline))
                guard !names.isEmpty else { throw CLIError.usage("--allow-key requires at least one non-empty key") }
                allowKeys += names
            case "--since-revision" where command == "tree-diff", "--since" where command == "tree-diff":
                parameters["sinceRevision"] = try integer(args.value(flag, inline))
            case "--revision" where command == "action":
                parameters["revision"] = try integer(args.value(flag, inline))
            case "--node-id" where command == "action":
                guard let id = UInt32(try args.value(flag, inline)), id > 0 else {
                    throw CLIError.usage("--node-id requires a positive integer")
                }
                parameters["nodeId"] = id
            case "--action" where command == "action":
                parameters["action"] = try args.value(flag, inline)
            case "--custom-id" where command == "action":
                parameters["customId"] = try nonempty(args.value(flag, inline))
            case "--key" where command == "action" || command == "wait":
                parameters["key"] = try nonempty(args.value(flag, inline))
            case "--text" where command == "wait":
                parameters["text"] = try nonempty(args.value(flag, inline))
            case "--idle" where command == "wait":
                if try args.bool(flag, inline) { parameters["idle"] = true } else { parameters["idle"] = nil }
            case "--frame" where command == "wait":
                parameters["frame"] = try integer(args.value(flag, inline))
            case "--mode" where command == "clock":
                let mode = try args.value(flag, inline)
                guard ["wall", "virtual"].contains(mode) else { throw CLIError.usage("--mode must be wall or virtual") }
                parameters["mode"] = mode
            case "--advance" where command == "clock":
                parameters["advance"] = try seconds(args.value(flag, inline), max: RuneInspectionProtocol.maxClockAdvance)
            case "--max-bytes" where command == "capture-save":
                parameters["maxBytes"] = try integer(args.value(flag, inline))
            case "--build-id" where command == "capture-save":
                parameters["buildId"] = try args.value(flag, inline)
            case "--rect" where command == "snap":
                let parts = try args.value(flag, inline).split(separator: ",", omittingEmptySubsequences: false)
                let values = parts.compactMap { Float($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                guard parts.count == 4, values.count == 4, values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0 else {
                    throw CLIError.usage("--rect must contain finite X,Y,W,H with positive width and height")
                }
                parameters["rect"] = values.map(Double.init)
            case "--out" where command == "snap" || command == "capture-save":
                guard output == nil else { throw CLIError.usage("multiple output paths") }
                output = try args.value(flag, inline)
            case "--params" where command == "call":
                try setSource(.inline(args.value(flag, inline)))
            case "-f" where jsonCommands.contains(command), "--file" where jsonCommands.contains(command):
                let file = try args.value(flag, inline)
                try setSource(file == "-" ? .stdin : .file(file))
            case "--stdin" where inline == nil && jsonCommands.contains(command):
                try setSource(.stdin)
            default:
                guard !flag.hasPrefix("-") else { throw CLIError.usage("unknown argument for rune inspect \(command): \(flag)") }
                if command.isEmpty {
                    guard windowCommands.contains(flag) || ["mcp", "hello", "windows", "call"].contains(flag) else {
                        throw CLIError.usage("unknown rune inspect command '\(flag)'")
                    }
                    command = flag
                    method = flag == "call" ? "" : flag.replacingOccurrences(of: "-", with: ".")
                } else if command == "call" && method.isEmpty {
                    method = try nonempty(flag)
                } else if jsonCommands.contains(command) {
                    try setSource(.inline(flag))
                } else if ["snap", "capture-save"].contains(command) && output == nil {
                    output = flag
                } else if command == "action" && parameters["action"] == nil {
                    parameters["action"] = flag
                } else {
                    throw CLIError.usage("unexpected argument for rune inspect \(command): \(flag)")
                }
            }
        }

        if command.isEmpty { return }
        guard !socket.isEmpty else { throw CLIError.usage("rune inspect \(command) requires --socket <path>") }
        if !allowKeys.isEmpty { parameters["allowKeys"] = allowKeys }
        switch command {
        case "mcp":
            guard !compact else { throw CLIError.usage("rune inspect mcp does not accept --compact") }
        case "call":
            guard !method.isEmpty else { throw CLIError.usage("rune inspect call requires a method") }
        case "action":
            guard parameters["revision"] != nil, (parameters["nodeId"] == nil) != (parameters["key"] == nil) else {
                throw CLIError.usage("action requires --revision and exactly one of --node-id or --key")
            }
            guard let name = parameters["action"] as? String, RuneInspectionProtocol.actions.contains(name) else {
                throw CLIError.usage("expected one of \(RuneInspectionProtocol.actions.joined(separator: ", "))")
            }
            if name == "custom" && parameters["customId"] == nil { throw CLIError.usage("custom actions require --custom-id") }
        case "input":
            guard source != nil else { throw CLIError.usage("input requires event JSON, --file or --stdin") }
        case "wait":
            guard ["idle", "key", "text", "frame"].contains(where: { parameters[$0] != nil }) else {
                throw CLIError.usage("wait requires a condition, such as --key, --text, --idle or --frame")
            }
        case "clock":
            if parameters["mode"] as? String == "wall" && parameters["advance"] != nil {
                throw CLIError.usage("clock cannot combine --mode wall with --advance")
            }
        case "snap", "capture-save":
            guard let output, !output.isEmpty, !output.utf8.contains(0) else { throw CLIError.usage("missing output path") }
            if command == "capture-save" && (output as NSString).pathExtension.lowercased() != "runecap" {
                throw CLIError.usage("output path must end with the .runecap extension")
            }
            parameters["path"] = URL(fileURLWithPath: output).path
        default: break
        }
    }

    private mutating func setSource(_ next: Source) throws {
        guard source == nil else { throw CLIError.usage("choose only one JSON source for rune inspect \(command)") }
        source = next
    }

    func params(stdin: () throws -> Data) throws -> Object {
        guard let source else { return parameters }
        let value = try source.load(stdin: stdin)
        if command == "call" {
            if value is NSNull { return [:] }
            guard let object = value as? Object else { throw CLIError.usage("call params must be a JSON object or null") }
            return object
        }
        var payload: Object
        if let events = value as? [Any] { payload = ["events": events] }
        else if let event = value as? Object {
            payload = event["events"] != nil || event["event"] != nil ? event : ["events": [event]]
        } else { throw CLIError.usage("input expects a JSON array or object") }
        payload.merge(parameters) { _, override in override }
        return payload
    }

    func run() throws -> String {
        if command.isEmpty { return Self.help }
        let client = InspectClient(path: socket)
        if command == "mcp" {
            try InspectorMCP(client: client).run()
            return ""
        }
        let result = try execute(stdin: {
            var data = Data()
            while let block = try FileHandle.standardInput.read(upToCount: 65536), !block.isEmpty {
                guard block.count <= Self.maxPayload - data.count else { throw CLIError("stdin exceeds 4 MiB") }
                data.append(block)
            }
            return data
        }, forward: client.sendRPC, warning: { RuneCLI.writeLine("rune: warning: " + CLIJSON.terminal($0), to: .standardError) })
        return try CLIJSON.encode(result, pretty: !compact)
    }
}
