import Foundation

/// Built-in shader families have few specializations. Keep the original
/// insertion order for them, and update recency for user shader programs.
struct BoundedPipelineEntries<Key: Equatable, Value> {
    private let capacity: Int
    private let refreshOnAccess: Bool
    private var entries: [(key: Key, value: Value)] = []

    init(capacity: Int = 16, refreshOnAccess: Bool = false) {
        self.capacity = max(0, capacity)
        self.refreshOnAccess = refreshOnAccess
    }

    var count: Int { entries.count }
    var retainedBytes: Int { entries.capacity * MemoryLayout<(key: Key, value: Value)>.stride }

    func total(_ estimate: (Value) -> Int) -> Int {
        entries.reduce(0) { $0 + estimate($1.value) }
    }
    var isEmpty: Bool { entries.isEmpty }

    mutating func get(_ key: Key) -> Value? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        if refreshOnAccess, index + 1 < entries.count {
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.value
        }
        return entries[index].value
    }

    /// Return ownership of retired values so a driver deinitializer can
    /// reenter the registry after the caller has released the cache lock.
    mutating func insert(_ key: Key, _ value: Value) -> Value? {
        guard capacity > 0 else { return value }
        let retired: Value?
        if let index = entries.firstIndex(where: { $0.key == key }) {
            if !refreshOnAccess {
                let old = entries[index].value
                entries[index].value = value
                return old
            }
            retired = entries.remove(at: index).value
        } else {
            retired = entries.count >= capacity ? entries.removeFirst().value : nil
        }
        entries.append((key, value))
        return retired
    }
}

/// Every lease on a device owns one registration. Dropping a handle
/// cannot evict a sibling window. A reported loss evicts the generation
/// immediately, including caches visible from background compiler work.
final class DevicePipelineGuard: @unchecked Sendable {
    fileprivate let device: ObjectIdentifier
    fileprivate let generation: UInt64
    private let registry: DevicePipelineRegistry

    fileprivate init(registry: DevicePipelineRegistry, device: ObjectIdentifier, generation: UInt64) {
        self.registry = registry
        self.device = device
        self.generation = generation
    }

    var isEvicted: Bool { !registry.contains(self) }
    func evict() { registry.release(self, lost: true) }
    deinit { registry.release(self, lost: false) }
}

/// Pipelines belong to a native device, including format, blend and
/// specialization choices. Shader modules have a separate, shorter lifetime.
final class DevicePipelineRegistry: @unchecked Sendable {
    private struct Key: Equatable {
        let module: AnyHashable
        let variant: AnyHashable
        let type: ObjectIdentifier
    }
    private struct Entry {
        let value: Any
        let pipelineCount: Int
    }
    private typealias Family = BoundedPipelineEntries<Key, Entry>
    private final class Slot {
        let generation: UInt64
        let onEvict: () -> Void
        let shaderBuilds = ShaderBuildGate()
        var owners = 0
        var revision: UInt64 = 0
        var families: [String: Family] = [:]
        let memory = GpuCpuMemory()

        // Compute only after cache mutations. A single linked state and a
        // group of format or blend variants can share the same family.
        func syncMemory() {
            var storage = RenderHeapStorage.mapBytes(families)
            var count = 0
            for family in families.values {
                storage += family.retainedBytes
                count += family.total { $0.pipelineCount }
            }
            memory.sync(backing: storage, device: true, pipelines: count)
        }

        init(generation: UInt64, onEvict: @escaping () -> Void) {
            self.generation = generation
            self.onEvict = onEvict
            syncMemory()
        }
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var slots: [ObjectIdentifier: Slot] = [:]

    @TaskLocal static var isBypassed = false

    /// Cold probes and throwaway renderers must not change a live cache.
    static func withoutCache<Value>(_ body: () throws -> Value) rethrows -> Value {
        try $isBypassed.withValue(true, operation: body)
    }

    func register(_ device: ObjectIdentifier, onEvict: @escaping () -> Void = {}) -> DevicePipelineGuard {
        lock.withLock {
            if Self.isBypassed { return DevicePipelineGuard(registry: self, device: device, generation: 0) }
            let slot: Slot
            if let existing = slots[device] {
                slot = existing
            } else {
                generation &+= 1
                if generation == 0 { generation = 1 }
                slot = Slot(generation: generation, onEvict: onEvict)
                slots[device] = slot
            }
            slot.owners += 1
            return DevicePipelineGuard(registry: self, device: device, generation: slot.generation)
        }
    }

    fileprivate func contains(_ owner: DevicePipelineGuard) -> Bool {
        lock.withLock { slots[owner.device]?.generation == owner.generation }
    }

    fileprivate func release(_ owner: DevicePipelineGuard, lost: Bool) {
        let retired: Slot? = lock.withLock {
            guard let slot = slots[owner.device], slot.generation == owner.generation else { return nil }
            slot.owners -= 1
            guard lost || slot.owners == 0 else { return nil }
            // A late compiler can still hold the retired slot, but can
            // never publish to it after loss or final release.
            slot.memory.sync()
            return slots.removeValue(forKey: owner.device)
        }
        retired?.onEvict()
    }

    func isRegistered(_ device: ObjectIdentifier) -> Bool {
        lock.withLock { slots[device] != nil }
    }

    func shaderBuilds(for device: ObjectIdentifier) -> ShaderBuildGate? {
        guard !Self.isBypassed else { return nil }
        return lock.withLock { slots[device]?.shaderBuilds }
    }

    func withShaderBuild<T>(device: ObjectIdentifier, _ build: () throws -> T) rethrows -> T {
        guard let gate = shaderBuilds(for: device) else { return try build() }
        return try gate.withBuild(build)
    }

    func wgpuCpuLeasedBytes(for device: ObjectIdentifier) -> Int {
        lock.withLock { slots[device]?.memory.bytes ?? 0 }
    }

    func count(for device: ObjectIdentifier, family: String? = nil) -> Int {
        lock.withLock {
            guard let slot = slots[device] else { return 0 }
            if let family { return slot.families[family]?.count ?? 0 }
            return slot.families.values.reduce(0) { $0 + $1.count }
        }
    }

    /// Never invoke a driver or call user code under the registry lock.
    /// A concurrent winner may be adopted only within the same generation.
    func resolve<Value>(device: ObjectIdentifier, family: String, module: AnyHashable, variant: AnyHashable,
                        pipelineCount: Int = 1, build: () throws -> Value) rethrows -> Value {
        if Self.isBypassed { return try build() }
        let key = Key(module: module, variant: variant, type: ObjectIdentifier(Value.self))
        let (slot, revision, cached): (Slot?, UInt64, Value?) = lock.withLock {
            guard let slot = slots[device] else { return (nil, 0, nil) }
            // Casting a missing Any? directly to an optional Value produces
            // .some(nil). Unwrap presence first, including for try? callers.
            let cached = slot.families[family]?.get(key)
            return (slot, slot.revision, cached.flatMap { $0.value as? Value })
        }
        if let cached { return cached }
        guard let slot else { return try build() }
        let built = try slot.shaderBuilds.withBuild(build)
        var retired: Entry?
        let result = lock.withLock {
            guard slots[device] === slot, slot.revision == revision else { return built }
            if let value = slot.families[family]?.get(key), let winner = value.value as? Value { return winner }
            let entry = Entry(value: built, pipelineCount: pipelineCount)
            retired = slot.families[family, default: Family()].insert(key, entry)
            slot.syncMemory()
            return built
        }
        withExtendedLifetime(retired) {}
        return result
    }

    func invalidate(device: ObjectIdentifier? = nil, family: String? = nil) {
        var retired = [Family]()
        lock.withLock {
            for (id, slot) in slots where device == nil || id == device {
                slot.revision &+= 1
                if let family {
                    if let old = slot.families.removeValue(forKey: family) { retired.append(old) }
                } else {
                    retired.append(contentsOf: slot.families.values)
                    slot.families.removeAll()
                }
                slot.syncMemory()
            }
        }
        withExtendedLifetime(retired) {}
    }
}
