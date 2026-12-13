import Foundation

/// The identity of one logical mount. Odd generations are mounted. Remounting
/// never reuses a generation, even if the same path becomes visible again.
public struct RetainedKey: Hashable, Sendable {
    public let id: UInt64
    public let generation: UInt64
}

public enum RetainedFallbackReason: Error, Equatable, Sendable {
    case layoutBoundsChanged, focusOrIme, environmentChanged, exitingNodesActive
    case parentMissing, unsupportedSubtree, windowSettingsChanged
    case duplicateRegion, nestedRetained, builderPanicked, contentSizingWindow, globalBlocked
}

public struct RetainedStats: Equatable, Sendable {
    public internal(set) var splices: UInt64 = 0
    public internal(set) var fallbacks: UInt64 = 0
    public internal(set) var regionsRebuilt: UInt64 = 0
    public internal(set) var staleDropped: UInt64 = 0
    public internal(set) var mounted = 0
    public internal(set) var liveSubscriptions = 0
    public internal(set) var lastFallback: RetainedFallbackReason?

    public init() {}
}

/// A non-owning handle for a cleanup installed on a single mount. Discarding
/// the handle leaves the cleanup armed. Use `cancel()` to disarm it.
public struct RegionSubscription: Sendable {
    fileprivate weak var owner: RetainedRegion?
    fileprivate let generation: UInt64
    fileprivate let cleanupID: UInt64

    public var isActive: Bool {
        owner?.containsCleanup(cleanupID, generation: generation) == true
    }

    @discardableResult public func cancel() -> Bool {
        owner?.cancelCleanup(cleanupID, generation: generation) == true
    }
}

/// Safe to send to a task or callback. `token()` follows the owner, whereas
/// `mountToken()` can never become live again after its original unmount.
public struct RegionToken: Sendable {
    public let id: UInt64
    public let pinnedGeneration: UInt64?
    fileprivate weak var owner: RetainedRegion?

    public var key: RetainedKey? {
        guard let key = owner?.key, pinnedGeneration == nil || pinnedGeneration == key.generation else { return nil }
        return key
    }

    public var isLive: Bool { key != nil }

    @discardableResult public func invalidate() -> Bool {
        owner?.invalidate(pinnedGeneration) == true
    }

    public func runIfLive<T>(_ body: () throws -> T) rethrows -> T? {
        guard isLive else { return nil }
        return try body()
    }
}

/// Ordered, one entry per owner per generation. The queue never calls back
/// into an owner while locked: publication and disconnect take the owner
/// lock first, and user code (including wake callbacks) runs outside both.
internal final class RegionIngress: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [RetainedKey] = []
    private var ids: Set<UInt64> = []

    fileprivate func push(_ key: RetainedKey) {
        lock.lock()
        defer { lock.unlock() }
        guard ids.insert(key.id).inserted else { return }
        entries.append(key)
    }

    fileprivate func purge(_ id: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard ids.remove(id) != nil else { return }
        entries.removeAll { $0.id == id }
    }

    var hasPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !entries.isEmpty
    }

    func drain() -> [RetainedKey] {
        lock.lock()
        defer { lock.unlock() }
        guard !entries.isEmpty else { return [] }
        let out = entries
        entries = []
        ids.removeAll(keepingCapacity: true)
        return out
    }

    /// Only compare the UI thread's mount table while the queue is locked.
    /// Reading a live owner here would invert the lock order of invalidate().
    func prune(keeping isMounted: (RetainedKey) -> Bool) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let before = entries.count
        if before != 0 {
            entries.removeAll { key in
                guard !isMounted(key) else { return false }
                ids.remove(key.id)
                return true
            }
        }
        return before - entries.count
    }

    func rest() {
        lock.lock()
        defer { lock.unlock() }
        PaintKeep.shrinkSet(&ids, maxCapacity: 16)
        PaintKeep.shrinkArray(&entries, maxCapacity: 16)
    }

    var estimatedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        let base = MemoryLayout<(NSLock, [RetainedKey], Set<UInt64>)>.stride
        return base + PaintKeep.bytes(entries) + ids.capacity * MemoryLayout<UInt64>.stride
    }
}

/// An opt-in, independently refreshable part of a view. Keep the owner in
/// your model and use its token to request a rebuild from any thread.
/// The repeatable builder always receives the current state.
public final class RetainedRegion: @unchecked Sendable {
    private static let idLock = NSLock()
    private nonisolated(unsafe) static var nextID: UInt64 = 1
    internal static let maxCleanupsPerMount = 256
    private struct Cleanup {
        let id: UInt64
        let run: @Sendable () -> Void
    }

    public let id: UInt64
    private let lock = NSLock()
    private weak var sink: RegionIngress?
    private weak var wake: LiveWake?
    private var stamp: UInt64 = 0
    private var cleanupCounter: UInt64 = 0
    private var cleanups: [Cleanup] = []

    public init() {
        Self.idLock.lock()
        id = Self.nextID
        Self.nextID += 1
        Self.idLock.unlock()
    }

    deinit {
        disconnect()
    }

    public var generation: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return stamp
    }

    public var isMounted: Bool { generation & 1 != 0 }

    public var key: RetainedKey? {
        let stamp = generation
        return stamp & 1 == 0 ? nil : RetainedKey(id: id, generation: stamp)
    }

    public var liveSubscriptions: Int {
        lock.lock()
        defer { lock.unlock() }
        return stamp & 1 == 0 ? 0 : cleanups.count + 1
    }

    internal var estimatedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        typealias Storage = (UInt64, NSLock, RegionIngress?, LiveWake?, UInt64, UInt64, [Cleanup])
        return MemoryLayout<Storage>.stride + PaintKeep.bytes(cleanups)
    }

    @discardableResult public func invalidate() -> Bool { invalidate(nil) }

    public func token() -> RegionToken {
        RegionToken(id: id, pinnedGeneration: nil, owner: self)
    }

    public func mountToken() -> RegionToken? {
        guard let key else { return nil }
        return RegionToken(id: id, pinnedGeneration: key.generation, owner: self)
    }

    /// Install a one-shot cleanup, returning nil for an unmounted owner or
    /// when the per-mount subscription limit has been reached.
    @discardableResult public func onUnmount(_ callback: @escaping @Sendable () -> Void) -> RegionSubscription? {
        lock.lock()
        defer { lock.unlock() }
        guard stamp & 1 != 0, cleanups.count < Self.maxCleanupsPerMount else { return nil }
        cleanupCounter += 1
        cleanups.append(Cleanup(id: cleanupCounter, run: callback))
        return RegionSubscription(owner: self, generation: stamp, cleanupID: cleanupCounter)
    }

    fileprivate func containsCleanup(_ id: UInt64, generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == stamp && cleanups.contains { $0.id == id }
    }

    fileprivate func cancelCleanup(_ id: UInt64, generation: UInt64) -> Bool {
        lock.lock()
        guard generation == stamp, let index = cleanups.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        let removed = cleanups.remove(at: index)
        lock.unlock()
        // A captured object's deinit may re-enter this owner.
        withExtendedLifetime(removed) {}
        return true
    }

    fileprivate func invalidate(_ expected: UInt64?) -> Bool {
        lock.lock()
        guard stamp & 1 != 0, expected == nil || expected == stamp, let sink else {
            lock.unlock()
            return false
        }
        sink.push(RetainedKey(id: id, generation: stamp))
        let wake = wake
        lock.unlock()
        wake?.notify()
        return true
    }

    /// Keep the first live window's subscription on a dual-window mount.
    internal func mount(in queue: RegionIngress, samePath: Bool, wake: LiveWake) -> UInt64? {
        lock.lock()
        if let sink, sink !== queue {
            lock.unlock()
            return nil
        }
        var pending: [Cleanup] = []
        if !samePath || sink !== queue || stamp & 1 == 0 {
            if stamp & 1 != 0 { pending = detachLocked() }
            stamp += 1
            sink = queue
        }
        self.wake = wake
        let mounted = stamp
        lock.unlock()
        for cleanup in pending { cleanup.run() }
        return mounted
    }

    private func detachLocked() -> [Cleanup] {
        stamp += 1
        sink?.purge(id)
        sink = nil
        wake = nil
        let pending = cleanups
        cleanups = []
        return pending
    }

    internal func disconnect(generation: UInt64? = nil) {
        lock.lock()
        guard stamp & 1 != 0, generation == nil || generation == stamp else {
            lock.unlock()
            return
        }
        let pending = detachLocked()
        lock.unlock()
        for cleanup in pending { cleanup.run() }
    }

    public func view<State>(
        _ key: String,
        _ build: @escaping (State, inout Cx<State>) -> El<State>
    ) -> El<State> {
        El<State>(direction: .row).key(key).retained(self, build)
    }

    public func viewFrom<State, Input>(
        _ key: String, project: @escaping (State) -> Input,
        _ build: @escaping (Input, inout Cx<State>) -> El<State>
    ) -> El<State> {
        view(key) { state, cx in build(project(state), &cx) }
    }
}

internal final class RetainedSpec<State> {
    let id: UInt64
    weak var owner: RetainedRegion?
    let provided: ProvidedScope?
    let build: (State, inout Cx<State>) -> El<State>

    init(_ owner: RetainedRegion, _ build: @escaping (State, inout Cx<State>) -> El<State>) {
        id = owner.id
        self.owner = owner
        provided = captureProvided()
        self.build = build
    }
}

public extension El {
    /// Mount a repeatable child builder in a keyed container.
    func retained(
        _ region: RetainedRegion,
        _ build: @escaping (State, inout Cx<State>) -> El<State>
    ) -> Self {
        var copy = self
        copy.ensureCold().retainedRegion = RetainedSpec(region, build)
        return copy
    }
}

public extension Tx {
    /// Enqueue a targeted rebuild, leaving the normal commit policy intact.
    mutating func invalidateRegion(_ token: RegionToken) {
        retainedInvalidations.append(token)
    }

    /// This handler only changed state read by its targeted regions. Omit
    /// the root rebuild if all tokens belong to the current window.
    mutating func retainedOnly(_ token: RegionToken) {
        invalidateRegion(token)
        retainedOnlyRequested = true
    }
}
