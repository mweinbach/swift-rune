import Foundation

/// A native handle uses ARC. A WebGPU bridge can opt into immediate
/// destruction once the last unsubmitted command using this handle closes.
public protocol StagingDestroyable: AnyObject, Sendable {
    func destroy()
}

/// The address of the encoder object is stable even when its reference moves.
public func encoderKey(_ encoder: any StagingCommandEncoder) -> UInt64 {
    UInt64(UInt(bitPattern: ObjectIdentifier(encoder)))
}

/// Track a distinct generation of every encoder. At retirement, capture only
/// those currently open so an unrelated later encoder never delays cleanup.
struct DeferRegistry<Resource> {
    enum Callback: Sendable { case guarded, external }
    final class Token: Sendable {
        let callback: Callback
        init(_ callback: Callback) { self.callback = callback }
    }
    private struct Pending {
        var resource: Resource
        var waiting: Set<ObjectIdentifier>
    }

    private var active: [UInt64: Token] = [:]
    private var pending: [Pending] = []
    var activeEncoders: Int { active.count }
    var retiredCount: Int { pending.count }

    mutating func beginGuardedEncoder(_ key: UInt64) -> Bool {
        guard active[key] == nil else { return false }
        active[key] = Token(.guarded)
        return true
    }

    mutating func beginExternalEncoder(_ key: UInt64) -> Token? {
        guard active[key] == nil else { return nil }
        let token = Token(.external)
        active[key] = token
        return token
    }

    mutating func retire(_ resource: Resource) -> Resource? {
        if active.isEmpty { return resource }
        pending.append(Pending(resource: resource, waiting: Set(active.values.map(ObjectIdentifier.init))))
        return nil
    }

    mutating func endEncoder(_ key: UInt64, token: Token) -> [Resource] {
        guard token.callback == .external, active[key] === token else { return [] }
        return finishEncoder(key)
    }

    mutating func finishEncoder(_ key: UInt64) -> [Resource] {
        guard let token = active.removeValue(forKey: key) else { return [] }
        let id = ObjectIdentifier(token)
        var ready: [Resource] = []
        for i in pending.indices {
            pending[i].waiting.remove(id)
            if pending[i].waiting.isEmpty { ready.append(pending[i].resource) }
        }
        pending.removeAll { $0.waiting.isEmpty }
        return ready
    }
}

#if os(WASI)
private final class WebRetirements: @unchecked Sendable {
    typealias Registry = DeferRegistry<any StagingDestroyable>
    static let shared = WebRetirements()
    private let lock = NSLock()
    private var registry = Registry()

    private final class Guard: Sendable {
        let key: UInt64
        let token: Registry.Token

        init(_ key: UInt64, _ token: Registry.Token) {
            self.key = key
            self.token = token
        }

        deinit { finish() }
        func finish() { WebRetirements.shared.finish(key, token: token) }
    }

    func registerGuarded(_ key: UInt64) {
        _ = lock.withLock { registry.beginGuardedEncoder(key) }
    }

    func track(_ encoder: any StagingCommandEncoder) {
        let key = encoderKey(encoder)
        guard let token = lock.withLock({ registry.beginExternalEncoder(key) }) else { return }
        let use = Guard(key, token)
        encoder.onSubmittedWorkDone { _ in use.finish() }
    }

    func finish(_ key: UInt64, token: Registry.Token? = nil) {
        let batch = lock.withLock {
            if let token { return registry.endEncoder(key, token: token) }
            return registry.finishEncoder(key)
        }
        // Bridge calls may reenter the allocator or submit another encoder.
        for handle in batch { handle.destroy() }
    }

    func retire(_ value: AnyObject) {
        guard let handle = value as? any StagingDestroyable else { return }
        let immediate = lock.withLock { registry.retire(handle) }
        immediate?.destroy()
    }
}
#endif

/// Use only when the owner will flush after submit or abandonment. External
/// encoders continue to install one completion callback on first use.
public func registerGuardedEncoder(_ encoder: any StagingCommandEncoder) -> UInt64 {
    let key = encoderKey(encoder)
    #if os(WASI)
    WebRetirements.shared.registerGuarded(key)
    #endif
    return key
}

public func trackEncoder(_ encoder: any StagingCommandEncoder) {
    #if os(WASI)
    WebRetirements.shared.track(encoder)
    #endif
}

/// Flush after the queue accepts the command buffer, or after abandoning
/// the encoder without submitting it.
public func flushRetiredForEncoder(_ key: UInt64) {
    #if os(WASI)
    WebRetirements.shared.finish(key)
    #endif
}

/// Owns one encoder from creation through submission or abandonment. On
/// WebGPU, staging a copy while this guard is live does not install an extra
/// queue completion callback. Do not submit or retain the raw encoder beyond
/// the lifetime of its guard.
public struct TrackedEncoder: ~Copyable, Sendable {
    public let encoder: any StagingCommandEncoder
    private let key: UInt64
    private var open = true

    /// Transfer responsibility for a previously unguarded encoder.
    public init(_ encoder: any StagingCommandEncoder) {
        self.encoder = encoder
        self.key = registerGuardedEncoder(encoder)
    }

    public init(on backend: any StagingBackend) {
        self.init(backend.createCommandEncoder())
    }

    public consuming func submit(to backend: any StagingBackend) {
        backend.submit(encoder)
        open = false
        flushRetiredForEncoder(key)
    }

    deinit {
        if open { flushRetiredForEncoder(key) }
    }
}

extension StagingBackend {
    public func createTrackedEncoder() -> TrackedEncoder {
        TrackedEncoder(createCommandEncoder())
    }

    public func submitTracked(_ tracked: consuming TrackedEncoder) {
        tracked.submit(to: self)
    }
}

public func retireTexture(_ texture: any StagingTextureHandle) {
    #if os(WASI)
    WebRetirements.shared.retire(texture)
    #endif
}

public func retireBuffer(_ buffer: any StagingBufferHandle) {
    #if os(WASI)
    WebRetirements.shared.retire(buffer)
    #endif
}

/// Sole owner of a staging texture. Copied handles are for borrowing by
/// encoders. Use intoInner to transfer responsibility for destruction.
public struct OwnedTexture<Handle: StagingTextureHandle>: ~Copyable, Sendable {
    private var raw: Handle?
    public init(_ texture: Handle) { raw = texture }
    public var handle: Handle { raw! }
    public func cloneHandle() -> Handle { handle }
    public func asRef() -> Handle { handle }
    public consuming func intoInner() -> Handle {
        let value = handle
        raw = nil
        return value
    }
    public static func == (lhs: borrowing Self, rhs: borrowing Self) -> Bool { lhs.handle === rhs.handle }
    public static func == (lhs: borrowing Self, rhs: Handle) -> Bool { lhs.handle === rhs }
    deinit { if let raw { retireTexture(raw) } }
}

/// Sole owner of a staging buffer. Its only stored field is a nullable handle.
public struct OwnedBuffer<Handle: StagingBufferHandle>: ~Copyable, Sendable {
    private var raw: Handle?
    public init(_ buffer: Handle) { raw = buffer }
    public var handle: Handle { raw! }
    public func cloneHandle() -> Handle { handle }
    public func asRef() -> Handle { handle }
    public consuming func intoInner() -> Handle {
        let value = handle
        raw = nil
        return value
    }
    public static func == (lhs: borrowing Self, rhs: borrowing Self) -> Bool { lhs.handle === rhs.handle }
    public static func == (lhs: borrowing Self, rhs: Handle) -> Bool { lhs.handle === rhs }
    deinit { if let raw { retireBuffer(raw) } }
}
