import Foundation
import Testing
@testable import Rune

@Suite("Android Keystore credential adapter")
struct AndroidCredentialTests {
    private typealias Key = AndroidCredentialKey

    @Test func unpaddedBase64urlIsCanonical() throws {
        for count in 0...256 {
            let bytes = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 157 &+ count) }
            let encoded = Key.encode(bytes)
            #expect(!encoded.contains("=") && !encoded.contains("/") && !encoded.contains("+"))
            #expect(try Key.decode(encoded) == bytes)
        }
        #expect(Key.encode([0xff, 0xff]) == "__8")
        for malformed in ["A", "YQ==", "YQ=", "YQ\n", "AA+", "AA/", "__9", "YR", "/w", "\0a", "💡"] {
            #expect(throws: CredentialError.self) { try Key.decode(malformed) }
        }
    }

    @Test func storageNamesAndAadPreserveExactBytes() throws {
        let pairs = [("a:b", "c"), ("a", "b:c"), ("a", ""), ("é", "💡"), ("e\u{301}", "💡"), ("💡", "é")]
        var keys = Set<String>(), metadata = Set<[UInt8]>()
        for (service, account) in pairs {
            let key = try Key.storageKey(service, account)
            #expect(keys.insert(key).inserted)
            let names = try Key.names(key)
            #expect(names.service.utf8.elementsEqual(service.utf8))
            #expect(names.account.utf8.elementsEqual(account.utf8))
            #expect(try metadata.insert(Key.aad(service, account)).inserted)
        }
        #expect(try Key.storageKey("demo", "a") == "v1:ZGVtbw:YQ")
        #expect(try Key.aad("demo", "a") == Array("rune:credentials:android:aad:v1\0".utf8)
            + [0, 0, 0, 4] + Array("demo".utf8) + [0, 0, 0, 1, 97])
        for key in ["v1", "v1::", "v1:YQ:YQ:", "v1:YQ:_w", "v1:_w:", "v1:AA:", "v2:YQ:"] {
            #expect(throws: CredentialError.self) { try Key.names(key) }
        }
        let limit = String(repeating: "é", count: 2048)
        try Key.validate(limit)
        #expect(throws: CredentialError.invalid) { try Key.validate(limit + "a") }
        #expect(throws: CredentialError.invalid) { try Key.validate("a\0b") }
        #expect(throws: CredentialError.empty) { try Key.validate("") }
    }

    @Test func errorsAndDeleteStatusRemainTyped() throws {
        #expect(Key.failure("denied:user") == .denied)
        #expect(Key.failure("invalid:argument") == .invalid)
        #expect(Key.failure("failed:provider") == .failed("provider"))
        #expect(Key.failure("failed:") == Key.failure(""))
        #expect(try Key.deleted("ok:1"))
        #expect(try !Key.deleted("ok:0"))
        #expect(throws: CredentialError.self) { try Key.deleted("ok") }
    }

    private final class TestStore: AndroidCredentialOperations {
        var entries: [String: ([UInt8], [UInt8])] = [:]
        var missing: String?
        var extra: [String] = []

        func get(_ key: String, account: String, aad: [UInt8]) throws -> Credential? {
            guard key != missing, let raw = entries[key] else { return nil }
            guard raw.0 == aad else { throw CredentialError.failed("mismatched metadata") }
            return Credential(account: account, secret: raw.1)
        }
        func set(_ key: String, prefix: String?, aad: [UInt8], secret: [UInt8]) {
            if let prefix { _ = delete(prefix, prefix: true) }
            entries[key] = (aad, secret)
        }
        func delete(_ key: String, prefix: Bool) -> Bool {
            let count = entries.count
            entries = entries.filter { prefix ? !$0.key.hasPrefix(key) : $0.key != key }
            return entries.count != count
        }
        func list(_ prefix: String) -> [String] { extra + entries.keys.filter { $0.hasPrefix(prefix) }.sorted(by: >) }
    }

    @Test func serviceReplacementExactWritesConcurrentMissAndValidation() throws {
        let mock = TestStore()
        let store = AndroidCredentialStore(operations: mock)
        try store.write(service: "svc", account: "z", secret: [2], exact: true)
        try store.write(service: "svc", account: "A", secret: [1], exact: true)
        try store.write(service: "svc2", account: "other", secret: [8], exact: true)
        #expect(try store.read(service: "svc", account: nil)?.secret == [1])
        mock.missing = try Key.storageKey("svc", "A")
        #expect(try store.read(service: "svc", account: nil)?.secret == [2])
        mock.extra = [try Key.storageKey("other", "A")]
        #expect(throws: CredentialError.self) { try store.read(service: "svc", account: nil) }
        mock.extra = []
        #expect(throws: CredentialError.empty) { try store.write(service: "svc", account: "", secret: [], exact: true) }
        #expect(throws: CredentialError.invalid) {
            try store.write(service: "svc", account: "X", secret: Array(repeating: 1, count: 65537), exact: true)
        }
        try store.write(service: "svc", account: "", secret: [], exact: false)
        #expect(try store.read(service: "svc", account: nil)?.secret == [])
        #expect(try store.read(service: "svc", account: "z") == nil)
        #expect(try store.delete(service: "svc", account: nil))
        #expect(try !store.delete(service: "svc", account: nil))
        #expect(try store.read(service: "svc2", account: "other")?.secret == [8])
    }
}
