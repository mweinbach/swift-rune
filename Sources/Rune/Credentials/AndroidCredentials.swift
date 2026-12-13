import Foundation
#if os(Android) && canImport(CRuneAndroid)
import CRuneAndroid
#endif

/// Android's preference index is shared with Rune's Kotlin host. Encoded
/// names are case-sensitive and use exact UTF-8 rather than Unicode folding.
enum AndroidCredentialKey {
    static let maxNameBytes = 4096
    static let maxSecretBytes = 64 * 1024
    private static let domain = Array("rune:credentials:android:aad:v1\0".utf8)
    private static let encodingError = CredentialError.failed("malformed credential storage key encoding")

    static func validate(_ name: String, allowEmpty: Bool = false) throws {
        if !allowEmpty && name.isEmpty { throw CredentialError.empty }
        guard !name.utf8.contains(0), name.utf8.count <= maxNameBytes else { throw CredentialError.invalid }
    }

    static func encode(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ encoded: String) throws -> [UInt8] {
        if encoded.isEmpty { return [] }
        let residue = encoded.utf8.count % 4
        guard residue != 1 else { throw encodingError }
        var padded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        if residue > 0 { padded += String(repeating: "=", count: 4 - residue) }
        guard let data = Data(base64Encoded: padded) else { throw encodingError }
        let bytes = Array(data)
        // Reject alternate alphabets, padding, whitespace and non-zero tail bits.
        guard encode(bytes).utf8.elementsEqual(encoded.utf8) else { throw encodingError }
        return bytes
    }

    static func prefix(_ service: String) throws -> String {
        try validate(service)
        return "v1:" + encode(Array(service.utf8)) + ":"
    }

    static func storageKey(_ service: String, _ account: String) throws -> String {
        let servicePrefix = try prefix(service)
        try validate(account, allowEmpty: true)
        return servicePrefix + encode(Array(account.utf8))
    }

    static func names(_ key: String) throws -> (service: String, account: String) {
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw CredentialError.failed("malformed credential storage key") }
        guard parts[0] == "v1" else { throw CredentialError.failed("unsupported credential storage key version") }
        guard let service = String(bytes: try decode(String(parts[1])), encoding: .utf8),
              let account = String(bytes: try decode(String(parts[2])), encoding: .utf8) else {
            throw CredentialError.failed("invalid credential key UTF-8")
        }
        do {
            try validate(service)
            try validate(account, allowEmpty: true)
        } catch {
            throw CredentialError.failed("credential storage key failed name validation")
        }
        return (service, account)
    }

    static func aad(_ service: String, _ account: String) throws -> [UInt8] {
        try validate(service)
        try validate(account, allowEmpty: true)
        var bytes = domain
        for part in [service, account] {
            withUnsafeBytes(of: UInt32(part.utf8.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: part.utf8)
        }
        return bytes
    }

    static func failure(_ status: String) -> CredentialError {
        if status.hasPrefix("denied:") { return .denied }
        if status.hasPrefix("invalid:") { return .invalid }
        if status == "unsupported" { return .unsupported }
        if status.isEmpty || status == "failed:" { return .failed("Android credential store failed") }
        if status.hasPrefix("failed:") { return .failed(String(status.dropFirst("failed:".count))) }
        return .failed("unexpected Android credential status: " + status)
    }

    static func deleted(_ status: String) throws -> Bool {
        switch status {
        case "ok:1": return true
        case "ok:0": return false
        default: throw failure(status)
        }
    }
}

protocol AndroidCredentialOperations {
    func get(_ key: String, account: String, aad: [UInt8]) throws -> Credential?
    func set(_ key: String, prefix: String?, aad: [UInt8], secret: [UInt8]) throws
    func delete(_ key: String, prefix: Bool) throws -> Bool
    func list(_ prefix: String) throws -> [String]
}

struct AndroidCredentialStore<Operations: AndroidCredentialOperations> {
    let operations: Operations
    private typealias Key = AndroidCredentialKey

    func write(service: String, account: String, secret: [UInt8], exact: Bool) throws {
        try Key.validate(service)
        try Key.validate(account, allowEmpty: !exact)
        guard secret.count <= Key.maxSecretBytes else { throw CredentialError.invalid }
        // A service-level write must replace all its accounts in one commit.
        try operations.set(Key.storageKey(service, account), prefix: exact ? nil : Key.prefix(service),
                           aad: Key.aad(service, account), secret: secret)
    }

    func read(service: String, account: String?) throws -> Credential? {
        let prefix = try Key.prefix(service)
        if let account {
            try Key.validate(account)
            return try operations.get(Key.storageKey(service, account), account: account, aad: Key.aad(service, account))
        }
        let entries = try operations.list(prefix).map { key in
            let item = try Key.names(key)
            guard item.service.utf8.elementsEqual(service.utf8) else {
                throw CredentialError.failed("stored credential key does not match requested service")
            }
            return (item.account, key)
        }.sorted { $0.0.utf8.lexicographicallyPrecedes($1.0.utf8) }
        for (name, key) in entries {
            // The earlier account can disappear between list and get.
            if let result = try operations.get(key, account: name, aad: Key.aad(service, name)) { return result }
        }
        return nil
    }

    func delete(service: String, account: String?) throws -> Bool {
        let prefix = try Key.prefix(service)
        if let account {
            try Key.validate(account)
            return try operations.delete(Key.storageKey(service, account), prefix: false)
        }
        return try operations.delete(prefix, prefix: true)
    }
}

#if os(Android) && canImport(CRuneAndroid)
struct AndroidKeystore: AndroidCredentialOperations {
    static var store: AndroidCredentialStore<AndroidKeystore> { .init(operations: AndroidKeystore()) }

    private func request<T>(
        _ command: Int32, _ key: String, prefix: String? = nil, aad: [UInt8] = [], secret: [UInt8] = [],
        body: (String, UnsafeBufferPointer<UInt8>?) throws -> T
    ) throws -> T {
        var output = RuneAndroidCredentialResult()
        defer { rune_android_credential_clear(&output) }
        let result = key.withCString { key in
            (prefix ?? "").withCString { prefix in
                aad.withUnsafeBufferPointer { metadata in
                    secret.withUnsafeBufferPointer { data in
                        rune_android_credential_request(command, key, prefix, metadata.baseAddress,
                            Int32(metadata.count), data.baseAddress, Int32(data.count), &output)
                    }
                }
            }
        }
        if result == 0 { throw CredentialError.unsupported }
        guard result > 0, let tag = output.tag else { throw CredentialError.failed("Android credential bridge failed") }
        return try body(String(cString: tag), output.bytes.map { UnsafeBufferPointer(start: $0, count: Int(output.count)) })
    }

    func get(_ key: String, account: String, aad: [UInt8]) throws -> Credential? {
        try request(0, key, aad: aad) { tag, bytes in
            if tag == "missing" { return nil }
            guard tag == "ok", let bytes else { throw AndroidCredentialKey.failure(tag) }
            return Credential(account: account, copyingSecret: bytes)
        }
    }

    func set(_ key: String, prefix: String?, aad: [UInt8], secret: [UInt8]) throws {
        try request(1, key, prefix: prefix, aad: aad, secret: secret) { tag, _ in
            guard tag == "ok" else { throw AndroidCredentialKey.failure(tag) }
        }
    }

    func delete(_ key: String, prefix: Bool) throws -> Bool {
        try request(prefix ? 3 : 2, key) { tag, _ in try AndroidCredentialKey.deleted(tag) }
    }

    func list(_ prefix: String) throws -> [String] {
        try request(4, prefix) { tag, bytes in
            guard tag == "ok", let bytes, let keys = String(bytes: bytes, encoding: .utf8) else {
                throw AndroidCredentialKey.failure(tag)
            }
            return keys.split(separator: "\n").map(String.init)
        }
    }
}
#endif
