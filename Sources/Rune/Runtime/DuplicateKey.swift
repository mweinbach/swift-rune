import Foundation

/// One repaired key in the most recent commit. The count includes every sibling,
/// including children without keys and unmounted rows of a virtual list.
public struct DuplicateKey: Equatable, Sendable {
    public let key: String
    public let parentPath: String
    public let siblingCount: Int
    public let message: String
}

extension KeyDiagnostics {
    static func strictKeysEnabled(environment: [String: String]) -> Bool {
        guard let setting = environment["RUNE_STRICT_KEYS"] ?? environment["RUNE_KEYS_STRICT"] else { return false }
        return ["1", "true", "yes", "on"].contains(setting.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

extension Runtime {
    /// Enable a fresh warning list on every commit, including clean commits.
    /// By default Swift keeps the most recent nonempty warning list.
    public func enableKeyWarnings() { collectKeyWarnings = true }

    /// Returns the latest repairs and clears the runtime's copy.
    public func takeDuplicateKeys() -> [DuplicateKey] {
        defer { duplicateKeys = [] }
        return duplicateKeys
    }

    /// Fail a commit containing duplicate sibling keys. Overrides RUNE_STRICT_KEYS.
    public func setStrictKeys(_ enabled: Bool) { strictKeysOverride = enabled }

    /// The runtime override takes precedence over both environment spellings.
    public func isStrictKeys() -> Bool {
        strictKeysOverride ?? KeyDiagnostics.strictKeysEnabled(environment: ProcessInfo.processInfo.environment)
    }

    @discardableResult
    public func strictKeys(_ enabled: Bool) -> Self {
        setStrictKeys(enabled)
        return self
    }

    internal func recordDuplicateKeys(_ repairs: [DuplicateKey]) {
        duplicateKeys = repairs
        guard let first = repairs.first, isStrictKeys() else { return }
        preconditionFailure("rune strict_keys: \(first.message) (parent \"\(first.parentPath)\", \(first.siblingCount) siblings)")
    }
}

extension App {
    /// Require unique sibling keys on every runtime created by this app.
    public func strictKeys(_ enabled: Bool) -> Self {
        var copy = self
        copy.strictKeysOverride = enabled
        return copy
    }
}
