import Foundation

/// The native Swift project commands share the Rust CLI's option names.
enum ProjectToolchain: String, Sendable {
    case swift, cargo
    var manifestName: String { self == .swift ? "Package.swift" : "Cargo.toml" }
    var lockName: String { self == .swift ? "Package.resolved" : "Cargo.lock" }
    var buildDirectory: String { self == .swift ? ".build" : "target" }
}

enum DevMode: String, Sendable {
    case auto, hot, restart

    static func parse(_ text: String) throws -> DevMode {
        guard let mode = Self(rawValue: text) else {
            throw CLIError.usage("invalid --mode '\(text)'; expected one of: auto, hot, restart")
        }
        return mode
    }
}

struct NewProjectOptions: Equatable {
    let target: String
    var name: String?
    var rev: String?
    var git: String?
    var runePath: String?
    var toolchain: ProjectToolchain?
    var force = false
    var noGit = false
    var noLockfile = false
}

struct DevOptions: Equatable {
    var manifestPath: String?
    var package: String?
    var bin: String?
    var features = [String]()
    var patch = [String]()
    var port: UInt16?
    var mode: DevMode?
    var interactive: Bool?
    var jobs: Int?
    var targetDir: String?
    var appArgs = [String]()
}

struct CheckOptions: Equatable {
    var manifestPath: String?
    var lockPath: String?
    var runeManifest: String?
    var wasmBindgenCLI: String?
    var pinsOnly = false
    var buildArgs = [String]()
}

struct SyncOptions: Equatable {
    var manifestPath: String?
    var rev: String?
    var runeManifest: String?
    var fromPeer: String?
    var peerRev: String?
    var dryRun = false
    var noLock = false
}

struct DoctorOptions: Equatable {
    var manifestPath: String?
    var runeManifest: String?
}

enum ProjectCommand: Equatable {
    case new(NewProjectOptions)
    case dev(DevOptions)
    case check(CheckOptions)
    case pinsSync(SyncOptions)
    case doctor(DoctorOptions)
    case help(String)

    static func parse(_ command: String, _ args: [String]) throws -> Self {
        var arguments = Arguments(args)
        switch command {
        case "new": return try newProject(&arguments)
        case "dev": return try development(&arguments)
        case "doctor":
            var options = DoctorOptions()
            while let (name, arg) = arguments.next() {
                switch name {
                case "-h", "--help": return .help(command)
                case "--manifest-path": options.manifestPath = try arguments.value(name, arg)
                case "--rune-manifest": options.runeManifest = try arguments.value(name, arg)
                default: throw CLIError.usage("unknown argument for `rune doctor`: \(name)")
                }
            }
            return .doctor(options)
        case "check": return try checkProject(&arguments)
        case "pins":
            switch arguments.take() {
            case nil, "-h", "--help": return .help(command)
            case "check": return try checkProject(&arguments, pinsOnly: true)
            case "sync": return try syncProject(&arguments)
            case let other?:
                throw CLIError.usage("unknown `rune pins` subcommand '\(other)'; expected `sync` or `check`")
            }
        default:
            throw CLIError.usage("unknown command '\(command)'. Run `rune --help` to see available commands.")
        }
    }

    private static func newProject(_ arguments: inout Arguments) throws -> Self {
        var target: String?, name: String?, revision: String?, git: String?, path: String?
        var toolchain: ProjectToolchain?
        var force = false, noGit = false, noLockfile = false
        while let (flag, arg) = arguments.next() {
            switch flag {
            case "-h", "--help": return .help("new")
            case "--name": name = try arguments.value(flag, arg)
            case "--rev": revision = try arguments.value(flag, arg)
            case "--git": git = try arguments.value(flag, arg)
            case "--path": path = try arguments.value(flag, arg)
            case "--force": force = true
            case "--no-git": noGit = true
            case "--no-lockfile": noLockfile = true
            case "--toolchain":
                let value = try arguments.value(flag, arg)
                guard let choice = ProjectToolchain(rawValue: value) else {
                    throw CLIError.usage("invalid --toolchain '\(value)', expected swift or cargo")
                }
                toolchain = choice
            case let flag where flag.hasPrefix("-"):
                throw CLIError.usage("unknown flag for `rune new`: \(flag)")
            default:
                guard target == nil else { throw CLIError.usage("unexpected extra argument for `rune new`: \(flag)") }
                target = flag
            }
        }
        if path != nil && (revision != nil || git != nil) {
            throw CLIError.usage("--path cannot be combined with --rev or --git")
        }
        guard let target else {
            throw CLIError.usage("`rune new` requires a project path or name (for example: `rune new my-app`)")
        }
        return .new(.init(target: target, name: name, rev: revision, git: git, runePath: path,
                          toolchain: toolchain, force: force, noGit: noGit, noLockfile: noLockfile))
    }

    private static func development(_ arguments: inout Arguments) throws -> Self {
        var options = DevOptions()
        while let (flag, arg) = arguments.next() {
            switch flag {
            case "-h", "--help": return .help("dev")
            case "--":
                options.appArgs = arguments.rest
                return .dev(options)
            case "--manifest-path": options.manifestPath = try arguments.value(flag, arg)
            case "-p", "--package": options.package = try arguments.value("--package", arg)
            case "--bin": options.bin = try arguments.value(flag, arg)
            case "-F", "--features": options.features += Arguments.list(try arguments.value("--features", arg))
            case "--patch": options.patch.append(try arguments.value(flag, arg))
            case "--port":
                let value = try arguments.value(flag, arg)
                guard let port = UInt16(value), port > 0 else {
                    throw CLIError.usage("invalid --port '\(value)': expected 1..=65535")
                }
                options.port = port
            case "--mode": options.mode = try DevMode.parse(arguments.value(flag, arg))
            case "--interactive":
                if let arg, Bool(arg) == nil {
                    throw CLIError.usage("invalid --interactive '\(arg)'; expected true or false")
                }
                options.interactive = try arguments.bool(flag, arg)
            case "--no-interactive":
                guard arg == nil else { throw CLIError.usage("--no-interactive does not take a value") }
                options.interactive = false
            case "-j", "--jobs":
                let value = try arguments.value("--jobs", arg)
                guard let jobs = Int(value), jobs > 0 else {
                    throw CLIError.usage("invalid --jobs '\(value)': expected positive integer")
                }
                options.jobs = jobs
            case "--target-dir": options.targetDir = try arguments.value(flag, arg)
            default:
                throw CLIError.usage("unknown argument for `rune dev`: \(flag) (pass app arguments after `--`)")
            }
        }
        return .dev(options)
    }

    private static func checkProject(_ arguments: inout Arguments, pinsOnly: Bool = false) throws -> Self {
        var options = CheckOptions(pinsOnly: pinsOnly)
        while let (flag, arg) = arguments.next() {
            switch flag {
            case "-h", "--help": return .help("check")
            case "--":
                options.buildArgs = arguments.rest
                return .check(options)
            case "--manifest-path": options.manifestPath = try arguments.value(flag, arg)
            case "--lock": options.lockPath = try arguments.value(flag, arg)
            case "--rune-manifest": options.runeManifest = try arguments.value(flag, arg)
            case "--wasm-bindgen-cli": options.wasmBindgenCLI = try arguments.value(flag, arg)
            case "--pins-only": options.pinsOnly = true
            default:
                throw CLIError.usage("unknown argument for `rune check`: \(flag) (pass extra build flags after `--`)")
            }
        }
        return .check(options)
    }

    private static func syncProject(_ arguments: inout Arguments) throws -> Self {
        var options = SyncOptions()
        while let (flag, arg) = arguments.next() {
            switch flag {
            case "-h", "--help": return .help("pins")
            case "--manifest-path": options.manifestPath = try arguments.value(flag, arg)
            case "--rev": options.rev = try arguments.value(flag, arg)
            case "--rune-manifest": options.runeManifest = try arguments.value(flag, arg)
            case "--from-peer": options.fromPeer = try arguments.value(flag, arg)
            case "--peer-rev": options.peerRev = try arguments.value(flag, arg)
            case "--dry-run": options.dryRun = true
            case "--no-lock": options.noLock = true
            default: throw CLIError.usage("unknown argument for `rune pins sync`: \(flag)")
            }
        }
        if options.rev != nil && options.fromPeer != nil {
            throw CLIError.usage("--rev and --from-peer both choose a target revision; pass only one")
        }
        if options.peerRev != nil && options.fromPeer == nil {
            throw CLIError.usage("--peer-rev names a revision for the peer repository and requires --from-peer")
        }
        return .pinsSync(options)
    }
}
