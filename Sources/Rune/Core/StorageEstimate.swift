// crates/rune-core/src/prefs/storage.rs

/// Browser estimates are per origin, shared by localStorage and other stores.
public struct StorageEstimate: Sendable, Equatable {
    public var usage: UInt64?
    public var quota: UInt64?

    public init(usage: UInt64? = nil, quota: UInt64? = nil) {
        self.usage = usage
        self.quota = quota
    }

    public func remaining() -> UInt64? {
        guard let usage, let quota else { return nil }
        return usage > quota ? 0 : quota - usage
    }

    static func parse(usage: Double?, quota: Double?) -> StorageEstimate? {
        func count(_ value: Double?) -> UInt64? {
            guard let value, value.isFinite, value >= 0 else { return nil }
            return value >= Double(UInt64.max) ? UInt64.max : UInt64(value)
        }
        let result = StorageEstimate(usage: count(usage), quota: count(quota))
        return (result.usage == nil && result.quota == nil) ? nil : result
    }
}

/// Ask the browser to retain this origin across automatic storage eviction.
/// An absent platform capability is distinct from an explicit denial.
public func storagePersist() async -> Bool? {
    #if os(WASI) && RUNE_BROWSER_TEXT
    return await BrowserPreferences.request(0)?.flag
    #else
    return nil
    #endif
}

/// Whether this origin has already been granted persistent storage.
public func storagePersisted() async -> Bool? {
    #if os(WASI) && RUNE_BROWSER_TEXT
    return await BrowserPreferences.request(1)?.flag
    #else
    return nil
    #endif
}

/// Return independently available values from navigator.storage.estimate().
public func storageEstimate() async -> StorageEstimate? {
    #if os(WASI) && RUNE_BROWSER_TEXT
    return await BrowserPreferences.request(2)?.estimate
    #else
    return nil
    #endif
}
