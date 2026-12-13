import Foundation

struct CaptureCommand {
    static let help = """
    Inspect, compare, open or save privacy-filtered diagnostic captures.

    Usage
      rune capture inspect <file.runecap> [--json]
      rune capture diff <base.runecap> <other.runecap> [--json]
      rune capture view [--viewer-bin <exe>] [--manifest-path <file>] [--dry-run] [--json] [--] <file.runecap>
      rune capture save --socket <path> --out <file.runecap> [--window <key>] [--max-bytes <size>] [--build-id <id>] [--json]

    The viewer validates the capture before launch. Use --dry-run to see the launch plan.
    A semantic difference returns status 4.
    """

    enum Action: String { case inspect, diff, view, save }
    let action: Action
    var paths: [String] = []
    var viewer: String?
    var manifest: String?
    var dryRun = false
    var json = false
    var socket: String?
    var output: String?
    var window: String?
    var maxBytes: UInt64?
    var buildID: String?

    init(_ input: [String]) throws {
        var args = Arguments(input)
        guard let name = args.take(), name != "-h", name != "--help" else { throw CLIHelpRequested() }
        guard let action = Action(rawValue: name) else {
            throw CLIError.usage("unknown `rune capture` subcommand '\(name)'; expected: inspect, diff, save, view")
        }
        self.action = action
        while let (flag, inline) = args.next() {
            switch flag {
            case "-h": throw CLIHelpRequested()
            case "--help" where inline == nil || action == .view || action == .save: throw CLIHelpRequested()
            case "--json" where inline == nil || action == .save: json = true
            case "--viewer-bin" where action == .view: viewer = try args.value(flag, inline)
            case "--manifest-path" where action == .view: manifest = try args.value(flag, inline)
            case "--dry-run" where inline == nil && action == .view: dryRun = true
            case "--" where action == .view && inline == nil:
                while let path = args.take() { paths.append(path) }
            case "--socket" where action == .save: socket = try args.value(flag, inline)
            case "--out" where action == .save: output = try args.value(flag, inline)
            case "--window" where action == .save: window = try args.value(flag, inline)
            case "--build-id" where action == .save: buildID = try args.value(flag, inline)
            case "--max-bytes" where action == .save:
                let raw = try args.value(flag, inline)
                guard let parsed = UInt(raw) else { throw CLIError.usage("invalid --max-bytes '\(raw)': expected integer") }
                maxBytes = UInt64(parsed)
            default:
                guard action != .save, !flag.hasPrefix("-") else {
                    throw CLIError.usage("unknown argument for `rune capture \(name)`: \(flag)")
                }
                guard paths.count < (action == .diff ? 2 : 1) else {
                    throw CLIError.usage("unexpected extra argument for `rune capture \(name)`: \(flag)")
                }
                paths.append(flag)
            }
        }
        switch action {
        case .save:
            guard socket != nil else { throw CLIError.usage("`rune capture save` requires --socket <path>") }
            guard let output, (output as NSString).pathExtension.lowercased() == "runecap" else {
                throw CLIError.usage("`rune capture save` requires --out <file.runecap>")
            }
        case .diff:
            guard paths.count == 2 else { throw CLIError.usage("`rune capture diff` requires <base.runecap> <other.runecap>") }
        case .inspect, .view:
            guard paths.count == 1 else { throw CLIError.usage("`rune capture \(name)` requires one <file.runecap> path") }
        }
    }

    func run() throws -> String {
        switch action {
        case .inspect: return try CaptureFile(path: paths[0]).inspect(json: json)
        case .diff: return try CaptureFile(path: paths[0]).diff(CaptureFile(path: paths[1]), json: json)
        case .view: return try view(CaptureFile(path: paths[0]))
        case .save: return try save()
        }
    }

    func save() throws -> String {
        guard let socket, let output else { throw CLIError.usage("missing capture destination") }
        var parameters: [String: Any] = ["path": URL(fileURLWithPath: output).path]
        if let window { parameters["window"] = window }
        if let maxBytes { parameters["maxBytes"] = maxBytes }
        if let buildID { parameters["buildId"] = buildID }
        let result = try InspectClient(path: socket).call("capture.save", parameters: parameters)
        if json { return try CLIJSON.encode(result) }
        guard let report = result as? [String: Any] else { throw CLIError("invalid capture.save result") }
        func field(_ key: String) throws -> String { try CLIJSON.encode(report[key] ?? NSNull(), pretty: false) }
        let path = CLIJSON.terminal(report["path"] as? String ?? "")
        return try "Saved .runecap to \(path) (\(field("bytes")) bytes, truncated=\(field("truncated")), frames=\(field("retainedFrames")))"
    }

    func view(_ file: CaptureFile) throws -> String {
        let path = URL(fileURLWithPath: paths[0]).path
        let launcher = try launchPlan(for: path)
        if dryRun {
            if json {
                let plan: [String: Any] = ["program": launcher.executable, "args": launcher.arguments,
                                           "currentDir": CLIJSON.optional(launcher.directory?.path)]
                let report: [String: Any] = [
                    "capturePath": path, "version": file.header.version, "bytes": file.count,
                    "retainedFrames": file.header.frameCount, "privacyStrict": file.header.isPrivacyStrict,
                    "truncated": file.header.isTruncated, "firstBadFrame": CLIJSON.optional(file.firstBadFrame), "launch": plan,
                ]
                return try CLIJSON.encode(report)
            }
            return ([launcher.executable] + launcher.arguments).map(CLIJSON.terminal).joined(separator: " ")
        }
        #if os(macOS) || os(Linux) || os(Windows)
        let child = launcher.process()
        try child.run()
        child.waitUntilExit()
        let code = child.terminationStatus
        guard code == 0 else { throw CLIError("capture viewer exited with status \(code)", code: code) }
        return ""
        #else
        throw CLIError("launching the capture viewer requires a desktop host")
        #endif
    }

    /// Only a user-specified manifest or a workspace containing the running
    /// executable is trusted. Never search the capture's directory for code.
    func launchPlan(for path: String, executable: URL? = Bundle.main.executableURL,
                    environment: [String: String] = ProcessInfo.processInfo.environment) throws -> CLIProcess {
        if let binary = viewer ?? environment["RUNE_CAPTURE_VIEWER"], !binary.isEmpty {
            return CLIProcess(executable: binary, arguments: ["--", path])
        }
        let manager = FileManager.default
        let dir = executable?.resolvingSymlinksInPath().deletingLastPathComponent()
        #if os(Windows)
        let names = ["rune-capture-viewer.exe", "runecap_viewer.exe"]
        #else
        let names = ["rune-capture-viewer", "runecap_viewer"]
        #endif
        if let dir {
            for name in names {
                let url = dir.appendingPathComponent(name)
                var isDir: ObjCBool = false
                if manager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                    return CLIProcess(executable: url.path, arguments: ["--", path])
                }
            }
        }
        var file = manifest.map { URL(fileURLWithPath: $0) }
        var candidate = dir
        while file == nil, let here = candidate {
            if manager.fileExists(atPath: here.appendingPathComponent("Sources/Examples/RuneCaptureViewer/RuneCaptureViewer.swift").path),
               manager.fileExists(atPath: here.appendingPathComponent("Package.swift").path) {
                file = here.appendingPathComponent("Package.swift")
            } else if manager.fileExists(atPath: here.appendingPathComponent("crates/rune/examples/runecap_viewer.rs").path),
                      manager.fileExists(atPath: here.appendingPathComponent("Cargo.toml").path) {
                file = here.appendingPathComponent("Cargo.toml")
            }
            let parent = here.deletingLastPathComponent()
            candidate = parent.path == here.path ? nil : parent
        }
        guard let file else {
            throw CLIError("could not locate rune-capture-viewer. Pass --viewer-bin <path>, set RUNE_CAPTURE_VIEWER, or pass --manifest-path <Package.swift>.")
        }
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: file.path, isDirectory: &isDirectory) && isDirectory.boolValue {
            throw CLIError.usage("--manifest-path must point to a file")
        }
        let root = file.deletingLastPathComponent()
        if file.lastPathComponent == "Package.swift" {
            return CLIProcess(executable: "swift", arguments: ["run", "--package-path", root.path, "rune-capture-viewer", "--", path],
                              directory: root)
        }
        return CLIProcess(executable: "cargo", arguments: ["run", "--manifest-path", file.path, "-p", "rune",
                                                            "--example", "runecap_viewer", "--", "--", path],
                          directory: root)
    }
}
