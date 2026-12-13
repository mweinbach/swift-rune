import Foundation
import RuneRef

/// Shared pipeline identity and on-disk envelope from rune-render. Each native
/// backend additionally namespaces its payload format and shader identities.
enum PipelineCache {
    static let magic = Array("RUNEVPC1".utf8)
    static let headerLength = 80
    static let maxBytes = 16 * 1024 * 1024
    static let androidDirectory = "rune-pipeline-cache"
    static let linuxDirectory = "rune/pipeline-cache"
    static let linuxMaxFiles = 8
    static let orphanAge: TimeInterval = 300

    struct KeyInput {
        var vendor: UInt32
        var device: UInt32
        var name: String
        var driver: String
        var driverInfo: String
        var apiVersion: UInt32
        var driverVersion: UInt32
        var pipelineCacheUUID: SIMD16<UInt8>
        var ptrWidth: UInt8 = UInt8(MemoryLayout<Int>.size)
        var shaderFingerprint: String
        var appID: String? = nil
    }

    enum RejectReason: Error, Equatable {
        case tooSmall, badMagic, keyMismatch, emptyPayload, tooLarge, lengthMismatch, checksumMismatch
    }

    struct Payload: Equatable, Sendable {
        let bytes: [UInt8]
        let hash: [UInt8]
    }

    enum PrunePolicy: Sendable {
        case `private`
        case shared(maxBins: Int)
    }

    enum SyncOutcome: Equatable, Sendable {
        case persisted(hash: [UInt8], wroteDisk: Bool)
        case cleared
        case failed
    }

    static func append<T: FixedWidthInteger>(_ field: T, to bytes: inout [UInt8]) {
        withUnsafeBytes(of: field.littleEndian) { bytes.append(contentsOf: $0) }
    }

    static func append(_ field: String, to bytes: inout [UInt8]) {
        append(UInt64(field.utf8.count), to: &bytes)
        bytes.append(contentsOf: field.utf8)
    }

    static func computeKey(_ input: KeyInput) -> [UInt8] {
        var bytes = magic
        append(input.vendor, to: &bytes)
        append(input.device, to: &bytes)
        append(input.name, to: &bytes)
        append(input.driver, to: &bytes)
        append(input.driverInfo, to: &bytes)
        append(input.apiVersion, to: &bytes)
        append(input.driverVersion, to: &bytes)
        withUnsafeBytes(of: input.pipelineCacheUUID) { bytes.append(contentsOf: $0) }
        bytes.append(input.ptrWidth)
        append(input.shaderFingerprint, to: &bytes)
        if let appID = input.appID { append(appID, to: &bytes) }
        return Blake3.hash(bytes)
    }

    static func keyPrefix(_ key: [UInt8]) -> String {
        let hex = Array("0123456789abcdef".utf8)
        return String(decoding: key.prefix(8).flatMap { [hex[Int($0 >> 4)], hex[Int($0 & 15)]] }, as: UTF8.self)
    }

    static func filename(_ key: [UInt8]) -> String { "vk-\(keyPrefix(key)).bin" }

    static func encode(key: [UInt8], payload: [UInt8]) -> [UInt8]? {
        guard key.count == 32, !payload.isEmpty, payload.count <= maxBytes else { return nil }
        return encode(key: key, payload: payload, hash: Blake3.hash(payload))
    }

    static func encode(key: [UInt8], payload: [UInt8], hash: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(headerLength + payload.count)
        bytes.append(contentsOf: magic)
        bytes.append(contentsOf: key)
        append(UInt64(payload.count), to: &bytes)
        bytes.append(contentsOf: hash)
        bytes.append(contentsOf: payload)
        return bytes
    }

    static func decode(_ bytes: [UInt8], expectedKey: [UInt8]) throws(RejectReason) -> Payload {
        guard bytes.count >= headerLength else { throw .tooSmall }
        guard bytes[..<8].elementsEqual(magic) else { throw .badMagic }
        guard bytes[8..<40].elementsEqual(expectedKey) else { throw .keyMismatch }
        let count = bytes.withUnsafeBytes {
            UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 40, as: UInt64.self))
        }
        guard count > 0 else { throw .emptyPayload }
        guard count <= UInt64(maxBytes) else { throw .tooLarge }
        guard Int(count) == bytes.count - headerLength else { throw .lengthMismatch }
        let payload = Array(bytes[headerLength...])
        let hash = Blake3.hash(payload)
        guard bytes[48..<80].elementsEqual(hash) else { throw .checksumMismatch }
        return Payload(bytes: payload, hash: hash)
    }

    static func validatedDirectory(_ path: String?) -> URL? {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func linuxCacheDirectory(xdgCacheHome: String?, home: String?) -> URL? {
        let parent = validatedDirectory(xdgCacheHome)
            ?? validatedDirectory(home)?.appendingPathComponent(".cache", isDirectory: true)
        return parent?.appendingPathComponent(linuxDirectory, isDirectory: true)
    }

    /// Restrict program binaries to a local, absolute per-user directory.
    /// Relative paths, UNC shares, alternate streams and device namespaces
    /// must not redirect driver input onto an external filesystem.
    static func windowsCacheRoot(_ localAppData: String?) -> String? {
        guard let value = localAppData, value.utf8.count > 3, !value.utf8.contains(0) else { return nil }
        let path = value.replacingOccurrences(of: "/", with: "\\")
        guard let drive = path.utf8.first, (65...90).contains(drive) || (97...122).contains(drive),
              path.dropFirst().hasPrefix(":\\") else { return nil }
        let parts = path.dropFirst(3).split(separator: "\\")
        guard !parts.isEmpty, parts.allSatisfy({ part in
            !part.contains(":") && !part.hasSuffix(".") && !part.hasSuffix(" ")
        }) else { return nil }
        return String(path.prefix(3)) + parts.joined(separator: "\\")
    }

    static func appIdentity(executable: String) -> String? {
        executable.isEmpty ? nil : Blake3.hashHex(Array(executable.utf8))
    }

    static func proprietaryNvidia(vendor: UInt32, driver: String, info: String) -> Bool {
        guard vendor == 0x10de else { return false }
        return ![driver, info].contains { field in
            let lower = field.lowercased()
            return lower.contains("nvk") || lower.contains("mesa")
        }
    }

    static func shouldOpen(
        override: String?, apiEnabled: Bool, linuxDesktop: Bool, vendor: UInt32,
        driver: String, info: String, nvidiaGLCache: String?
    ) -> Bool {
        if let forced = GpuStartupPolicy.cacheOverride(override) { return forced }
        guard apiEnabled else { return false }
        if linuxDesktop && proprietaryNvidia(vendor: vendor, driver: driver, info: info) {
            let setting = nvidiaGLCache?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return setting == "0" || setting == "false"
        }
        return true
    }
}
