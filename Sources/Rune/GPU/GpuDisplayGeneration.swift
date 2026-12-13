import Foundation

/// Backend instances used for a real window are bound to that display
/// generation. A zero generation is reserved for headless instances and
/// backends that never depend on EGL.
public struct GpuInstanceKey: Hashable, Sendable {
    public let backends: Set<GpuBackend>
    public let displayGeneration: UInt64

    public init(backends: Set<GpuBackend>, displayGeneration: UInt64) {
        self.backends = backends
        self.displayGeneration = backends.contains(.gl) ? displayGeneration : 0
    }
}

/// Cached adapter instances belong to the lock protecting the display or
/// factory that produced them. Direct-driver Vulkan instances can coexist
/// with ordinary instances for callers requiring an unrestricted loader.
public struct GpuInstanceCache<Key: Equatable, Instance> {
    private var entries: [(key: Key, direct: Bool, instance: Instance)] = []

    public init() {}
    public var count: Int { entries.count }

    public func contains(_ key: Key, matching predicate: (Instance) -> Bool) -> Bool {
        entries.contains { $0.key == key && predicate($0.instance) }
    }

    public mutating func removeAll(where shouldRemove: (Key) -> Bool) {
        entries.removeAll { shouldRemove($0.key) }
    }

    public mutating func cachedInstance(
        key: Key, requireNonDirect: Bool = false,
        isCurrent: (Instance) -> Bool, create: () throws -> (instance: Instance, direct: Bool)
    ) rethrows -> Instance {
        let index = entries.firstIndex { $0.key == key && !(requireNonDirect && $0.direct) }
        if let index, isCurrent(entries[index].instance) { return entries[index].instance }
        let (made, direct) = try create()
        let entry = (key, direct, made)
        if let index { entries[index] = entry } else { entries.append(entry) }
        return made
    }
}

extension GpuInstanceCache: Sendable where Key: Sendable, Instance: Sendable {}

/// The native event loop owns its X11 or Wayland handle. Each registration
/// and removal invalidates all cached display-bound instances, including
/// registrations that happen to reuse the same raw pointer.
public struct GpuDisplayGeneration: Sendable {
    private var counter: UInt64
    public private(set) var current: UInt64 = 0

    public init() { counter = 0 }
    init(counter: UInt64) { self.counter = counter }

    public mutating func setDisplay<Instance>(_ registered: Bool,
                                             evicting cache: inout GpuInstanceCache<GpuInstanceKey, Instance>) {
        counter &+= 1
        if counter == 0 { counter = 1 }
        current = registered ? counter : 0
        cache.removeAll { $0.displayGeneration != 0 }
    }

    public func key(_ backends: Set<GpuBackend>) -> GpuInstanceKey {
        GpuInstanceKey(backends: backends, displayGeneration: current)
    }

    public func deferLinuxGlWarmup(backends: Set<GpuBackend>) -> Bool {
        backends.contains(.gl) && current == 0
    }

    public func allowLinuxLazyGlForDisplay(presented: Bool) -> Bool {
        !presented || current != 0
    }

    public func deferLinuxSoftwareWarmup(software: Bool, env: String?) -> Bool {
        software && current == 0 && GpuBackendPolicy.linuxLazyGlEnabled(linux: true, env: env)
    }

    /// A custom instance or an instance that already includes GL must never
    /// trigger a second probe. Only Rune's own Vulkan-only slot can do so.
    public func allowLinuxGlForPick<Instance: AnyObject>(
        _ instance: Instance, presented: Bool, env: String?,
        in cache: GpuInstanceCache<GpuInstanceKey, Instance>
    ) -> Bool {
        GpuBackendPolicy.linuxLazyGlEnabled(linux: true, env: env)
            && allowLinuxLazyGlForDisplay(presented: presented)
            && cache.contains(key([.vulkan])) { $0 === instance }
    }
}

/// Keeps the chosen backend attached to its adapter and native instance.
public enum LazyGlChoice<Value> {
    case primary(Value)
    case gl(Value)
}

extension LazyGlChoice: Equatable where Value: Equatable {}
extension LazyGlChoice: Sendable where Value: Sendable {}

public extension GpuFallbackChain {
    /// Do no EGL work for hardware or pinned Vulkan. A failed second probe
    /// always preserves the original Vulkan error or software device.
    static func pickWithLazyGl<Value, Failure: Error>(
        primary: Result<Value, Failure>, allowGl: Bool,
        isPinned: (Value) -> Bool, isSoftware: (Value) -> Bool,
        probeGl: () -> Result<Value, Failure>
    ) -> Result<LazyGlChoice<Value>, Failure> {
        switch primary {
        case .success(let value):
            if allowGl && !isPinned(value) && isSoftware(value),
               case let .success(gl) = probeGl(), !isSoftware(gl) { return .success(.gl(gl)) }
            return .success(.primary(value))
        case .failure(let original):
            if allowGl, case let .success(gl) = probeGl() { return .success(.gl(gl)) }
            return .failure(original)
        }
    }
}

public extension GpuAdapterPicker {
    /// A lazy request for a host supplying both Vulkan and GL. The caller
    /// only creates or enumerates the GL instance if Vulkan needs fallback.
    static func pickLinux(
        primary: [GpuAdapterCandidate], presented: Bool, allowGl: Bool, compositor: String? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment,
        appPower: GpuPowerPreference? = GpuPower.preferred(),
        probeGl: () -> [GpuAdapterCandidate]
    ) -> Result<LazyGlChoice<GpuPickOutcome>, GpuPickError> {
        typealias Pick = (outcome: GpuPickOutcome, software: Bool)
        func select(_ candidates: [GpuAdapterCandidate]) -> Result<Pick, GpuPickError> {
            pickQuiet(candidates: candidates, presented: presented, compositor: compositor, env: env, appPower: appPower)
                .map { ($0, candidates[$0.index].isSoftware) }
        }
        return GpuFallbackChain.pickWithLazyGl(
            primary: select(primary), allowGl: allowGl,
            isPinned: { $0.outcome.reason.policy == .pinned },
            isSoftware: { $0.software },
            probeGl: { select(probeGl()) }
        ).map {
            switch $0 {
            case .primary(let pick): .primary(pick.outcome)
            case .gl(let pick): .gl(pick.outcome)
            }
        }
    }
}

public extension GpuInstanceCache {
    /// Use this variant when instance creation can enter the window event loop
    /// or invoke user callbacks. Only the two table lookups hold the lock.
    final class Shared {
        private let lock = NSLock()
        private var cache = GpuInstanceCache()

        public init() {}
        public var count: Int { lock.withLock { cache.count } }

        public func contains(_ key: Key, matching predicate: (Instance) -> Bool) -> Bool {
            lock.withLock { cache.contains(key, matching: predicate) }
        }

        public func removeAll(where shouldRemove: (Key) -> Bool) {
            let old = lock.withLock {
                let previous = cache
                cache.removeAll(where: shouldRemove)
                return previous
            }
            withExtendedLifetime(old) {}
        }

        /// Recheck after creation, since a callback may have created a valid
        /// instance for the same key. Readers of the generation and validity
        /// predicates must not reenter the cache. The factory and the losing
        /// instance's destructor may reenter it.
        public func cachedInstanceUnlocked(
            key: Key, requireNonDirect: Bool = false,
            isCurrent: (Instance) -> Bool, expectedGeneration: UInt64,
            currentGeneration: () -> UInt64,
            create: () throws -> (instance: Instance, direct: Bool)
        ) rethrows -> Instance {
            func matches(_ entry: (key: Key, direct: Bool, instance: Instance)) -> Bool {
                entry.key == key && !(requireNonDirect && entry.direct)
            }
            let hit: Instance? = lock.withLock {
                guard let entry = cache.entries.first(where: matches),
                      isCurrent(entry.instance) else { return nil }
                return entry.instance
            }
            if let hit { return hit }
            let (fresh, direct) = try create()
            let result: (instance: Instance, retired: Instance?) = lock.withLock {
                // A display change while creating invalidates the key. The
                // factory gets its instance back without publishing it.
                guard currentGeneration() == expectedGeneration else { return (fresh, nil) }
                if let index = cache.entries.firstIndex(where: matches) {
                    let existing = cache.entries[index].instance
                    if isCurrent(existing) { return (existing, fresh) }
                    cache.entries[index] = (key, direct, fresh)
                    return (fresh, existing)
                }
                cache.entries.append((key, direct, fresh))
                return (fresh, nil)
            }
            withExtendedLifetime(result.retired) {}
            return result.instance
        }
    }
}

extension GpuInstanceCache.Shared: @unchecked Sendable where Key: Sendable, Instance: Sendable {}
