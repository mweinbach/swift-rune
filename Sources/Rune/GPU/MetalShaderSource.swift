import Foundation
import RuneRef

/// Stable identity for a shader checked out on either Unix or Windows.
/// Lone carriage returns are data. Only CRLF pairs change during hashing.
public struct MetalShaderSourceID: Sendable, Equatable, Hashable {
    public let hash: [UInt8]
    public var short: String {
        let alphabet = Array("0123456789abcdef".utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(32)
        for byte in hash.prefix(16) {
            bytes.append(alphabet[Int(byte >> 4)])
            bytes.append(alphabet[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public init(_ source: String) {
        hash = Blake3.hash(Array(Self.normalized(source).utf8))
    }

    static func normalized(_ source: String) -> String {
        guard source.utf8.contains(13) else { return source }
        return source.replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Identifier for the native per-library capture row. Entry point names
    /// may repeat across libraries, so the full input digest comes first.
    func captureKey(entry: String) -> String {
        "k" + Blake3.hashHex(hash + entry.utf8).prefix(32)
    }

    /// These are complete programs assembled by the WebGPU renderer, after
    /// inserting clip and outline definitions. A changed shader takes the
    /// ordinary validation path until the shipped program table is refreshed.
    static let builtins: [String: String] = [
        "90df0b3deaf7edb6c68c2a87c3595388": "frame",
        "95b5d7a2222eb9942692cf3939e066a9": "grade-dual",
        "b74dcfb365b5b3d4a8af3932674f5434": "grade-external",
        "84f1d2a690f1ee7bd8efeb00abcef449": "grade-lut",
        "a868d26c07b8c6fcc0ebc7086e0068fa": "grade-single",
        "3106b6edaa16b0387fd9697ffd490e5e": "outline",
        "71d5e66fff21415bedc5d5bbc68554e2": "webgpu-backdrop",
        "bac3df67d5afa2fd9a4736ef7158f4d7": "webgpu-blur-atlas",
        "f0e08a80271a12992e8edff3e7eeffaf": "webgpu-blur-atlas-composite",
        "40460b3001ae0db94932d9228919dcb7": "webgpu-composite",
        "aa3c4f0be11b22d24ba3cd91ff70168e": "webgpu-gaussian",
        "20bc576b6122c3e7d9bd1efda76bc43c": "webgpu-shadow",
        "63719047f5abde830a7b4993c22ca7f5": "webgpu-shadow-alpha",
        "773ada29a3fe99503a796317cc3da09d": "webgpu-surface",
    ]

    public var builtinName: String? { Self.builtins[short] }

    #if !os(WASI)
    /// Apple precompilation uses separate .metallibs with multiple entry
    /// points. Capture the actual source once even when multiple states use
    /// it. A shader's display name is never used as a path component.
    static func capture(
        source: String, name: String, entry: String, directory: URL
    ) throws {
        let source = normalized(source)
        let digest = Self(source)
        let stem = "m" + digest.short
        let key = digest.captureKey(entry: entry)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let row = ["library": name, "entry": entry, "source": digest.short, "module": stem]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try source.write(to: directory.appendingPathComponent(stem + ".metal"), atomically: true, encoding: .utf8)
        try encoder.encode(row).write(to: directory.appendingPathComponent(key + ".row"), options: .atomic)
        try Data().write(to: directory.appendingPathComponent(digest.short + ".source"), options: .atomic)
    }
    #endif
}
