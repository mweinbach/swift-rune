import Foundation

/// A private directory scoped to one child launch. New-generation images
/// cannot collide with another launcher working on the same checkout.
final class DevScratch {
    let directory: URL

    init() throws {
        let manager = FileManager.default
        directory = manager.temporaryDirectory.appendingPathComponent("rune-hot-\(UUID().uuidString)", isDirectory: true)
        #if os(Windows)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        #else
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        #endif
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

/// Run the source parser on a private copy of the exact bytes being
/// classified. An editor may have already started another save by then.
struct DevSyntaxCheck {
    private let system: ProjectEnvironment
    private let scratch: DevScratch
    private let filename: String
    private let tool: String?
    private let arguments: [String]

    init(_ config: DevConfiguration, scratch: DevScratch, using system: ProjectEnvironment) {
        self.system = system
        self.scratch = scratch
        switch config.project.kind {
        case .swift:
            filename = "edit.swift"
            tool = system.swiftCompiler
            arguments = ["-frontend", "-parse"]
        case .cargo:
            filename = "edit.rs"
            let requested = system.environment["RUSTFMT"] ?? "rustfmt"
            tool = try? DevProcess.executable(requested, directory: system.directory, environment: system.environment)
            let project = try? ProjectTOML.read(config.project.manifest)
            let workspace = try? ProjectTOML.read(config.project.workspaceManifest)
            let edition = project?.root["package"]?["edition"]?.string
                ?? workspace?.root["workspace"]?["package"]?["edition"]?.string ?? "2021"
            arguments = ["--edition", edition, "--config", "skip_children=true", "--emit", "stdout"]
        }
    }

    func validate(_ key: String, _ bytes: Data) throws {
        // rustfmt is an optional toolchain component. The built-in parser
        // still enforces the declaration and layout proof without it.
        guard let tool else { return }
        let file = scratch.directory.appendingPathComponent(filename)
        try bytes.write(to: file, options: .atomic)
        let result = try system.run(tool, arguments + [file.path], in: scratch.directory)
        guard result.status == 0 else {
            let reason = result.failure.replacingOccurrences(of: file.path, with: key)
            throw CLIError(reason.isEmpty ? "syntax error" : reason)
        }
    }
}

extension ProjectEnvironment {
    var swiftCompiler: String {
        if let value = environment["SWIFT_EXEC"] ?? environment["SWIFTC"], !value.isEmpty { return value }
        return (try? DevProcess.executable("swiftc", directory: directory, environment: environment)) ?? "swiftc"
    }
}
