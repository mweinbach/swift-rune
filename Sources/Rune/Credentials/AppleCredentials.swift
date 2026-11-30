import Foundation
#if canImport(Security)
import Security
#endif

// MARK: - Apple Keychain Credentials (`crates/rune/src/credentials/apple.rs`)

/// Keychain status constants matching Security.framework (`OSStatus` / `Int32`).
internal enum AppleKeychainStatus {
    static let success: Int32 = 0
    static let itemNotFound: Int32 = -25300
    static let userCanceled: Int32 = -128
    static let authFailed: Int32 = -25293
    static let interactionNotAllowed: Int32 = -25308
    static let duplicateItem: Int32 = -25299

    static func mapStatus(_ call: String, _ code: Int32) -> Result<Void, CredentialError> {
        switch code {
        case success:
            return .success(())
        case userCanceled, authFailed, interactionNotAllowed:
            return .failure(.denied)
        case duplicateItem:
            return .failure(.failed("\(call) failed (errSecDuplicateItem): the keychain holds several items for this service; delete them first"))
        default:
            return .failure(.failed("\(call) failed (\(code))"))
        }
    }
}

/// Abstract query key tokens matching upstream `apple.rs::Constants` so unit tests can inspect
/// query shape (including macOS `matchLimitAll` vs iOS omission) without touching the real Keychain.
internal enum AppleKeychainKey: String, Sendable, Hashable {
    case itemClass = "class"
    case attrService = "svce"
    case attrAccount = "acct"
    case valueData = "v_Data"
    case returnData = "r_Data"
    case returnAttributes = "r_Attributes"
    case matchLimit = "m_Limit"
}

/// Abstract values used across the testable Keychain seam.
internal enum AppleKeychainValue: Sendable, Equatable {
    case genericPassword
    case string(String)
    case data([UInt8])
    case boolTrue
    case matchLimitOne
    case matchLimitAll
}

/// Returned item attributes & payload from `secItemCopyMatching`.
internal struct AppleKeychainCopyResult: Sendable, Equatable {
    var account: String?
    var secret: [UInt8]?
    var isNullResult: Bool

    init(account: String? = nil, secret: [UInt8]? = nil, isNullResult: Bool = false) {
        self.account = account
        self.secret = secret
        self.isNullResult = isNullResult
    }
}

/// Minimal seam over Security.framework matching upstream `apple.rs::KeychainOps`.
internal protocol AppleKeychainOps {
    /// `true` on macOS (file-based keychain defaults `SecItemDelete` to `kSecMatchLimitOne`;
    /// TN3137), `false` on iOS where `SecItemDelete` already deletes all matches and rejects `kSecMatchLimit`.
    var usesMatchLimitAllOnDelete: Bool { get }

    func secItemUpdate(
        query: [AppleKeychainKey: AppleKeychainValue],
        changes: [AppleKeychainKey: AppleKeychainValue]
    ) -> Int32

    func secItemAdd(attributes: [AppleKeychainKey: AppleKeychainValue]) -> Int32

    func secItemCopyMatching(
        query: [AppleKeychainKey: AppleKeychainValue]
    ) -> (Int32, AppleKeychainCopyResult?)

    func secItemDelete(query: [AppleKeychainKey: AppleKeychainValue]) -> Int32
}

/// Platform-independent implementation of Apple Keychain CRUD over `AppleKeychainOps`.
internal enum AppleKeychainCredentials {
    static func writeWith<Ops: AppleKeychainOps>(
        _ ops: Ops,
        service: String,
        account: String,
        secret: [UInt8]
    ) throws {
        let query: [AppleKeychainKey: AppleKeychainValue] = [
            .itemClass: .genericPassword,
            .attrService: .string(service),
        ]
        let changes: [AppleKeychainKey: AppleKeychainValue] = [
            .attrAccount: .string(account),
            .valueData: .data(secret),
        ]
        let updateCode = ops.secItemUpdate(query: query, changes: changes)
        if updateCode != AppleKeychainStatus.itemNotFound {
            if case .failure(let err) = AppleKeychainStatus.mapStatus("SecItemUpdate", updateCode) {
                throw err
            }
            return
        }
        let attributes: [AppleKeychainKey: AppleKeychainValue] = [
            .itemClass: .genericPassword,
            .attrService: .string(service),
            .attrAccount: .string(account),
            .valueData: .data(secret),
        ]
        let addCode = ops.secItemAdd(attributes: attributes)
        if case .failure(let err) = AppleKeychainStatus.mapStatus("SecItemAdd", addCode) {
            throw err
        }
    }

    static func readWith<Ops: AppleKeychainOps>(
        _ ops: Ops,
        service: String
    ) throws -> Credential? {
        let query: [AppleKeychainKey: AppleKeychainValue] = [
            .itemClass: .genericPassword,
            .attrService: .string(service),
            .returnData: .boolTrue,
            .returnAttributes: .boolTrue,
            .matchLimit: .matchLimitOne,
        ]
        let (code, result) = ops.secItemCopyMatching(query: query)
        if code == AppleKeychainStatus.itemNotFound {
            return nil
        }
        if case .failure(let err) = AppleKeychainStatus.mapStatus("SecItemCopyMatching", code) {
            throw err
        }
        guard let result, !result.isNullResult else {
            return nil
        }
        return Credential(account: result.account ?? "", secret: result.secret ?? [])
    }

    static func deleteWith<Ops: AppleKeychainOps>(
        _ ops: Ops,
        service: String
    ) throws {
        var query: [AppleKeychainKey: AppleKeychainValue] = [
            .itemClass: .genericPassword,
            .attrService: .string(service),
        ]
        if ops.usesMatchLimitAllOnDelete {
            query[.matchLimit] = .matchLimitAll
        }
        let code = ops.secItemDelete(query: query)
        if code == AppleKeychainStatus.itemNotFound {
            return
        }
        if case .failure(let err) = AppleKeychainStatus.mapStatus("SecItemDelete", code) {
            throw err
        }
    }

    #if canImport(Security)
    static func write(service: String, account: String, secret: [UInt8]) throws {
        try writeWith(RealAppleKeychainOps(), service: service, account: account, secret: secret)
    }

    static func read(service: String) throws -> Credential? {
        try readWith(RealAppleKeychainOps(), service: service)
    }

    static func delete(service: String) throws {
        try deleteWith(RealAppleKeychainOps(), service: service)
    }
    #endif
}

#if canImport(Security)
/// Live `Security.framework` implementation of `AppleKeychainOps`.
private struct RealAppleKeychainOps: AppleKeychainOps {
    var usesMatchLimitAllOnDelete: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private func buildCFDictionary(_ dict: [AppleKeychainKey: AppleKeychainValue]) -> CFDictionary {
        var raw: [CFString: Any] = [:]
        raw.reserveCapacity(dict.count)
        for (k, v) in dict {
            let cfKey: CFString
            switch k {
            case .itemClass: cfKey = kSecClass
            case .attrService: cfKey = kSecAttrService
            case .attrAccount: cfKey = kSecAttrAccount
            case .valueData: cfKey = kSecValueData
            case .returnData: cfKey = kSecReturnData
            case .returnAttributes: cfKey = kSecReturnAttributes
            case .matchLimit: cfKey = kSecMatchLimit
            }
            let cfVal: Any
            switch v {
            case .genericPassword: cfVal = kSecClassGenericPassword
            case .string(let s): cfVal = s as CFString
            case .data(let bytes): cfVal = Data(bytes) as CFData
            case .boolTrue: cfVal = kCFBooleanTrue as Any
            case .matchLimitOne: cfVal = kSecMatchLimitOne
            case .matchLimitAll: cfVal = kSecMatchLimitAll
            }
            raw[cfKey] = cfVal
        }
        return raw as CFDictionary
    }

    func secItemUpdate(
        query: [AppleKeychainKey: AppleKeychainValue],
        changes: [AppleKeychainKey: AppleKeychainValue]
    ) -> Int32 {
        SecItemUpdate(buildCFDictionary(query), buildCFDictionary(changes))
    }

    func secItemAdd(attributes: [AppleKeychainKey: AppleKeychainValue]) -> Int32 {
        SecItemAdd(buildCFDictionary(attributes), nil)
    }

    func secItemCopyMatching(
        query: [AppleKeychainKey: AppleKeychainValue]
    ) -> (Int32, AppleKeychainCopyResult?) {
        var resultRef: CFTypeRef?
        let status = SecItemCopyMatching(buildCFDictionary(query), &resultRef)
        guard status == errSecSuccess else {
            return (status, nil)
        }
        guard let dict = resultRef as? [String: Any] else {
            return (status, AppleKeychainCopyResult(isNullResult: true))
        }
        let account = dict[kSecAttrAccount as String] as? String ?? ""
        let data = dict[kSecValueData as String] as? Data ?? Data()
        return (status, AppleKeychainCopyResult(account: account, secret: Array(data)))
    }

    func secItemDelete(query: [AppleKeychainKey: AppleKeychainValue]) -> Int32 {
        SecItemDelete(buildCFDictionary(query))
    }
}
#endif
