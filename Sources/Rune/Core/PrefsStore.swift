import Foundation

/// Error returned by a `StringStore` implementation (`rune_core::prefs::StringStore`).
public struct StringStoreError: Error, Sendable, Equatable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let message: String

    public let prefsError: PrefsError

    public init(_ message: String, name: String? = nil, code: UInt32? = nil) {
        self.message = message
        self.prefsError = .classifyStorageError(name: name, code: code, detail: message)
    }

    public static func quotaExceeded(_ message: String) -> Self {
        Self(message, name: "QuotaExceededError")
    }

    public static func storageBlocked(_ message: String) -> Self {
        Self(message, name: "SecurityError")
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public var description: String { message }
}

/// A string key-value store that `Prefs` JSON can live in, such as browser `localStorage` or an
/// in-memory test double (`rune_core::prefs::StringStore`).
public protocol StringStore: Sendable {
    /// Returns the stored entry under `key`, or `nil` when absent.
    func get(_ key: String) -> Result<String?, StringStoreError>
    /// Stores `value` under `key`.
    func set(_ key: String, value: String) -> Result<Void, StringStoreError>
    /// Removes any entry under `key`.
    func remove(_ key: String) -> Result<Void, StringStoreError>
}

/// Rust-parity alias for `AppDirs` (`rune_core::dirs`).
public typealias Dirs = AppDirs

/// Browser `localStorage` backend for `Prefs` (`rune_core::prefs::LocalStorage`).
///
/// The browser bridge reads localStorage at the point of each operation.
/// An explicitly installed store takes precedence on every platform.
public struct LocalStorage: StringStore, Sendable {
    private static let bridgeLock = NSLock()
    nonisolated(unsafe) private static var hostBridge: (any StringStore)? = nil

    public init() {}

    /// Installs a host-backed `StringStore` bridge (used by web/WASI runtime bindings or tests).
    public static func installBridge(_ bridge: (any StringStore)?) {
        bridgeLock.lock()
        let retired = hostBridge
        hostBridge = bridge
        bridgeLock.unlock()
        withExtendedLifetime(retired) {}
    }

    /// Returns a `LocalStorage` handle when browser storage (or an installed host bridge) is available.
    public static func available() -> LocalStorage? {
        #if os(WASI) && RUNE_BROWSER_TEXT
        return LocalStorage()
        #else
        bridgeLock.lock()
        let hasBridge = hostBridge != nil
        bridgeLock.unlock()
        return hasBridge ? LocalStorage() : nil
        #endif
    }

    private static func currentBridge() -> (any StringStore)? {
        bridgeLock.lock()
        defer { bridgeLock.unlock() }
        #if os(WASI) && RUNE_BROWSER_TEXT
        return hostBridge ?? BrowserPreferences()
        #else
        return hostBridge
        #endif
    }

    public func get(_ key: String) -> Result<String?, StringStoreError> {
        guard let bridge = Self.currentBridge() else { return .failure("no localStorage") }
        return bridge.get(key)
    }

    public func set(_ key: String, value: String) -> Result<Void, StringStoreError> {
        guard let bridge = Self.currentBridge() else { return .failure("no localStorage") }
        return bridge.set(key, value: value)
    }

    public func remove(_ key: String) -> Result<Void, StringStoreError> {
        guard let bridge = Self.currentBridge() else { return .failure("no localStorage") }
        return bridge.remove(key)
    }
}

/// Thread-safe in-memory `StringStore` implementation useful for tests and headless runs.
public final class MemoryStringStore: StringStore, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: String] = [:]

    public init(_ initial: [String: String] = [:]) {
        self.entries = initial
    }

    public func get(_ key: String) -> Result<String?, StringStoreError> {
        lock.lock()
        defer { lock.unlock() }
        return .success(entries[key])
    }

    public func set(_ key: String, value: String) -> Result<Void, StringStoreError> {
        lock.lock()
        entries[key] = value
        lock.unlock()
        return .success(())
    }

    public func remove(_ key: String) -> Result<Void, StringStoreError> {
        lock.lock()
        entries.removeValue(forKey: key)
        lock.unlock()
        return .success(())
    }

    public func snapshot() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

/// Keyed string-store wrapper matching `crates/rune-core/src/prefs/store.rs::Keyed`.
internal final class KeyedStringStore: @unchecked Sendable {
    let store: any StringStore
    let key: String

    init(store: any StringStore, appId: String) {
        self.store = store
        self.key = Prefs.storeKey(forAppId: appId)
    }

    /// A single mutation is serialized across handles within this process.
    /// Browser tabs still independently read the latest value at each write.
    private static let writers = NSRecursiveLock()

    func load() throws -> [String: Data] {
        // A load can also move corrupt data aside, so it must share the
        // read-modify-write lock with mutations from sibling handles.
        Self.writers.lock()
        defer { Self.writers.unlock() }
        guard let text = try store.get(key).get() else { return [:] }
        if let values = PrefsPersistence.decode(Data(text.utf8)) { return values }
        // Do not remove the only copy after a failed quarantine write.
        try store.set("\(key).bad", value: text).get()
        _ = store.remove(key)
        return [:]
    }

    func mutate(_ mutation: PrefsMutation) throws -> [String: Data] {
        Self.writers.lock()
        defer { Self.writers.unlock() }
        var result = try load()
        if mutation.apply(to: &result) {
            let data = try PrefsPersistence.encode(result)
            try store.set(key, value: String(decoding: data, as: UTF8.self)).get()
        }
        return result
    }
}
