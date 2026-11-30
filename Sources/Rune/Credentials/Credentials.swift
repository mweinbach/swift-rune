import Foundation

// MARK: - Credentials Store (`crates/rune/src/credentials.rs`)

/// Environment variable that, when set to `"memory"`, makes `Credentials.system()`
/// return the process-shared in-memory store instead of the OS credential store.
public let credentialMemoryEnv: String = "RUNE_CREDENTIALS"

extension Credential {
    /// Secret bytes copied as `Data`.
    public var secretData: Data { Data(secret) }

    /// UTF-8 decoding of the secret bytes, if valid UTF-8.
    public var secretString: String? { String(bytes: secret, encoding: .utf8) }
}

/// Process-local headless flag so headless entry points (`--snap`, `--script`, `--tree`,
/// `--html`, `App.headlessRuntime`) never touch the user's real OS Keychain / Credential Manager.
internal final class CredentialsHeadlessFlag: @unchecked Sendable {
    static let shared = CredentialsHeadlessFlag()

    private let lock = NSLock()
    private var noted: Bool = false

    func noteHeadlessRuntime() {
        lock.withLock { noted = true }
    }

    var isHeadlessRuntimeNoted: Bool {
        lock.withLock { noted }
    }

    func resetForTests() {
        lock.withLock { noted = false }
    }
}

/// Thread-safe in-memory credential dictionary backing `Credentials.memory()` and headless
/// `Credentials.system()`.
internal final class MemoryCredentialStore: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: Credential] = [:]

    func write(service: String, account: String, secret: [UInt8]) {
        lock.withLock {
            entries[service] = Credential(account: account, secret: secret)
        }
    }

    func read(service: String) -> Credential? {
        lock.withLock {
            entries[service]
        }
    }

    func delete(service: String) {
        lock.withLock {
            _ = entries.removeValue(forKey: service)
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
/// Keyed by a service name (e.g. `"com.example.app.api"`), holding one account name and
/// secret bytes per service. Writing replaces any existing credential for that service;
/// failed writes leave the existing credential untouched.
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
        if isHeadlessRuntimeNoted { return true }
        if environment[credentialMemoryEnv] == "memory" { return true }
        if isRunningUnderXCTest(environment: environment) { return true }
        return false
    }

    private static func isRunningUnderXCTest(environment: [String: String]) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["SWIFTPM_TEST_RUN"] != nil {
            return true
        }
        #if canImport(ObjectiveC)
        if NSClassFromString("XCTestCase") != nil {
            return true
        }
        #endif
        return false
    }

    /// The platform's credential store (Keychain on macOS/iOS, Credential Manager on Windows,
    /// Secret Service on Linux); under headless runs, tests, or `RUNE_CREDENTIALS=memory`,
    /// returns one in-memory store shared by the process (`Credentials::system`).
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

    /// Removes the credential stored for `service`; missing items succeed (`Credentials::delete`).
    public func delete(service: String) throws {
        if case .failure(let err) = Self.validateService(service) { throw err }
        switch store {
        case .memory(let mem):
            mem.delete(service: service)
        case .system:
            try SystemCredentialBackend.delete(service: service)
        }
    }
}

// MARK: - Platform Dispatch

internal enum SystemCredentialBackend {
    static func write(service: String, account: String, secret: [UInt8]) throws {
        #if canImport(Security)
        try AppleKeychainCredentials.write(service: service, account: account, secret: secret)
        #else
        throw CredentialError.unsupported
        #endif
    }

    static func read(service: String) throws -> Credential? {
        #if canImport(Security)
        return try AppleKeychainCredentials.read(service: service)
        #else
        throw CredentialError.unsupported
        #endif
    }

    static func delete(service: String) throws {
        #if canImport(Security)
        try AppleKeychainCredentials.delete(service: service)
        #else
        throw CredentialError.unsupported
        #endif
    }
}
