import Foundation

/// Error returned by a `StringStore` implementation (`rune_core::prefs::StringStore`).
public struct StringStoreError: Error, Sendable, Equatable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public init(stringLiteral value: String) {
        self.message = value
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
/// On non-web platforms, `LocalStorage.available()` returns `nil`; on WASI/web, Wave 1B
/// (`rune-platform-web-android`) can install a host bridge via `LocalStorage.installBridge(_:)`.
public struct LocalStorage: StringStore, Sendable {
    private static let bridgeLock = NSLock()
    nonisolated(unsafe) private static var hostBridge: (any StringStore)? = nil

    public init() {}

    /// Installs a host-backed `StringStore` bridge (used by web/WASI runtime bindings or tests).
    public static func installBridge(_ bridge: (any StringStore)?) {
        bridgeLock.lock()
        hostBridge = bridge
        bridgeLock.unlock()
    }

    /// Returns a `LocalStorage` handle when browser storage (or an installed host bridge) is available.
    public static func available() -> LocalStorage? {
        bridgeLock.lock()
        let hasBridge = hostBridge != nil
        bridgeLock.unlock()
        return hasBridge ? LocalStorage() : nil
    }

    private static func currentBridge() -> (any StringStore)? {
        bridgeLock.lock()
        defer { bridgeLock.unlock() }
        return hostBridge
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

    func load() -> [String: Data] {
        guard case .success(let maybeText) = store.get(key), let text = maybeText else {
            return [:]
        }
        guard let raw = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            _ = store.set("\(key).bad", value: text)
            _ = store.remove(key)
            return [:]
        }
        var out: [String: Data] = [:]
        for (k, v) in obj {
            if let encoded = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed]) {
                out[k] = encoded
            }
        }
        return out
    }

    func save(_ snapshot: [String: Data]) throws {
        var dict: [String: Any] = [:]
        do {
            for (k, d) in snapshot {
                dict[k] = try JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
            }
            let out = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
            guard let json = String(data: out, encoding: .utf8) else {
                throw PrefsError.serialize("failed to encode UTF-8 JSON")
            }
            switch store.set(key, value: json) {
            case .success:
                return
            case .failure(let why):
                throw PrefsError.io(why.message)
            }
        } catch let e as PrefsError {
            throw e
        } catch {
            throw PrefsError.serialize(error.localizedDescription)
        }
    }
}
