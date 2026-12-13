import Foundation

/// Standalone editor protocol from tools/rune-dev-guard. This uses the same
/// declaration comparison as a Cargo workspace running under Rune's dev host.
enum DevGuardCommand {
    static let usage = "rune-dev-guard BEFORE.rs AFTER.rs [--crate-dir DIR [--edited FILE]]"

    static func run(_ arguments: [String]) throws {
        guard arguments.count >= 2 else { throw CLIError.usage(usage) }
        let before = URL(fileURLWithPath: arguments[0])
        let after = URL(fileURLWithPath: arguments[1])
        var root: URL?, edited: URL?
        var options = arguments.dropFirst(2).makeIterator()
        while let key = options.next() {
            guard key == "--crate-dir" || key == "--edited" else {
                throw CLIError.usage("unexpected argument: \(key)")
            }
            guard let path = options.next() else { throw CLIError.usage("\(key) requires a path") }
            if key == "--crate-dir" { root = URL(fileURLWithPath: path, isDirectory: true) }
            else { edited = URL(fileURLWithPath: path) }
        }

        // Missing or unreadable crate context requires the guard's conservative
        // single-file rules, including pinning public scalar constants.
        let siblings = root.flatMap { try? siblingSources(in: $0, skipping: edited ?? before) }
        switch try RustLayoutGuard.check(ProjectEnvironment.read(before), ProjectEnvironment.read(after),
                                         siblings: siblings) {
        case .compatible: return
        case .restartNeeded:
            throw CLIError("restart needed: declaration, state schema, signature, startup code or persistent macro changed",
                           code: 3)
        case .syntaxError(let message):
            throw CLIError("edit not ready: \(message)", code: 2)
        }
    }

    private static func siblingSources(in root: URL, skipping file: URL) throws -> [String] {
        let skip = file.standardizedFileURL.resolvingSymlinksInPath().path
        var visited = Set<String>()
        var pending = [root]
        var sources: [String] = []
        while let folder = pending.popLast() {
            guard visited.insert(folder.standardizedFileURL.resolvingSymlinksInPath().path).inserted else { continue }
            let children = try FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: [.isDirectoryKey])
            for child in children {
                switch child.lastPathComponent {
                case "target", ".git", "node_modules": continue
                default: break
                }
                var directory = ObjCBool(false)
                guard FileManager.default.fileExists(atPath: child.path, isDirectory: &directory) else {
                    throw CLIError("unreadable crate path: \(child.path)")
                }
                if directory.boolValue {
                    pending.append(child)
                } else if child.pathExtension == "rs", child.resolvingSymlinksInPath().path != skip {
                    sources.append(try ProjectEnvironment.read(child))
                }
            }
        }
        return sources
    }
}
