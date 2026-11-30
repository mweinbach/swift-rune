import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

// MARK: - Configure Gate & Parked Resolves (`pipeline/completion.rs`, `#1589`)

/// Synchronizes surface configuration against asynchronous timestamp-resolve submissions (`#1589`).
public final class SurfaceConfigureGate: @unchecked Sendable {
    private let lock = NSLock()
    private var configuringCount: Int = 0

    public init() {}

    /// Marks the start of a surface configuration section; returns a token to balance via `endConfigure()`.
    public func beginConfigure() {
        lock.withLock { configuringCount += 1 }
    }

    public func endConfigure() {
        lock.withLock { configuringCount = max(0, configuringCount - 1) }
    }

    public var isConfiguring: Bool {
        lock.withLock { configuringCount > 0 }
    }

    /// Runs `body` only when no surface is currently being configured, returning `true` if executed.
    @discardableResult
    public func trySubmit(_ body: () -> Void) -> Bool {
        lock.lock()
        guard configuringCount == 0 else {
            lock.unlock()
            return false
        }
        body()
        lock.unlock()
        return true
    }
}

/// Work a completion callback has to submit, parked until surface configuration completes (`#1589`).
public final class ParkedResolves<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [T] = []

    public init() {}

    public func park(_ item: T) {
        lock.withLock { waiting.append(item) }
    }

    public var pendingCount: Int {
        lock.withLock { waiting.count }
    }

    /// Hands all parked items to `submit` in FIFO order unless `gate` reports an active configure.
    /// Returns `true` when nothing remains parked.
    @discardableResult
    public func flush(gate: SurfaceConfigureGate, submit: ([T]) -> Void) -> Bool {
        if lock.withLock({ waiting.isEmpty }) {
            return true
        }
        return gate.trySubmit {
            let items: [T] = lock.withLock {
                let copy = waiting
                waiting.removeAll(keepingCapacity: true)
                return copy
            }
            if !items.isEmpty {
                submit(items)
            }
        }
    }
}

// MARK: - Completion Worker & Read Worker (`pipeline/completion.rs`, `#1500`, `#1620`, `#2055`)

/// Poll outcome for `SurfaceCompletionWorker`.
public enum SurfacePollStatus: Sendable, Equatable {
    case queueEmpty
    case pollAgain
    case deviceLost
}

/// Coalesced wakeup handle for `SurfaceCompletionWorker`. Holding a reference never blocks `stop()`.
public final class SurfaceCompletionWake: @unchecked Sendable {
    fileprivate enum Signal: Equatable {
        case idle
        case pending
        case polling(rewake: Bool)
        case stopped
    }

    fileprivate let condition = NSCondition()
    fileprivate var signal: Signal = .idle
    fileprivate var exited: Bool = false

    fileprivate init() {}

    public func wake() {
        condition.lock()
        switch signal {
        case .idle:
            signal = .pending
            condition.signal()
        case .polling:
            signal = .polling(rewake: true)
        case .pending, .stopped:
            break
        }
        condition.unlock()
    }

    public var isStopped: Bool {
        condition.lock()
        defer { condition.unlock() }
        return signal == .stopped
    }

    public func waitStopped(timeoutSeconds: Double = 5.0) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while signal != .stopped || !exited {
            if !condition.wait(until: deadline) {
                return signal == .stopped && exited
            }
        }
        return true
    }
}

/// Background worker that polls GPU work after video submissions and stops/joins cleanly before device teardown (`#1500`).
public final class SurfaceCompletionWorker: @unchecked Sendable {
    private static let activeWorkerKey = "rune.surfaceCompletionWorker.active"

    public let wakeHandle: SurfaceCompletionWake
    private let lock = NSLock()
    private var workerThread: Thread?

    /// Creates a degraded stopped worker matching failed thread-spawn degradation (`3462ac124`).
    public static func degradedStopped() -> SurfaceCompletionWorker {
        SurfaceCompletionWorker(degraded: true)
    }

    private init(degraded _: Bool) {
        let shared = SurfaceCompletionWake()
        shared.condition.lock()
        shared.signal = .stopped
        shared.exited = true
        shared.condition.unlock()
        self.wakeHandle = shared
        self.workerThread = nil
    }

    public init(name: String = "rune-video-completion", poll: @escaping @Sendable () -> SurfacePollStatus) {
        let shared = SurfaceCompletionWake()
        self.wakeHandle = shared
        #if !os(WASI)
        let thread = Thread {
            let myId = ObjectIdentifier(shared)
            let prev = RuneExecutionContext.locals[Self.activeWorkerKey]
            RuneExecutionContext.locals[Self.activeWorkerKey] = myId
            defer {
                if let prev {
                    RuneExecutionContext.locals[Self.activeWorkerKey] = prev
                } else {
                    RuneExecutionContext.locals.removeObject(forKey: Self.activeWorkerKey)
                }
            }
            Self.runLoop(shared: shared, poll: poll)
        }
        thread.name = name
        self.workerThread = thread
        thread.start()
        #else
        shared.condition.lock()
        shared.signal = .stopped
        shared.exited = true
        shared.condition.unlock()
        #endif
    }

    deinit {
        stop()
    }

    public func wake() {
        wakeHandle.wake()
    }

    /// Signals stop and waits for the worker to exit so no poll can race device teardown (`#1500`).
    /// Safe to call multiple times or from a callback executing on the worker thread itself.
    public func stop() {
        wakeHandle.condition.lock()
        wakeHandle.signal = .stopped
        wakeHandle.condition.broadcast()
        wakeHandle.condition.unlock()

        let hadThread: Bool = lock.withLock {
            let had = workerThread != nil
            workerThread = nil
            return had
        }
        #if !os(WASI)
        let onOwnWorker = (RuneExecutionContext.locals[Self.activeWorkerKey] as? ObjectIdentifier)
            == ObjectIdentifier(wakeHandle)
        if hadThread && !onOwnWorker {
            _ = wakeHandle.waitStopped(timeoutSeconds: 5.0)
        }
        #endif
    }

    private static func runLoop(shared: SurfaceCompletionWake, poll: @Sendable () -> SurfacePollStatus) {
        defer {
            shared.condition.lock()
            shared.signal = .stopped
            shared.exited = true
            shared.condition.broadcast()
            shared.condition.unlock()
        }

        while true {
            shared.condition.lock()
            while shared.signal == .idle {
                shared.condition.wait()
            }
            switch shared.signal {
            case .stopped:
                shared.condition.unlock()
                return
            case .pending:
                shared.signal = .polling(rewake: false)
                shared.condition.broadcast()
                shared.condition.unlock()
            case .polling, .idle:
                shared.condition.unlock()
            }

            inner: while true {
                switch poll() {
                case .queueEmpty:
                    enum EmptyDecision {
                        case exit
                        case continuePolling
                        case goIdle
                    }
                    let decision: EmptyDecision = shared.condition.withLocked {
                        switch shared.signal {
                        case .stopped:
                            return .exit
                        case .polling(rewake: true):
                            shared.signal = .polling(rewake: false)
                            return .continuePolling
                        case .polling(rewake: false), .idle, .pending:
                            shared.signal = .idle
                            return .goIdle
                        }
                    }
                    switch decision {
                    case .exit:
                        return
                    case .continuePolling:
                        break
                    case .goIdle:
                        break inner
                    }
                case .pollAgain:
                    shared.condition.lock()
                    if shared.signal == .stopped {
                        shared.condition.unlock()
                        return
                    }
                    _ = shared.condition.wait(until: Date().addingTimeInterval(0.001))
                    if shared.signal == .stopped {
                        shared.condition.unlock()
                        return
                    }
                    if case .polling = shared.signal {
                        shared.signal = .polling(rewake: false)
                    }
                    shared.condition.unlock()
                case .deviceLost:
                    return
                }
            }
        }
    }
}

private extension NSCondition {
    func withLocked<R>(_ body: () -> R) -> R {
        lock()
        defer { unlock() }
        return body()
    }
}

/// FIFO GPU readback/dmabuf completion worker that stops and joins before releasing its device (`#1620`).
public final class SurfaceReadWorker<T: Sendable>: @unchecked Sendable {
    private enum QueueState {
        case running([T])
        case stopping
        case stopped
    }

    /// Separate shared state captured by the worker thread so dropping `SurfaceReadWorker`
    /// without an explicit `stop()` still invokes `deinit` and terminates the OS thread.
    private final class Shared: @unchecked Sendable {
        let condition = NSCondition()
        var state: QueueState = .running([])
        var exited: Bool = false

        func waitStopped(timeoutSeconds: Double = 5.0) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while !exited {
                if !condition.wait(until: deadline) { return exited }
            }
            return true
        }
    }

    private static var activeWorkerKey: String { "rune.surfaceReadWorker.active" }
    private let shared = Shared()
    private let threadLock = NSLock()
    private var workerThread: Thread?

    /// Spawns a named FIFO worker; `run` returns `false` to break (e.g., on device loss).
    public init(name: String = "rune-dmabuf-read", run: @escaping @Sendable (T) -> Bool) {
        #if !os(WASI)
        let shared = self.shared
        let thread = Thread {
            let myId = ObjectIdentifier(shared)
            let prev = RuneExecutionContext.locals[Self.activeWorkerKey]
            RuneExecutionContext.locals[Self.activeWorkerKey] = myId
            defer {
                if let prev {
                    RuneExecutionContext.locals[Self.activeWorkerKey] = prev
                } else {
                    RuneExecutionContext.locals.removeObject(forKey: Self.activeWorkerKey)
                }
            }
            Self.runQueue(shared: shared, run: run)
        }
        thread.name = name
        self.workerThread = thread
        thread.start()
        #else
        shared.state = .stopped
        shared.exited = true
        #endif
    }

    deinit {
        stop()
    }

    /// Enqueues `item` if running; returns `false` once stopping or stopped.
    @discardableResult
    public func send(_ item: T) -> Bool {
        shared.condition.lock()
        defer { shared.condition.unlock() }
        if case .running(var queue) = shared.state {
            queue.append(item)
            shared.state = .running(queue)
            shared.condition.signal()
            return true
        }
        return false
    }

    public var isStopped: Bool {
        shared.condition.lock()
        defer { shared.condition.unlock() }
        if case .stopped = shared.state { return shared.exited }
        return false
    }

    public func waitStopped(timeoutSeconds: Double = 5.0) -> Bool {
        shared.waitStopped(timeoutSeconds: timeoutSeconds)
    }

    /// Signals stop, drops any unpolled items outside the lock, and waits for the worker to exit (`#1620`).
    public func stop() {
        let pending: [T] = shared.condition.withLocked {
            switch shared.state {
            case .running(let queue):
                shared.state = .stopping
                shared.condition.broadcast()
                return queue
            case .stopping:
                shared.condition.broadcast()
                return []
            case .stopped:
                return []
            }
        }
        let hadThread: Bool = threadLock.withLock {
            let had = workerThread != nil
            workerThread = nil
            return had
        }
        #if !os(WASI)
        let onOwnWorker = (RuneExecutionContext.locals[Self.activeWorkerKey] as? ObjectIdentifier)
            == ObjectIdentifier(shared)
        if hadThread && !onOwnWorker {
            _ = shared.waitStopped(timeoutSeconds: 5.0)
        }
        #endif
        withExtendedLifetime(pending) {}
    }

    private static func runQueue(shared: Shared, run: @Sendable (T) -> Bool) {
        defer {
            let pending: [T] = shared.condition.withLocked {
                let leftovers: [T]
                if case .running(let q) = shared.state { leftovers = q } else { leftovers = [] }
                shared.state = .stopped
                shared.exited = true
                shared.condition.broadcast()
                return leftovers
            }
            withExtendedLifetime(pending) {}
        }

        while true {
            let nextItem: T? = shared.condition.withLocked {
                while true {
                    switch shared.state {
                    case .stopping, .stopped:
                        return nil
                    case .running(var queue):
                        if !queue.isEmpty {
                            let item = queue.removeFirst()
                            shared.state = .running(queue)
                            return item
                        }
                        shared.condition.wait()
                    }
                }
            }
            guard let item = nextItem else { return }
            if !run(item) {
                return
            }
        }
    }
}

// MARK: - Uniform Cache & Timing Buffer Pool (`pipeline/frame.rs`, `r482`)

/// Tracks the last uploaded uniform bytes alongside a `stagingLost` generation so identical
/// frames skip redundant GPU writes while staying coherent with viewport target updates (`r482`).
public struct SurfaceUniformCache: Sendable, Equatable {
    private var bytes: [UInt8]?
    private var stagingLost: UInt64

    public init(bytes: [UInt8]? = nil, stagingLost: UInt64 = 0) {
        self.bytes = bytes
        self.stagingLost = stagingLost
    }

    public mutating func invalidate() {
        bytes = nil
    }

    /// Returns `true` when `next` must be uploaded to the GPU uniform buffer.
    @discardableResult
    public mutating func updateFull(_ next: [UInt8], stagingLost: UInt64) -> Bool {
        if bytes == next && self.stagingLost == stagingLost {
            return false
        }
        bytes = next
        self.stagingLost = stagingLost
        return true
    }

    /// Updates the leading 16-byte viewport slice, returning `true` when those bytes must upload.
    /// When `stagingLost` grew since the last full upload, keeps the prior `stagingLost` so the
    /// next `updateFull` still resends the trailing bytes.
    @discardableResult
    public mutating func updateViewport(_ viewport16: [UInt8], stagingLost: UInt64) -> Bool {
        guard viewport16.count == 16 else { return true }
        guard var current = bytes, current.count >= 16 else {
            return true
        }
        if self.stagingLost == stagingLost && Array(current.prefix(16)) == viewport16 {
            return false
        }
        current.replaceSubrange(0..<16, with: viewport16)
        bytes = current
        return true
    }
}

/// Bounded reusable pool for deferred GPU timing buffer pairs (capped at 8 slots, `r482`).
public final class SurfaceTimingBufferPool<Pair: Sendable>: @unchecked Sendable {
    public static var maxSlots: Int { 8 }

    private let lock = NSLock()
    private var free: [Pair] = []
    private var allocatedCount: Int = 0

    public init() {}

    public var allocatedPairs: Int { lock.withLock { allocatedCount } }
    public var pooledPairs: Int { lock.withLock { free.count } }

    public func acquire(fits: (Pair) -> Bool = { _ in true }, create: () -> Pair) -> Pair {
        let reused: Pair? = lock.withLock {
            if let idx = free.lastIndex(where: fits) {
                return free.remove(at: idx)
            }
            allocatedCount += 1
            return nil
        }
        return reused ?? create()
    }

    public func recycle(_ pair: Pair) {
        let overflow: Pair? = lock.withLock {
            if free.count < Self.maxSlots {
                free.append(pair)
                return nil
            }
            return pair
        }
        withExtendedLifetime(overflow) {}
    }
}

// MARK: - Compositor GPU Texture Exposure (`ImportedSurface`, `#2568`)

/// A `NativeSurface`'s current frame imported as GPU texture plane(s) for compositors (`#2568`).
public struct ImportedSurface: @unchecked Sendable {
    #if canImport(Metal)
    private let texturePlanes: [MTLTexture]
    #endif
    public let frameId: UInt64
    public let revision: UInt64
    public let size: (UInt32, UInt32)
    public let format: SurfacePixelFormat
    public let color: SurfaceColorInfo
    public let orient: Orient
    public let mirrored: Bool

    #if canImport(Metal)
    public init(
        textures: [MTLTexture],
        frameId: UInt64,
        revision: UInt64,
        size: (UInt32, UInt32),
        format: SurfacePixelFormat,
        color: SurfaceColorInfo,
        orient: Orient,
        mirrored: Bool
    ) {
        self.texturePlanes = textures
        self.frameId = frameId
        self.revision = revision
        self.size = size
        self.format = format
        self.color = color
        self.orient = orient
        self.mirrored = mirrored
    }

    /// Imported Metal texture plane(s): 1 plane for BGRA/RGBA, 2 planes (Y + CbCr) for NV12.
    public var planes: [MTLTexture] {
        switch format {
        case .bgra, .rgba: return Array(texturePlanes.prefix(1))
        case .nv12Video, .nv12Full: return Array(texturePlanes.prefix(2))
        }
    }

    /// Plane 0 (`bgra8Unorm`/`rgba8Unorm` or NV12 `r8Unorm` luma).
    public var texture: MTLTexture { texturePlanes[0] }

    /// Plane 1 (`rg8Unorm` interleaved CbCr for NV12, `nil` for BGRA/RGBA).
    public var chroma: MTLTexture? {
        switch format {
        case .bgra, .rgba: return nil
        case .nv12Video, .nv12Full: return texturePlanes.count > 1 ? texturePlanes[1] : nil
        }
    }
    #else
    public init(
        frameId: UInt64,
        revision: UInt64,
        size: (UInt32, UInt32),
        format: SurfacePixelFormat,
        color: SurfaceColorInfo,
        orient: Orient,
        mirrored: Bool
    ) {
        self.frameId = frameId
        self.revision = revision
        self.size = size
        self.format = format
        self.color = color
        self.orient = orient
        self.mirrored = mirrored
    }
    #endif

    /// Upright dimensions `(width, height)` in pixels after applying `orient`.
    public var uprightSize: (UInt32, UInt32) {
        orient.upright(width: size.0, height: size.1)
    }
}
