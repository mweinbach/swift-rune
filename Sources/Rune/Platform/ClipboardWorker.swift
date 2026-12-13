import Foundation

extension App {
    /// Idle timeout of the process-wide native clipboard worker. A nil timeout
    /// keeps the worker for the lifetime of the process after its first use.
    /// A selection owner or a pending secret clear keeps the worker alive.
    public func clipboardKeepAlive(_ duration: Duration?) -> Self {
        Clipboard.setKeepAlive(duration)
        return self
    }
}

extension Clipboard {
    public static var nativeWorkerStarted: Bool { workerStarted }

    /// Wipe only a concealed item that this application still owns.
    public static func clearSecretNow() { _ = shared.clearCurrentSecret() }

    /// Drain the native clipboard owner. A future request can reopen it.
    public static func shutdown() {
        #if os(Linux) || os(Windows) || os(macOS)
        shutdownNative()
        #elseif !os(WASI)
        ClipboardWorker.shared.shutdown()
        #endif
    }

    public static func setKeepAlive(_ duration: Duration?) {
        #if !os(WASI)
        ClipboardWorker.shared.keepAlive = duration
        #endif
    }

    public static var keepAlive: Duration? {
        #if os(WASI)
        return nil
        #else
        return ClipboardWorker.shared.keepAlive
        #endif
    }

    public static var workerStarted: Bool {
        #if os(WASI)
        return false
        #else
        return ClipboardWorker.shared.running
        #endif
    }
}

#if !os(WASI)
/// The native selection connection, any image encodes and the idle deadline
/// share one serial worker. Requests race retirement under the same lock.
/// A job arriving during connection shutdown starts a fresh session.
internal final class ClipboardWorker: @unchecked Sendable {
    #if os(Linux)
    static let shared = ClipboardWorker { LinuxSelectionWorker.shared.session }
    #else
    static let shared = ClipboardWorker()
    #endif

    struct Session: Sendable {
        let pump: @Sendable () -> Bool
        let close: @Sendable () -> Void
        let alive: @Sendable () -> Bool

        init(pump: @escaping @Sendable () -> Bool = { false },
             close: @escaping @Sendable () -> Void = {},
             alive: @escaping @Sendable () -> Bool = { true }) {
            self.pump = pump
            self.close = close
            self.alive = alive
        }
    }

    private let condition = NSCondition()
    private let open: @Sendable () -> Session
    private var timeout: Duration?
    private var thread: Thread?
    private var jobs: [@Sendable () -> Void] = []
    private var started: UInt64 = 0
    private var stopAfterBatch = false
    private var stopped: UInt64 = 0
    private var hold = false

    init(open: @escaping @Sendable () -> Session = { Session() }) { self.open = open }

    var keepAlive: Duration? {
        get { condition.withLock { timeout } }
        set {
            condition.withLock {
                let value = newValue.map { max(.zero, $0) }
                guard value != timeout else { return }
                timeout = value
                condition.broadcast()
            }
        }
    }

    var running: Bool { condition.withLock { thread != nil } }
    var starts: UInt64 { condition.withLock { started } }

    func setSecretHold(_ active: Bool) {
        condition.withLock {
            guard active != hold else { return }
            hold = active
            condition.broadcast()
        }
    }

    func wake() { condition.withLock { condition.broadcast() } }

    func submit(_ job: @escaping @Sendable () -> Void) {
        condition.withLock {
            jobs.append(job)
            if thread == nil {
                let owner = Thread { [self] in work() }
                owner.name = "Rune clipboard"
                thread = owner
                started &+= 1
                owner.start()
            }
            condition.signal()
        }
    }

    private final class Reply<T>: @unchecked Sendable {
        let condition = NSCondition()
        var value: T?
        func run(_ body: @Sendable () -> T) {
            let answer = body()
            condition.withLock {
                value = .some(answer)
                condition.signal()
            }
        }
        func wait(until end: Date) -> T? {
            condition.lock()
            defer { condition.unlock() }
            while value == nil && condition.wait(until: end) {}
            return value
        }

        func wait() -> T {
            condition.lock()
            defer { condition.unlock() }
            while value == nil { condition.wait() }
            return value!
        }
    }

    var isCurrent: Bool { condition.withLock { thread === Thread.current } }

    /// Synchronous transfer of a nonescaping body. The worker drops the only
    /// escaping reference before waking the caller, even if T is Optional.
    private final class Invocation<T>: @unchecked Sendable {
        var run: (() -> T)?
        var result: T?
        init(_ run: @escaping () -> T) { self.run = run }
        func call() {
            result = .some(run!())
            run = nil
        }
    }

    func performSync<T>(_ body: () -> T) -> T {
        if isCurrent { return body() }
        return withoutActuallyEscaping(body) { work in
            let job = Invocation(work)
            perform { job.call() }
            return job.result!
        }
    }

    func perform<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T {
        if condition.withLock({ thread === Thread.current }) { return body() }
        let reply = Reply<T>()
        submit { reply.run(body) }
        return reply.wait()
    }

    /// Drain accepted work, release any native backend on its own thread and
    /// permit subsequent requests to restart it. Never join from the worker.
    /// The synchronous free functions have an overall deadline in addition
    /// to X11/Wayland wire deadlines. Never borrow caller-owned pointers
    /// through this path because a timed-out request may still be draining.
    func direct<T: Sendable>(timeout: TimeInterval = 5, _ body: @escaping @Sendable () -> T) -> T? {
        if isCurrent { return .some(body()) }
        let reply = Reply<T>()
        let deadline = Date(timeIntervalSinceNow: timeout)
        submit {
            if Date() <= deadline { reply.run(body) }
        }
        return reply.wait(until: deadline)
    }

    func shutdown() {
        condition.lock()
        defer { condition.unlock() }
        guard let thread else { return }
        let generation = started
        stopAfterBatch = true
        condition.broadcast()
        if thread === Thread.current { return }
        let deadline = Date(timeIntervalSinceNow: 0.25)
        while stopped < generation && condition.wait(until: deadline) {}
    }

    private func work() {
        var session = open()
        var idle: Double?
        while true {
            if !session.alive() {
                session.close()
                session = open()
                idle = nil
            }
            let owns = session.pump()
            condition.lock()
            if !jobs.isEmpty {
                let pending = jobs
                jobs = []
                condition.unlock()
                for task in pending {
                    #if canImport(ObjectiveC)
                    autoreleasepool(invoking: task)
                    #else
                    task()
                    #endif
                }
                idle = nil
                continue
            }
            let now = ProcessInfo.processInfo.systemUptime
            if owns || hold { idle = nil }
            else if idle == nil { idle = now }
            var waitTime: Double? = owns ? 0.010 : nil
            var expired = false
            if let limit = timeout?.components, let idle {
                let remaining = Double(limit.seconds) + Double(limit.attoseconds) / 1e18 - (now - idle)
                expired = remaining <= 0
                waitTime = min(remaining, 3600)
            }
            if stopAfterBatch || expired {
                // Keep thread installed while the old endpoint closes so no
                // new thread can race it for exclusive native resources.
                condition.unlock()
                session.close()
                condition.lock()
                stopped = started
                stopAfterBatch = false
                thread = nil
                if !jobs.isEmpty {
                    let owner = Thread { [self] in work() }
                    owner.name = "Rune clipboard"
                    thread = owner
                    started &+= 1
                    owner.start()
                }
                condition.broadcast()
                condition.unlock()
                return
            }
            if let waitTime { _ = condition.wait(until: Date(timeIntervalSinceNow: waitTime)) }
            else { condition.wait() }
            condition.unlock()
        }
    }
}
#endif

private func directClipboard<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T? {
    #if os(Linux)
    // The focused Wayland data device and GTK require the UI loop to
    // dispatch incoming offers. Do not park that loop behind a worker.
    if !LinuxSelectionWorker.detached { return .some(body()) }
    return ClipboardWorker.shared.direct(body)
    #elseif os(macOS) || os(Windows)
    return ClipboardWorker.shared.direct(body)
    #else
    return .some(body())
    #endif
}

/// Direct transfer APIs for code outside a view or transaction.
@discardableResult
public func clipboardWriteFormats(_ offer: ClipboardOffer) -> Result<Void, CopyError> {
    guard !offer.isEmpty else {
        offer.fireLost()
        return .failure(.failed("clipboard offer is empty"))
    }
    if let result = directClipboard({ Clipboard.shared.writeFormats(offer) }) { return result }
    offer.fireLost()
    return .failure(.failed("clipboard write timed out"))
}

public func clipboardAvailableFormats() -> [String] {
    directClipboard { Clipboard.shared.availableFormats() } ?? []
}

public func clipboardReadFormat(_ mime: String) -> Data? {
    guard ClipboardOffer.isValidMIME(mime) else { return nil }
    return directClipboard { Clipboard.shared.readFormat(mime) } ?? nil
}

public func clipboardReadPrimary() -> String? {
    #if os(Linux)
    return directClipboard { Clipboard.shared.primaryText() } ?? nil
    #else
    return nil
    #endif
}

public func clipboardReadPrimaryFormat(_ mime: String) -> Data? {
    #if os(Linux)
    guard ClipboardOffer.isValidMIME(mime) else { return nil }
    return directClipboard { Clipboard.shared.readPrimaryFormat(mime) } ?? nil
    #else
    return nil
    #endif
}
