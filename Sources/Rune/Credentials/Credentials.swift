import Foundation

// MARK: - Credentials Store (`crates/rune/src/credentials.rs`)

/// Environment variable that, when set to `"memory"`, makes `Credentials.system()`
/// return the process-shared in-memory store instead of the OS credential store.
public let credentialMemoryEnv: String = "RUNE_CREDENTIALS"

/// Process-local headless flag so headless entry points (`--snap`, `--script`, `--tree`,
/// `--html`, `App.headlessRuntime`) never touch the user's real OS Keychain / Credential Manager.
internal final class CredentialsHeadlessFlag: @unchecked Sendable {
    static let shared = CredentialsHeadlessFlag()

    private let lock = NSLock()
    private var noted: Bool = false
    private var activeScopes = 0
    private static let scopeKey = "rune.headlessRuntime"

    private var inHeadlessScope: Bool {
        RuneExecutionContext.locals[Self.scopeKey] != nil
    }

    /// Standalone open/reveal calls can arrive on workers with no local
    /// launch context. Other desktop services only consult the caller's scope.
    var anyScopedHeadlessActive: Bool { lock.withLock { activeScopes > 0 } }

    func withHeadlessScope<R>(_ body: () throws -> R) rethrows -> R {
        let locals = RuneExecutionContext.locals
        let outer = locals[Self.scopeKey]
        locals[Self.scopeKey] = true
        lock.withLock { activeScopes += 1 }
        defer {
            lock.withLock { activeScopes -= 1 }
            locals[Self.scopeKey] = outer
        }
        return try body()
    }

    func noteHeadlessRuntime() {
        guard !inHeadlessScope else { return }
        lock.withLock { noted = true }
        setHeadlessAudio(true)
    }

    var isHeadlessRuntimeNoted: Bool {
        inHeadlessScope || lock.withLock { noted }
    }

    func resetForTests() {
        lock.withLock { noted = false }
    }
}

/// Thread-safe in-memory credential dictionary backing `Credentials.memory()` and headless
/// `Credentials.system()`.
internal final class MemoryCredentialStore: @unchecked Sendable {
    private let lock = NSLock()
    // Rust compares service and account names byte for byte. Swift String equality would
    // merge distinct spellings such as composed and decomposed accents.
    private var entries: [[UInt8]: [[UInt8]: Credential]] = [:]

    func write(service: String, account: String, secret: [UInt8], exact: Bool = false) {
        lock.withLock {
            let service = Array(service.utf8)
            let key = Array(account.utf8)
            let item = Credential(account: account, secret: secret)
            if exact {
                entries[service, default: [:]][key] = item
            } else {
                entries[service] = [key: item]
            }
        }
    }

    func read(service: String, account: String? = nil) -> Credential? {
        lock.withLock {
            guard let accounts = entries[Array(service.utf8)] else { return nil }
            if let account { return accounts[Array(account.utf8)] }
            guard let key = accounts.keys.min(by: { $0.lexicographicallyPrecedes($1) }) else { return nil }
            return accounts[key]
        }
    }

    func delete(service: String, account: String? = nil) -> Bool {
        lock.withLock {
            let service = Array(service.utf8)
            guard let account else { return entries.removeValue(forKey: service) != nil }
            let removed = entries[service]?.removeValue(forKey: Array(account.utf8))
            if entries[service]?.isEmpty == true { entries[service] = nil }
            return removed != nil
        }
    }

    func clear() {
        lock.withLock {
            entries.removeAll()
        }
    }
}

/// Platform-backed or in-memory credential store (`rune::credentials::Credentials`).
///
/// Use the service-only operations for a single account. Windows stores
/// service and exact-account targets separately. Linux cleans up older
/// unlocked duplicates after a successful write. For several accounts, use `writeAccount`, `readAccount` and `deleteAccount`
/// consistently. Failed writes leave the previous credential untouched.
///
/// All methods may block on OS prompts when backed by `.system` — invoke them off the UI thread.
public struct Credentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private enum Store: Sendable {
        case system
        case memory(MemoryCredentialStore)
    }

    private static let sharedHeadlessMemory = MemoryCredentialStore()

    private let store: Store

    private init(store: Store) {
        self.store = store
    }

    /// Marks the current process as running headless so `Credentials.system()` returns the
    /// shared in-memory store (`credentials::note_headless_runtime`).
    internal static func noteHeadlessRuntime() {
        CredentialsHeadlessFlag.shared.noteHeadlessRuntime()
    }

    /// Whether `noteHeadlessRuntime()` has been recorded.
    internal static var isHeadlessRuntimeNoted: Bool {
        CredentialsHeadlessFlag.shared.isHeadlessRuntimeNoted
    }

    /// Determines whether `Credentials.system()` should resolve to the shared in-memory store.
    internal static func shouldUseMemoryStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        DesktopServicesHeadless.isHeadless(memoryEnv: credentialMemoryEnv, environment: environment)
    }

    /// Uses the platform credential store when available. Tests, headless runs and
    /// `RUNE_CREDENTIALS=memory` share a process-local in-memory store.
    public static func system(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Credentials {
        if shouldUseMemoryStore(environment: environment) {
            return Credentials(store: .memory(sharedHeadlessMemory))
        }
        return Credentials(store: .system)
    }

    /// Forces a handle backed directly by the platform system store (for opt-in integration tests).
    internal static func systemDirect() -> Credentials {
        Credentials(store: .system)
    }

    /// An isolated in-memory credential store that lives only as long as this value and its copies
    /// (`Credentials::memory`).
    public static func memory() -> Credentials {
        Credentials(store: .memory(MemoryCredentialStore()))
    }

    /// Whether this store outlives the process (`false` for in-memory stores).
    public var isPersistent: Bool {
        if case .system = store { return true }
        return false
    }

    public var description: String {
        switch store {
        case .system: return "Credentials::system"
        case .memory: return "Credentials::memory"
        }
    }

    public var debugDescription: String { description }

    /// Validates a service name according to upstream `credentials::check`.
    internal static func validateService(_ service: String) -> Result<Void, CredentialError> {
        if service.isEmpty { return .failure(.empty) }
        if service.utf8.contains(0) { return .failure(.invalid) }
        return .success(())
    }

    /// Stores `secret` for `service` under `account`, replacing what `service` previously held.
    /// A failed write leaves the previous credential untouched (`Credentials::write`).
    public func write(service: String, account: String, secret: [UInt8]) throws {
        if case .failure(let err) = Self.validateService(service) { throw err }
        if account.utf8.contains(0) { throw CredentialError.invalid }
        switch store {
        case .memory(let mem):
            mem.write(service: service, account: account, secret: secret)
        case .system:
            try SystemCredentialBackend.write(service: service, account: account, secret: secret)
        }
    }

    /// Convenience overload accepting `Data`.
    public func write(service: String, account: String, secret: Data) throws {
        try write(service: service, account: account, secret: Array(secret))
    }

    /// Convenience overload accepting UTF-8 string secret.
    public func write(service: String, account: String, secretString: String) throws {
        try write(service: service, account: account, secret: Array(secretString.utf8))
    }

    /// Reads the credential stored for `service`, or `nil` when none exists (`Credentials::read`).
    public func read(service: String) throws -> Credential? {
        if case .failure(let err) = Self.validateService(service) { throw err }
        switch store {
        case .memory(let mem):
            return mem.read(service: service)
        case .system:
            return try SystemCredentialBackend.read(service: service)
        }
    }

    /// Removes the service and reports whether a credential was present.
    @discardableResult
    public func delete(service: String) throws -> Bool {
        try Self.validateService(service).get()
        switch store {
        case .memory(let mem):
            return mem.delete(service: service)
        case .system:
            return try SystemCredentialBackend.delete(service: service)
        }
    }

    /// Replaces just this account. Other accounts under the service are preserved.
    public func writeAccount(service: String, account: String, secret: [UInt8]) throws {
        try Self.validateService(service).get()
        try Self.validateService(account).get()
        switch store {
        case .memory(let mem):
            mem.write(service: service, account: account, secret: secret, exact: true)
        case .system:
            try SystemCredentialBackend.write(service: service, account: account, secret: secret, exact: true)
        }
    }

    public func writeAccount(service: String, account: String, secret: Data) throws {
        try writeAccount(service: service, account: account, secret: Array(secret))
    }

    public func writeAccount(service: String, account: String, secretString: String) throws {
        try writeAccount(service: service, account: account, secret: Array(secretString.utf8))
    }

    public func readAccount(service: String, account: String) throws -> Credential? {
        try Self.validateService(service).get()
        try Self.validateService(account).get()
        switch store {
        case .memory(let mem):
            return mem.read(service: service, account: account)
        case .system:
            return try SystemCredentialBackend.read(service: service, account: account)
        }
    }

    /// Deletes the exact pair without reading its secret. Missing items return false.
    @discardableResult
    public func deleteAccount(service: String, account: String) throws -> Bool {
        try Self.validateService(service).get()
        try Self.validateService(account).get()
        switch store {
        case .memory(let mem):
            return mem.delete(service: service, account: account)
        case .system:
            return try SystemCredentialBackend.delete(service: service, account: account)
        }
    }
}

// MARK: - Platform Dispatch

internal enum SystemCredentialBackend {
    static func write(service: String, account: String, secret: [UInt8], exact: Bool = false) throws {
        #if canImport(Security)
        try AppleKeychainCredentials.write(service: service, account: account, secret: secret, exact: exact)
        #elseif os(Android) && canImport(CRuneAndroid)
        try AndroidKeystore.store.write(service: service, account: account, secret: secret, exact: exact)
        #elseif os(Linux) && canImport(CRuneLinux)
        try LinuxSecretStore.write(service: service, account: account, secret: secret, exact: exact)
        #elseif os(Windows) && canImport(CRuneWin32)
        try Win32Credentials.write(service: service, account: account, secret: secret, exact: exact)
        #else
        throw CredentialError.unsupported
        #endif
    }

    static func read(service: String, account: String? = nil) throws -> Credential? {
        #if canImport(Security)
        return try AppleKeychainCredentials.read(service: service, account: account)
        #elseif os(Android) && canImport(CRuneAndroid)
        return try AndroidKeystore.store.read(service: service, account: account)
        #elseif os(Linux) && canImport(CRuneLinux)
        return try LinuxSecretStore.read(service: service, account: account)
        #elseif os(Windows) && canImport(CRuneWin32)
        return try Win32Credentials.read(service: service, account: account)
        #else
        throw CredentialError.unsupported
        #endif
    }

    static func delete(service: String, account: String? = nil) throws -> Bool {
        #if canImport(Security)
        return try AppleKeychainCredentials.delete(service: service, account: account)
        #elseif os(Android) && canImport(CRuneAndroid)
        return try AndroidKeystore.store.delete(service: service, account: account)
        #elseif os(Linux) && canImport(CRuneLinux)
        return try LinuxSecretStore.delete(service: service, account: account)
        #elseif os(Windows) && canImport(CRuneWin32)
        return try Win32Credentials.delete(service: service, account: account)
        #else
        throw CredentialError.unsupported
        #endif
    }
}
