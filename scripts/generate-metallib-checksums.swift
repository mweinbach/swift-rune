// Build from the package root with
// swiftc Sources/Rune/Render/MetallibManifest.swift scripts/generate-metallib-checksums.swift -o /tmp/rune-metallib-check
// /tmp/rune-metallib-check --check Sources/{Rune,RuneLight,RuneFX}/Resources/Metal
import Foundation

@main
struct MetalLibraryChecksums {
    private struct Failure: Error, CustomStringConvertible {
        let description: String

        init(_ message: String) { description = message }
    }

    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        let args = CommandLine.arguments.dropFirst()
        if args.count == 2, args.first == "--flags", let platform = args.last,
           let flags = MetallibManifest.compilerFlags(for: platform) {
            print(flags)
            return
        }
        guard args.count > 1, let command = args.first, ["--write", "--check"].contains(command) else {
            throw Failure("Use --flags <platform> or --check / --write followed by Metal directories")
        }
        for path in args.dropFirst() {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let source = try String(contentsOf: root.appendingPathComponent("manifest.tsv"), encoding: .utf8)
            let manifest = MetallibManifest.parse(source)
            var rows = ["# platform/name\tfnv64(source,flags,binary)"]
            for platform in MetallibManifest.platforms {
                let dir = root.appendingPathComponent(platform)
                let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
                for file in files where file.hasSuffix(".metallib") {
                    let url = dir.appendingPathComponent(file)
                    let name = url.deletingPathExtension().lastPathComponent
                    let bytes = try Data(contentsOf: url)
                    guard let hash = manifest[name],
                          let value = MetallibManifest.checksum(bytes, source: hash, platform: platform) else {
                        throw Failure("Missing source hash or invalid library at \(url.path)")
                    }
                    let hex = String(value, radix: 16)
                    rows.append("\(platform)/\(name)\t\(String(repeating: "0", count: 16 - hex.count))\(hex)")
                }
            }
            guard rows.count > 1 else { throw Failure("No libraries in \(path)") }
            let output = root.appendingPathComponent("binaries.tsv")
            let text = rows.joined(separator: "\n") + "\n"
            if command == "--write" {
                try text.write(to: output, atomically: true, encoding: .utf8)
            } else {
                let actual = try String(contentsOf: output, encoding: .utf8)
                guard actual.replacingOccurrences(of: "\r\n", with: "\n") == text else {
                    throw Failure("Metal library, source revision or compiler flags differ in \(path)")
                }
                print("Verified \(rows.count - 1) libraries in \(path)")
            }
        }
    }
}
