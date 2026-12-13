import Foundation

/// One value per type and per window. The runtime owns its slots until it is released.
/// View builders may keep the handle in event callbacks to access the same window's state.
public final class RuntimeSlot<Value> {
    private var storage: Value
    private var borrowed = false

    fileprivate init(_ value: Value) { storage = value }

    public var value: Value {
        get { storage }
        _modify {
            borrowed = true
            defer { borrowed = false }
            yield &storage
        }
    }

    @discardableResult
    public func withValue<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        try body(&value)
    }

    fileprivate func notify(_ generation: UInt64, _ callback: (inout Value, UInt64) -> Void) {
        guard !borrowed else { return }
        callback(&value, generation)
    }
}

private final class RuntimeCompanionRegistry {
    private final class WeakStore {
        weak var value: RuntimeCompanionStore?
        init(_ store: RuntimeCompanionStore) { value = store }
    }

    static var current: RuntimeCompanionRegistry {
        runeExecutionLocal(forKey: "rune.runtime.companions", create: RuntimeCompanionRegistry.init)
    }

    let detached = RuntimeCompanionStore()
    private var windows: [UInt64: WeakStore] = [:]
    var active: RuntimeCompanionStore? {
        guard let id = currentRuntimeId() else { return nil }
        return windows[id]?.value
    }

    func register(_ store: RuntimeCompanionStore, for id: UInt64) {
        if windows[id]?.value === store { return }
        windows = windows.filter { $0.value.value != nil }
        windows[id] = WeakStore(store)
    }

    func isLive(_ commit: UInt64) -> Bool {
        guard commit != 0 else { return false }
        var hasWindow = false
        for link in windows.values {
            guard let latest = link.value?.latestCommit, latest != 0 else { continue }
            hasWindow = true
            if latest == commit { return true }
        }
        return !hasWindow && commit == commitGeneration()
    }

    var allAtRest: Bool { !windows.values.contains { $0.value?.active == true } }
}

internal final class RuntimeCompanionStore {
    private struct Slot {
        let handle: AnyObject
        let rest: ((UInt64) -> Void)?
        let trim: ((UInt64) -> Void)?
    }

    let gpu = GpuRuntimeRequests()
    private var slots: [ObjectIdentifier: Slot] = [:]
    private(set) var generation: UInt64 = 0
    fileprivate private(set) var latestCommit: UInt64 = 0
    fileprivate private(set) var active = false
    private var notifying = false
    private(set) var coldTrim = false

    func requestColdTrim() { coldTrim = true }

    func takeColdTrim() -> Bool {
        let pending = coldTrim
        coldTrim = false
        return pending
    }

    fileprivate func slot<T>(
        _ create: () -> T, rest: ((inout T, UInt64) -> Void)?, trim: ((inout T, UInt64) -> Void)?
    ) -> RuntimeSlot<T> {
        let key = ObjectIdentifier(T.self)
        if let existing = slots[key]?.handle as? RuntimeSlot<T> { return existing }
        let slot = RuntimeSlot(create())
        // The initializer may have installed a slot for this type reentrantly.
        if let existing = slots[key]?.handle as? RuntimeSlot<T> { return existing }
        slots[key] = Slot(
            handle: slot,
            rest: rest.map { callback in { slot.notify($0, callback) } },
            trim: trim.map { callback in { slot.notify($0, callback) } }
        )
        return slot
    }

    func beginCommit(runtime: UInt64, generation: UInt64, global: UInt64) {
        self.generation = generation
        latestCommit = global
        active = true
        RuntimeCompanionRegistry.current.register(self, for: runtime)
    }

    func notify(runtime: UInt64, generation: UInt64, resting: Bool) {
        guard !notifying else { return }
        notifying = true
        defer { notifying = false }
        self.generation = generation
        // Snapshot first so a callback can install a different slot without invalidating iteration.
        let callbacks = slots.values.compactMap { resting ? $0.rest : $0.trim }
        RuntimeIdScope.$current.withValue(runtime) {
            for callback in callbacks { callback(generation) }
        }
        if resting {
            active = false
            let idle = RuntimeCompanionRegistry.current.allAtRest
            RuntimeRestHooks.run(includingShared: idle)
            if idle { return }
        }
        RuntimeTrimHooks.runAll()
    }
}

/// A companion slot outside of a window uses a separate execution-local store.
public func runtimeSlot<T>(
    _ initialize: () -> T, rest: ((inout T, UInt64) -> Void)? = nil
) -> RuntimeSlot<T> {
    runtimeSlotWithTrim(initialize, rest: rest)
}

/// The first initializer for a type installs the callbacks. A full rest runs after a window
/// settles. A trim occurs during sustained drawing and must preserve active resources.
public func runtimeSlotWithTrim<T>(
    _ initialize: () -> T,
    rest: ((inout T, UInt64) -> Void)? = nil,
    trim: ((inout T, UInt64) -> Void)? = nil
) -> RuntimeSlot<T> {
    let registry = RuntimeCompanionRegistry.current
    return (registry.active ?? registry.detached).slot(initialize, rest: rest, trim: trim)
}

public func runtimeCommitGeneration() -> UInt64 {
    RuntimeCompanionRegistry.current.active?.generation ?? commitGeneration()
}

/// A commit remains live while it is any existing window's most recent commit.
public func isLiveCommit(_ commit: UInt64) -> Bool {
    RuntimeCompanionRegistry.current.isLive(commit)
}

/// Execution-local hooks for periodic reclamation. A trim cannot recursively trigger itself.
public enum RuntimeTrimHooks {
    private final class Hooks {
        var entries: [(UUID, () -> Void)] = []
        var running = false
    }
    private static var hooks: Hooks {
        runeExecutionLocal(forKey: "rune.runtime.trimHooks", create: Hooks.init)
    }

    @discardableResult
    public static func register(_ hook: @escaping () -> Void) -> UUID {
        let id = UUID()
        hooks.entries.append((id, hook))
        return id
    }

    public static func unregister(_ id: UUID) {
        hooks.entries.removeAll { $0.0 == id }
    }

    public static func runAll() {
        let hooks = Self.hooks
        guard !hooks.running else { return }
        hooks.running = true
        defer { hooks.running = false }
        for entry in hooks.entries { entry.1() }
    }
}

private final class CompanionHookSites {
    var names = Set<String>()
    static var current: CompanionHookSites {
        runeExecutionLocal(forKey: "rune.runtime.companionHookSites", create: CompanionHookSites.init)
    }
}

/// Register once at this call site, or use an explicit identity shared by multiple callers.
public func registerThreadRestHook(
    key: String? = nil, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
    _ hook: @escaping () -> Void
) {
    let name = key ?? "\(file):\(line):\(column)"
    if CompanionHookSites.current.names.insert("rest:\(name)").inserted { RuntimeRestHooks.register(shared: true, hook) }
}

public func registerThreadTrimHook(
    key: String? = nil, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
    _ hook: @escaping () -> Void
) {
    let name = key ?? "\(file):\(line):\(column)"
    if CompanionHookSites.current.names.insert("trim:\(name)").inserted { RuntimeTrimHooks.register(hook) }
}

public extension Runtime {
    /// Reclaims dormant buffers while a window is still animating. The scene itself checks
    /// for live springs, exits and travel before compacting. No application rest callback or
    /// view invalidation is requested.
    func trimUnused() {
        trimActiveCaches(afterViewClose: false)
    }

    internal func trimActiveCaches(afterViewClose cold: Bool) {
        // Drop stale object references before checking which layouts still
        // have external owners. Retain the spare storage for the next commit.
        spareFlatNodes.removeAll(keepingCapacity: true)
        pickCandidates.trim()
        if cold {
            memo.flushColdAfterViewClose()
            recentVirtuals.clear()
            layoutSeen.flushCold()
        } else {
            let now = nowClock()
            memo.trimUnused(now: now)
            recentVirtuals.trimUnused(now: now)
            layoutSeen.trimUnused(now: now)
        }
        retainedLayout.trim(idleRest: false)
        retainedRegions.trimUnused()
        trimAccessibilityStorage()
        presentBridge?.trimUnused()
        textSystem.touchGlyphCacheLayouts(nodeTextLayouts.values.lazy.map(\.box))
        textSystem.touchGlyphCacheLayouts(exitingTextLayouts.values.lazy.map(\.box))
        if cold {
            if textSystem.trimClosedGlyphPages() { invalidateReclaimedGlyphPaint() }
        } else {
            textSystem.trimUnused()
        }
        strokeMeshCache.trimUnused()
        trimImageShelves(atRest: false)
        scene.shrinkToLive()
        trimCompanionScratch()
        syncCommitGauges()
        companions.notify(runtime: runtimeId, generation: commitCount, resting: false)
    }
}
