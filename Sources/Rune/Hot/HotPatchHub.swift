// crates/rune/src/hot.rs
import Foundation

/// Process-wide patch notifications are shared by all interested windows.
/// Swift plug-ins can also use a private hub for a single workspace.
public final class HotPatchHub: @unchecked Sendable {
    public static let shared = HotPatchHub()
    private let lock = NSLock()
    private var revision: UInt64 = 0
    private var next: UInt64 = 0
    private var listeners: [UInt64: Waker] = [:]
    private var active: Bool

    public init() {
        #if os(WASI)
        active = false
        #else
        active = ProcessInfo.processInfo.environment["RUNE_HOT"] == "1"
        #endif
    }

    public func enable() { lock.withLock { active = true } }
    public var enabled: Bool { lock.withLock { active } }
    public var generation: UInt64 { lock.withLock { revision } }

    /// Wake after publishing and releasing the lock. A callback may remove
    /// its own window or install a new one.
    public func patched() {
        let snapshot = lock.withLock {
            revision &+= 1
            return Array(listeners.values)
        }
        for wake in snapshot { wake.wake() }
    }

    public func connect(wake: Waker) -> HotPatchSession {
        lock.withLock {
            next &+= 1
            listeners[next] = wake
            return HotPatchSession(hub: self, id: next, seen: revision)
        }
    }

    fileprivate func remove(_ id: UInt64) {
        let old = lock.withLock { listeners.removeValue(forKey: id) }
        withExtendedLifetime(old) {}
    }

    /// Guarded remote runners can park a freshly built executable for a
    /// desktop host. No executable is launched here.
    static func parkIfRequested(_ args: ToolingArgs, environment: [String: String],
                                executable: String?) throws -> Bool {
        guard args.hotEnabled || environment["RUNE_HOT"] == "1",
              let path = environment["RUNE_HOT_PARK"] else { return false }
        guard environment["RUNE_DEV_GUARDED"] != nil else {
            throw HotIOError("RUNE_HOT_PARK requires a guarded developer launch")
        }
        guard let executable, !executable.isEmpty else {
            throw HotIOError("Cannot resolve the executable for the desktop runner")
        }
        try HotSnapshotIO.atomicWrite(path: path, data: Data(executable.utf8)).get()
        return true
    }
}

/// One cursor per window, consumed only when the runtime starts a frame.
public final class HotPatchSession {
    private let hub: HotPatchHub
    private let id: UInt64
    public private(set) var seen: UInt64

    fileprivate init(hub: HotPatchHub, id: UInt64, seen: UInt64) {
        self.hub = hub
        self.id = id
        self.seen = seen
    }

    public var pending: Bool { hub.generation != seen }

    @discardableResult
    public func changed() -> Bool {
        let current = hub.generation
        guard current != seen else { return false }
        seen = current
        return true
    }

    deinit { hub.remove(id) }
}

extension Runtime {
    /// Join the host's patch stream without altering Swift's direct
    /// hotSwap(view:...) and AppHandle update APIs.
    public func enableHotPatches(from hub: HotPatchHub = .shared) {
        let session = hub.connect(wake: waker)
        hotPatchSession = session
        hotGeneration = max(hotGeneration, session.seen)
    }

    public func disableHotPatches() {
        hotPatchSession = nil
    }

    func consumeHotPatch(at now: Double) {
        guard let session = hotPatchSession, session.changed() else { return }
        hotSwap(at: now)
        // Rapid saves coalesce into a single rebuild but still report the
        // generation of the last save in the snapshot metadata.
        hotGeneration = max(hotGeneration, session.seen)
    }
}
