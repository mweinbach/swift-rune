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

/// Space out busy polls until new work arrives. Resetting before a fresh
/// submission keeps that first completion responsive even after a long wait.
internal struct SurfacePollBackoff {
    private var delay = 1

    mutating func reset() { delay = 1 }

    mutating func nextMilliseconds() -> Int {
        defer { delay = delay == 1 ? 4 : 8 }
        return delay
    }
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
    fileprivate var poll: (@Sendable () throws -> SurfacePollStatus)?

    fileprivate init() {}

    public func wake() {
        condition.lock()
        switch signal {
        case .idle:
            signal = .pending
            condition.broadcast()
        case .polling(rewake: false):
            signal = .polling(rewake: true)
            condition.broadcast()
        case .polling(rewake: true), .pending, .stopped:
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

    public init(name: String = "rune-video-completion", poll: @escaping @Sendable () throws -> SurfacePollStatus) {
        let shared = SurfaceCompletionWake()
        self.wakeHandle = shared
        #if !os(WASI)
        shared.poll = poll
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
            Self.runLoop(shared: shared)
            // The closure can own the last device reference. Release it before
            // reporting a joined worker, outside the wake mutex.
            shared.poll = nil
            shared.condition.lock()
            shared.signal = .stopped
            shared.exited = true
            shared.condition.broadcast()
            shared.condition.unlock()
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

        lock.withLock { workerThread = nil }
        #if !os(WASI)
        let onOwnWorker = (RuneExecutionContext.locals[Self.activeWorkerKey] as? ObjectIdentifier)
            == ObjectIdentifier(wakeHandle)
        if !onOwnWorker {
            wakeHandle.condition.lock()
            while !wakeHandle.exited { wakeHandle.condition.wait() }
            wakeHandle.condition.unlock()
        }
        #endif
    }

    private static func runLoop(shared: SurfaceCompletionWake) {
        guard let poll = shared.poll else { return }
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

            var backoff = SurfacePollBackoff()
            inner: while true {
                guard let status = try? poll() else { return }
                switch status {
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
                        backoff.reset()
                    case .goIdle:
                        break inner
                    }
                case .pollAgain:
                    shared.condition.lock()
                    if shared.signal == .stopped {
                        shared.condition.unlock()
                        return
                    }
                    if shared.signal == .polling(rewake: false) {
                        let delay = Double(backoff.nextMilliseconds()) / 1000
                        let deadline = Date().addingTimeInterval(delay)
                        while shared.signal == .polling(rewake: false) {
                            if !shared.condition.wait(until: deadline) { break }
                        }
                    }
                    if shared.signal == .stopped {
                        shared.condition.unlock()
                        return
                    }
                    if shared.signal == .polling(rewake: true) {
                        shared.signal = .polling(rewake: false)
                        backoff.reset()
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
        case running
        case stopping
        case stopped
    }

    /// Separate shared state captured by the worker thread so dropping `SurfaceReadWorker`
    /// without an explicit `stop()` still invokes `deinit` and terminates the OS thread.
    private final class Shared: @unchecked Sendable {
        let condition = NSCondition()
        var state: QueueState = .running
        var queue: [T?] = []
        var head = 0
        var exited: Bool = false
        var run: (@Sendable (T) throws -> Bool)?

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
    public init(name: String = "rune-dmabuf-read", run: @escaping @Sendable (T) throws -> Bool) {
        #if !os(WASI)
        let shared = self.shared
        shared.run = run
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
            Self.runQueue(shared: shared)
            shared.run = nil
            Self.finish(shared)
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
        if case .running = shared.state {
            shared.queue.append(item)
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
        let pending = Self.stopAccepting(shared)
        threadLock.withLock { workerThread = nil }
        #if !os(WASI)
        let onOwnWorker = (RuneExecutionContext.locals[Self.activeWorkerKey] as? ObjectIdentifier)
            == ObjectIdentifier(shared)
        if !onOwnWorker {
            shared.condition.lock()
            while !shared.exited { shared.condition.wait() }
            shared.condition.unlock()
        }
        #endif
        withExtendedLifetime(pending) {}
    }

    /// Drop queued items outside the lock. Their deinitializers may call
    /// send() or stop() on the same worker.
    private static func stopAccepting(_ shared: Shared) -> [T?] {
        shared.condition.withLocked {
            guard case .running = shared.state else { return [] }
            shared.state = .stopping
            let pending = shared.queue
            shared.queue = []
            shared.head = 0
            shared.condition.broadcast()
            return pending
        }
    }

    private static func finish(_ shared: Shared) {
        _ = stopAccepting(shared)
        shared.condition.lock()
        shared.state = .stopped
        shared.exited = true
        shared.condition.broadcast()
        shared.condition.unlock()
    }

    private static func runQueue(shared: Shared) {
        guard let run = shared.run else { return }
        while true {
            let nextItem: T? = shared.condition.withLocked {
                while case .running = shared.state {
                    if shared.head == shared.queue.count {
                        shared.condition.wait()
                        continue
                    }
                    let item = shared.queue[shared.head]
                    shared.queue[shared.head] = nil
                    shared.head += 1
                    // Amortize compaction for video streams with many pending
                    // fences. Each dequeued item releases immediately.
                    if shared.head == shared.queue.count {
                        shared.queue.removeAll(keepingCapacity: true)
                        shared.head = 0
                    } else if shared.head >= 256 && shared.head >= shared.queue.count / 2 {
                        shared.queue.removeFirst(shared.head)
                        shared.head = 0
                    }
                    return item
                }
                return nil
            }
            guard let item = nextItem, (try? run(item)) == true else { return }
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
    internal var handle: (any VideoFrameHandle)?
    internal var capturedFrame: NativeSurfaceVideoFrame?
    public var hasProducerFence: Bool { capturedFrame?.producerFence != nil }
    public var display: DisplayGeometry? {
        if let handle { return handle.display }
        return try? DisplayGeometry(codedSize: size, orient: orient)
    }
    #if canImport(Metal)
    private let texturePlanes: [MTLTexture]
    #if canImport(CoreVideo) && canImport(IOSurface)
    internal var retainedPlanes: RetainedPlaneToken?
    #endif
    #endif
    public let frameId: UInt64
    public let revision: UInt64
    public let size: (UInt32, UInt32)
    public let format: SurfacePixelFormat
    public let color: SurfaceColorInfo
    public internal(set) var hdrPeakNits: Float?
    public let orient: Orient
    public internal(set) var mirrored: Bool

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

    /// Queue the source's Metal wait before sampling a direct import.
    @discardableResult
    public func encodeWait(on commandBuffer: MTLCommandBuffer) -> Bool {
        guard let fence = capturedFrame?.producerFence, fence.tryIsSignaled() != true else { return false }
        return fence.encodeWait(on: commandBuffer)
    }

    /// Transfer a strong reference to the imported planes to a command
    /// buffer. This also retains any producer release hook until completion.
    public func retainUntilCompleted(_ commandBuffer: MTLCommandBuffer) {
        let captured = self
        commandBuffer.addCompletedHandler { _ in withExtendedLifetime(captured) {} }
    }

    /// One packed texture or the pair of luma and interleaved chroma textures.
    public var planes: [MTLTexture] { Array(texturePlanes.prefix(format.isBiplanar ? 2 : 1)) }

    public var texture: MTLTexture { texturePlanes[0] }

    public var chroma: MTLTexture? {
        format.isBiplanar && texturePlanes.count > 1 ? texturePlanes[1] : nil
    }
    #else
    /// Immutable plane copies on a software importer, tightly packed in
    /// the source pixel format. A packed image has one plane.
    public internal(set) var planes: [Data] = []
    #if canImport(CRuneGL)
    /// Present when the caller supplied a GL context. For GPU-only imports
    /// the texture names are available here and byte planes remain empty.
    public internal(set) var glTextures: OpenGLSurfacePlanes?
    #endif
    public var texture: Data? { planes.first }
    public var chroma: Data? { format.isBiplanar && planes.count > 1 ? planes[1] : nil }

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

    public var displaySize: (UInt32, UInt32) { uprightSize }
    public var displayWidth: UInt32 { uprightSize.0 }
    public var displayHeight: UInt32 { uprightSize.1 }
    public var displayGeometry: DisplayGeometry? { display }
    public var crop: CropRect { display?.crop ?? .full(size) }
    public var sampleAspect: SampleAspect { display?.sampleAspect ?? .square }

    /// Upright dimensions after cropping, pixel aspect correction, and orientation.
    public var uprightSize: (UInt32, UInt32) {
        handle?.display.displaySize ?? orient.upright(width: size.0, height: size.1)
    }
}
