import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#elseif os(Windows)
import WinSDK
import ucrt
#endif

/// Bounded nonblocking URL channel matching `std::sync::mpsc::sync_channel::<PathBuf>` for
/// `PerfConfig.incidents(channel:)`.
public final class PerfIncidentChannel: @unchecked Sendable {
    public let capacity: Int
    private let lock = NSLock()
    private var buffer: [URL] = []
    #if !os(WASI)
    private let available = DispatchSemaphore(value: 0)
    #endif

    public init(capacity: Int = 16) {
        self.capacity = max(1, capacity)
    }

    @discardableResult
    public func trySend(_ url: URL) -> Bool {
        lock.lock()
        guard buffer.count < capacity else {
            lock.unlock()
            return false
        }
        buffer.append(url)
        lock.unlock()
        #if !os(WASI)
        available.signal()
        #endif
        return true
    }

    public func tryReceive() -> URL? {
        #if !os(WASI)
        guard available.wait(timeout: .now()) == .success else { return nil }
        #endif
        lock.lock()
        let out = buffer.isEmpty ? nil : buffer.removeFirst()
        lock.unlock()
        return out
    }

    public func receive(timeout: TimeInterval) -> URL? {
        #if os(WASI)
        return tryReceive()
        #else
        let deadline: DispatchTime = .now() + .nanoseconds(Int(max(0, timeout) * 1_000_000_000))
        guard available.wait(timeout: deadline) == .success else { return nil }
        lock.lock()
        let out = buffer.isEmpty ? nil : buffer.removeFirst()
        lock.unlock()
        return out
        #endif
    }
}

/// Configuration for `PerfFileRecorder` (`crates/rune-perf/src/lib.rs::Config`).
/// One process/launch per directory; separate directories should be used for dev and captures.
public struct PerfConfig: Sendable {
    public var directory: URL
    public var app: String
    public var build: String
    public var incidentHandler: (@Sendable (URL) -> Void)?
    /// Optional bounded channel matching `sync_channel` (`Config::incidents`).
    public var incidentChannel: PerfIncidentChannel?
    /// Bounded notification queue capacity when using `incidentHandler` (`nil` = unbounded / direct).
    public var incidentQueueCapacity: Int?
    /// Runs once per idle spell (at least `PerfFileRecorder.idleMinGapSeconds` after the previous
    /// tidy) on the recorder's thread after `PerfFileRecorder.idleSeconds` with no new samples or
    /// pending writes, then the thread waits with no timer (`Config::on_idle`).
    public var idleHandler: (@Sendable () -> Void)?
    internal var idleDelaySeconds: TimeInterval = PerfFileRecorder.idleSeconds
    internal var idleMinGapSeconds: TimeInterval = PerfFileRecorder.idleMinGapSeconds
    internal var quietFlushDelaySeconds: TimeInterval = PerfFileRecorder.quietFlushSeconds

    public init(
        directory: URL,
        app: String,
        build: String = "",
        incidentQueueCapacity: Int? = nil,
        incidentHandler: (@Sendable (URL) -> Void)? = nil,
        incidentChannel: PerfIncidentChannel? = nil,
        idleHandler: (@Sendable () -> Void)? = nil
    ) {
        self.directory = directory
        self.app = app
        self.build = build
        self.incidentQueueCapacity = incidentQueueCapacity
        self.incidentHandler = incidentHandler
        self.incidentChannel = incidentChannel
        self.idleHandler = idleHandler
    }

    public func build(_ build: String) -> PerfConfig {
        var copy = self
        copy.build = build
        return copy
    }

    /// Runs once per idle spell (at least `PerfFileRecorder.idleMinGapSeconds` after the previous
    /// tidy) on the recorder's thread after `PerfFileRecorder.idleSeconds` with no new samples or
    /// pending writes, then the thread waits with no timer (`Config::on_idle`).
    public func onIdle(_ idle: @escaping @Sendable () -> Void) -> PerfConfig {
        var copy = self
        copy.idleHandler = idle
        return copy
    }

    public func incidents(capacity: Int = 16, handler: @escaping @Sendable (URL) -> Void) -> PerfConfig {
        var copy = self
        copy.incidentQueueCapacity = max(1, capacity)
        copy.incidentHandler = handler
        return copy
    }

    public func incidents(channel: PerfIncidentChannel) -> PerfConfig {
        var copy = self
        copy.incidentChannel = channel
        return copy
    }
}

/// Two-state idle-tidy scheduler matching `crates/rune-perf/src/store.rs::IdleTidy`.
///
/// Never arms a timer before work has arrived or when no idle hook is set. When armed, runs at
/// most once per idle spell after `idleSeconds` with nothing pending, separated by at least
/// `minGapSeconds` from the previous tidy, then returns to `.parked` so the thread waits untimed.
internal struct PerfIdleTidy: Sendable, Equatable {
    enum State: Sendable, Equatable {
        case parked(last: TimeInterval?)
        case armed(last: TimeInterval?, due: TimeInterval)
    }

    let idleSeconds: TimeInterval
    let minGapSeconds: TimeInterval
    private(set) var state: State

    init(
        idleSeconds: TimeInterval = PerfFileRecorder.idleSeconds,
        minGapSeconds: TimeInterval = PerfFileRecorder.idleMinGapSeconds
    ) {
        self.idleSeconds = max(0, idleSeconds)
        self.minGapSeconds = max(0, minGapSeconds)
        self.state = .parked(last: nil)
    }

    func onWork(now: TimeInterval, hooked: Bool) -> PerfIdleTidy {
        var next = self
        let last: TimeInterval? = switch state {
        case .parked(let last), .armed(let last, _): last
        }
        guard hooked else {
            next.state = .parked(last: last)
            return next
        }
        let due = last.map { max($0 + minGapSeconds, now + idleSeconds) } ?? (now + idleSeconds)
        next.state = .armed(last: last, due: due)
        return next
    }

    func wait(now: TimeInterval) -> TimeInterval? {
        switch state {
        case .parked:
            return nil
        case .armed(_, let due):
            return max(0, due - now)
        }
    }

    mutating func takeDue(now: TimeInterval) -> Bool {
        if case .armed(_, let due) = state, now >= due {
            state = .parked(last: now)
            return true
        }
        return false
    }
}

public enum PerfRecorderError: Error, Sendable, Equatable, CustomStringConvertible {
    case identityTooLong
    case localFilesUnsupported
    case io(String)

    public var description: String {
        switch self {
        case .identityTooLong:
            return "app/build identity too long"
        case .localFilesUnsupported:
            return "local perf files are unsupported on web"
        case .io(let message):
            return message
        }
    }
}

/// Bounded local diagnostics writer (`crates/rune-perf/src/recorder.rs` & `store.rs`).
///
/// Owns one background writer thread: `record(_:)` is nonblocking with a 256-sample queue.
/// Calling `shutdown()` drains queued samples and joins the writer off the UI thread; `deinit`
/// cancels lock waits without blocking.
public final class PerfFileRecorder: @unchecked Sendable {
    public static let queueCapacity = 256
    public static let logBytesLimit: UInt64 = 4 << 20
    public static let incidentBytesLimit = 256 << 10
    public static let quietFlushSeconds: TimeInterval = 2.0
    public static let checkEverySeconds: TimeInterval = 2.0
    public static let memoryLogIntervalMs: UInt64 = 30_000
    public static let maxBufferedMemoryLines = 20
    /// Log lines held at most while a burst goes on: a full backlog is written then, so a burst
    /// that never goes quiet holds bounded memory and still reaches the log (`MAX_LINES`).
    public static let maxBufferedLogLines = 256
    public static let incidentSlots = 16
    /// How long the recorder waits with nothing to write before `PerfConfig.onIdle(_:)` runs (`IDLE`).
    public static let idleSeconds: TimeInterval = 10.0
    /// Minimum gap between two `PerfConfig.onIdle(_:)` runs on the recorder thread (`IDLE_MIN_GAP`).
    public static let idleMinGapSeconds: TimeInterval = 180.0

    #if os(WASI)
    private init() {}
    #else
    final class SharedHealth: @unchecked Sendable {
        private let condition = NSCondition()
        var dropped: UInt64 = 0
        var errors: UInt64 = 0
        var stop: Bool = false

        func incrementDropped() {
            condition.lock()
            dropped += 1
            condition.unlock()
        }

        func incrementErrors() -> UInt64 {
            condition.lock()
            errors += 1
            let v = errors
            condition.unlock()
            return v
        }

        func setStop() {
            condition.lock()
            stop = true
            condition.broadcast()
            condition.unlock()
        }

        /// Wakes any thread parked in `waitUntilStopped(timeout:)` (matching `Recorder::wake`).
        func wake() {
            condition.lock()
            condition.broadcast()
            condition.unlock()
        }

        /// Parks until `timeout` elapses or `setStop()` wakes the waiter. Returns `true` if stopped.
        func waitUntilStopped(timeout: TimeInterval) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            if stop { return true }
            let deadline = Date().addingTimeInterval(timeout)
            while !stop {
                if !condition.wait(until: deadline) {
                    break
                }
            }
            return stop
        }

        var isStopped: Bool {
            condition.lock()
            defer { condition.unlock() }
            return stop
        }

        var droppedCount: UInt64 {
            condition.lock()
            defer { condition.unlock() }
            return dropped
        }

        var errorCount: UInt64 {
            condition.lock()
            defer { condition.unlock() }
            return errors
        }
    }

    internal final class BoundedSampleQueue: @unchecked Sendable {
        private let condition = NSCondition()
        private var buffer: FrameSampleWindow
        private var closed = false
        private let capacity: Int
        private var timedWaits = 0
        private var untimedWaits = 0

        init(capacity: Int) {
            self.capacity = capacity
            self.buffer = FrameSampleWindow(capacity: capacity, preallocate: true)
        }

        var waitCounts: (timed: Int, untimed: Int) {
            condition.lock()
            defer { condition.unlock() }
            return (timedWaits, untimedWaits)
        }

        func trySend(_ sample: FrameSample) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            guard !closed, buffer.count < capacity else { return false }
            buffer.append(sample)
            condition.signal()
            return true
        }

        func close() {
            condition.lock()
            closed = true
            condition.broadcast()
            condition.unlock()
        }

        enum RecvResult {
            case sample(FrameSample)
            case timeout
            case disconnected
        }

        func receive(deadline: Date?) -> RecvResult {
            condition.lock()
            defer { condition.unlock() }
            while buffer.isEmpty {
                if closed {
                    return .disconnected
                }
                if let deadline {
                    timedWaits += 1
                    if !condition.wait(until: deadline) && buffer.isEmpty {
                        return closed ? .disconnected : .timeout
                    }
                } else {
                    untimedWaits += 1
                    condition.wait()
                }
            }
            return .sample(buffer.takeFront())
        }
    }

    private let startNanos: UInt64
    private let queue: BoundedSampleQueue
    private let health: SharedHealth
    private let doneSemaphore: DispatchSemaphore?
    private let stateLock = NSLock()
    private var shutDown = false

    internal init(
        startNanos: UInt64,
        queue: BoundedSampleQueue,
        health: SharedHealth,
        doneSemaphore: DispatchSemaphore?
    ) {
        self.startNanos = startNanos
        self.queue = queue
        self.health = health
        self.doneSemaphore = doneSemaphore
    }

    deinit {
        shutdown()
    }
    #endif

    /// Starts the bounded background writer for `config`.
    public static func start(config: PerfConfig) throws -> PerfFileRecorder {
        if config.app.utf8.count > 128 || config.build.utf8.count > 256 {
            throw PerfRecorderError.identityTooLong
        }
        #if os(WASI)
        throw PerfRecorderError.localFilesUnsupported
        #else
        let startNanos = DispatchTime.now().uptimeNanoseconds
        let queue = BoundedSampleQueue(capacity: queueCapacity)
        let health = SharedHealth()
        let doneSemaphore = DispatchSemaphore(value: 0)

        let thread = Thread {
            defer { doneSemaphore.signal() }
            // Foundation on Linux only sets the native name of a running
            // thread. Keep the worker identifiable inside idle callbacks.
            Thread.current.name = "rune-perf"
            Self.runStore(config: config, queue: queue, startNanos: startNanos, health: health)
        }
        thread.name = "rune-perf"
        thread.start()

        return PerfFileRecorder(
            startNanos: startNanos,
            queue: queue,
            health: health,
            doneSemaphore: doneSemaphore
        )
        #endif
    }

    #if os(WASI)
    @discardableResult
    public func record(_ frame: FrameSample) -> Bool { false }
    public var droppedSamples: UInt64 { 0 }
    public var writeErrors: UInt64 { 0 }
    internal var waitCounts: (timed: Int, untimed: Int) { (0, 0) }
    public func shutdown() {}
    #else
    /// Nonblocking bounded send (`recorder.rs::record`). Returns `false` when full or stopped.
    @discardableResult
    public func record(_ frame: FrameSample) -> Bool {
        let nowNanos = DispatchTime.now().uptimeNanoseconds
        let elapsedMs = nowNanos >= startNanos ? (nowNanos - startNanos) / 1_000_000 : 0
        var stamped = frame.sanitized()
        stamped.timestampMs = elapsedMs
        if queue.trySend(stamped) {
            return true
        }
        health.incrementDropped()
        return false
    }

    public var droppedSamples: UInt64 {
        health.droppedCount
    }

    public var writeErrors: UInt64 {
        health.errorCount
    }

    internal var waitCounts: (timed: Int, untimed: Int) {
        queue.waitCounts
    }

    /// Cancels lock waits, drains queued frames if active, and waits for the writer thread.
    public func shutdown() {
        stateLock.lock()
        let already = shutDown
        shutDown = true
        stateLock.unlock()
        guard !already else { return }

        health.setStop()
        queue.close()
        doneSemaphore?.wait()
    }

    // MARK: - Store Driver & Lock Acquisition

    private static func runStore(
        config: PerfConfig,
        queue: BoundedSampleQueue,
        startNanos: UInt64,
        health: SharedHealth
    ) {
        do {
            try FileManager.default.createDirectory(at: config.directory, withIntermediateDirectories: true)
            let lockURL = config.directory.appendingPathComponent(".perf.lock")
            let fd = try openFileLock(at: lockURL)
            defer { closeFileLock(fd) }

            while try !tryLock(fd) {
                if health.waitUntilStopped(timeout: 0.1) { return }
            }

            let writer = PerfStoreWriter(config: config, startNanos: startNanos, health: health)
            var lastChecked: Date?
            var tidy = PerfIdleTidy(
                idleSeconds: config.idleDelaySeconds,
                minGapSeconds: config.idleMinGapSeconds
            )
            while true {
                let got: BoundedSampleQueue.RecvResult
                if let flushDue = writer.flushDue {
                    got = queue.receive(deadline: flushDue)
                } else if let idle = config.idleHandler, let wait = tidy.wait(now: Self.monotonicSeconds()) {
                    // Nothing due to flush: when a hook is armed after samples, tidy once per idle
                    // spell (at least `idleMinGapSeconds` apart), then wait with no timer.
                    let result = queue.receive(deadline: Date().addingTimeInterval(wait))
                    if case .timeout = result {
                        if tidy.takeDue(now: Self.monotonicSeconds()) {
                            idle()
                        }
                        continue
                    }
                    got = result
                } else {
                    got = queue.receive(deadline: nil)
                }

                switch got {
                case .sample(let sample):
                    writer.accept(sample)
                    tidy = tidy.onWork(now: Self.monotonicSeconds(), hooked: config.idleHandler != nil)
                    let now = Date()
                    if lastChecked == nil || now.timeIntervalSince(lastChecked!) >= checkEverySeconds {
                        writer.check()
                        lastChecked = now
                    }
                case .timeout:
                    writer.flush()
                case .disconnected:
                    writer.check()
                    writer.flush()
                    if writer.wroteAnything {
                        writer.writeSnapshot()
                    }
                    return
                }
            }
        } catch {
            stopped(health, error)
        }
    }

    @inline(never)
    private static func stopped(_ health: SharedHealth, _ error: Error) {
        _ = health.incrementErrors()
        try? FileHandle.standardError.write(contentsOf: Data("rune-perf: recorder stopped: \(error)\n".utf8))
    }

    private static func monotonicSeconds() -> TimeInterval {
        TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }

    static func openFileLock(at url: URL) throws -> Int32 {
        #if os(Windows)
        var fd: Int32 = -1
        let error = url.path.withCString(encodedAs: UTF16.self) { path in
            _wsopen_s(&fd, path, _O_CREAT | _O_RDWR | _O_NOINHERIT, _SH_DENYNO, _S_IREAD | _S_IWRITE)
        }
        guard error == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(error)) }
        return fd
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        let fd = url.path.withCString { open($0, O_CREAT | O_RDWR, 0o644) }
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return fd
        #else
        throw PerfRecorderError.io("File locking is unavailable on this platform")
        #endif
    }

    static func closeFileLock(_ fd: Int32) {
        #if os(Windows)
        _ = _close(fd)
        #else
        _ = close(fd)
        #endif
    }

    /// Returns false while another writer owns the lock. Closing the descriptor releases ownership.
    static func tryLock(_ fd: Int32) throws -> Bool {
        #if os(Windows)
        let rawHandle = _get_osfhandle(fd)
        guard rawHandle != -1, let handle = HANDLE(bitPattern: rawHandle) else {
            throw PerfRecorderError.io("Invalid recorder lock handle")
        }
        var overlapped = OVERLAPPED()
        if LockFileEx(handle, DWORD(LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY), 0,
                      DWORD.max, DWORD.max, &overlapped) { return true }
        let error = GetLastError()
        if error == ERROR_LOCK_VIOLATION { return false }
        throw PerfRecorderError.io("LockFileEx failed with Windows error \(error)")
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let error = errno
            if error == EINTR { continue }
            if error == EWOULDBLOCK || error == EAGAIN { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
        return true
        #else
        throw PerfRecorderError.io("File locking is unavailable on this platform")
        #endif
    }
    #endif
}

#if !os(WASI)
/// Rotating append-only JSONL log writer (`crates/rune-perf/src/store.rs::Log`).
final class PerfRotatingLog {
    let directory: URL
    let fileName: String
    let limitBytes: UInt64
    private var handle: FileHandle?
    private var currentSize: UInt64 = 0

    init(directory: URL, fileName: String = "perf.log", limitBytes: UInt64 = PerfFileRecorder.logBytesLimit) {
        self.directory = directory
        self.fileName = fileName
        self.limitBytes = limitBytes
    }

    deinit {
        try? handle?.close()
    }

    func append(jsonObject: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])
        line.append(0x0A)
        if UInt64(line.count) > limitBytes {
            throw perfRecordOverLimit("performance record exceeds log limit")
        }

        if handle == nil {
            let logURL = directory.appendingPathComponent(fileName)
            if !FileManager.default.fileExists(atPath: logURL.path) {
                guard FileManager.default.createFile(atPath: logURL.path, contents: nil) else {
                    throw PerfRecorderError.io("could not create performance log at \(logURL.path)")
                }
            }
            let h = try FileHandle(forUpdating: logURL)
            let attrs = try FileManager.default.attributesOfItem(atPath: logURL.path)
            currentSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            try h.seekToEnd()
            handle = h
        }

        if currentSize > limitBytes - UInt64(line.count) {
            let logURL = directory.appendingPathComponent(fileName)
            let rotatedURL = directory.appendingPathComponent("\(fileName).1")
            try? handle?.close()
            handle = nil
            if FileManager.default.fileExists(atPath: rotatedURL.path) {
                try FileManager.default.removeItem(at: rotatedURL)
            }
            if FileManager.default.fileExists(atPath: logURL.path) {
                try FileManager.default.moveItem(at: logURL, to: rotatedURL)
            }
            guard FileManager.default.createFile(atPath: logURL.path, contents: nil) else {
                throw PerfRecorderError.io("could not create performance log at \(logURL.path)")
            }
            let h = try FileHandle(forUpdating: logURL)
            currentSize = 0
            handle = h
        }

        guard let h = handle else { return }
        do {
            try h.write(contentsOf: line)
            currentSize += UInt64(line.count)
        } catch {
            try? handle?.close()
            handle = nil
            throw error
        }
    }
}

/// Internal writer implementing `crates/rune-perf/src/store.rs::Writer`.
final class PerfStoreWriter {
    private let config: PerfConfig
    private let startNanos: UInt64
    private let health: PerfFileRecorder.SharedHealth
    private let launch: String
    private let startedAtMs: UInt64
    private let stats = PerfRecorder(capacity: 600, windowMs: 60_000)
    private let detector = IncidentDetector()
    private let log: PerfRotatingLog

    private var memoryAtMs: UInt64 = 0
    private(set) var incidentsCount: UInt64 = 0
    private(set) var hookDroppedCount: UInt64 = 0
    private var lines: [[String: Any]] = []
    private var pendingIncidents: [(name: String, payload: [String: Any])] = []
    private(set) var flushDue: Date?
    private(set) var wroteAnything = false

    internal var pendingLineCount: Int {
        lines.count
    }

    private final class HookGate: @unchecked Sendable {
        let lock = NSLock()
        var inFlightCount = 0

        func tryEnter(capacity: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard inFlightCount < capacity else { return false }
            inFlightCount += 1
            return true
        }

        func leave() {
            lock.lock()
            inFlightCount = max(0, inFlightCount - 1)
            lock.unlock()
        }
    }

    private let hookGate = HookGate()
    private let hookQueue = DispatchQueue(label: "rune.perf.incident-hook", qos: .utility)

    init(
        config: PerfConfig,
        startNanos: UInt64,
        health: PerfFileRecorder.SharedHealth
    ) {
        self.config = config
        self.startNanos = startNanos
        self.health = health
        let elapsedMs = Self.elapsedMs(since: startNanos)
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000.0)
        self.startedAtMs = nowMs >= elapsedMs ? nowMs - elapsedMs : nowMs
        self.launch = "\(ProcessInfo.processInfo.processIdentifier)-\(self.startedAtMs)"
        self.log = PerfRotatingLog(directory: config.directory)
    }

    func accept(_ sample: FrameSample) {
        if stats.accept(sample) {
            lines.append([
                "kind": "frame",
                "launch": launch,
                "frame": Self.sampleDictionary(sample),
            ])
            flushDue = Date().addingTimeInterval(config.quietFlushDelaySeconds)
            if lines.count >= PerfFileRecorder.maxBufferedLogLines {
                flush()
            }
        }
        if let incident = detector.detectRecentFrame(
            sample: sample,
            recent: stats.frameWindow,
            windowId: sample.window,
            sourceId: sample.source
        ) {
            recordIncident(nowMs: sample.timestampMs, incident: incident, frameSample: sample)
        }
    }

    func check() {
        let now = Self.elapsedMs(since: startNanos)
        stats.prune(nowMs: now)
        let usage = ProcessSampler.sampleUsage()
        for incident in detector.detectProcess(nowMs: now, usage: usage) {
            recordIncident(nowMs: now, incident: incident, frameSample: nil)
        }
        if now >= memoryAtMs {
            let memCount = lines.filter { ($0["kind"] as? String) == "memory" }.count
            if memCount >= PerfFileRecorder.maxBufferedMemoryLines,
               let firstMem = lines.firstIndex(where: { ($0["kind"] as? String) == "memory" }) {
                lines.remove(at: firstMem)
            }
            lines.append([
                "kind": "memory",
                "at_ms": now,
                "launch": launch,
                "memory": Self.usageDictionary(usage),
            ])
            memoryAtMs = now + PerfFileRecorder.memoryLogIntervalMs
        }
    }

    func flush() {
        flushDue = nil
        let hasFindings = lines.contains { ($0["kind"] as? String) != "memory" } || !pendingIncidents.isEmpty
        guard hasFindings else { return }

        wroteAnything = true
        let batchLines = lines
        lines.removeAll()
        for line in batchLines {
            do {
                try log.append(jsonObject: line)
            } catch {
                _ = health.incrementErrors()
            }
        }

        let batchIncidents = pendingIncidents
        pendingIncidents.removeAll()
        for item in batchIncidents {
            do {
                try Self.writeAtomicJSON(
                    directory: config.directory,
                    name: item.name,
                    object: item.payload,
                    limit: PerfFileRecorder.incidentBytesLimit
                )
                notifyHook(url: config.directory.appendingPathComponent(item.name))
            } catch {
                _ = health.incrementErrors()
            }
        }

        if !batchIncidents.isEmpty {
            writeSnapshot()
        }
    }

    func writeSnapshot() {
        let now = Self.elapsedMs(since: startNanos)
        let usage = ProcessSampler.sampleUsage()
        let frames = statsDictionary()
        let uiAllocPresent = !(frames["ui_allocated_bytes"] is NSNull)
        let inputToFramePresent = !(frames["input_to_frame_ms"] is NSNull)
        let gpuPresent = !(frames["gpu_ms"] is NSNull)

        let payload: [String: Any] = [
            "schema": 1,
            "recorder_version": "0.1.0",
            "app": config.app,
            "version": config.build,
            "launch": launch,
            "pid": ProcessInfo.processInfo.processIdentifier,
            "started_at_ms": startedAtMs,
            "updated_at_ms": UInt64(Date().timeIntervalSince1970 * 1000.0),
            "uptime_ms": now,
            "scope": "work_ms = update + compositor wall time; input_to_frame_ms ends at encoding, not presentation; allocation requests are not retained heap",
            "slow_ms": IncidentDetector.defaultSlowFrameMs,
            "large_bytes": 8 << 20,
            "memory": Self.usageDictionary(usage),
            "capabilities": [
                "process_memory": usage.residentBytes > 0,
                "file_descriptors": usage.openFDs != nil,
                "ui_allocations": uiAllocPresent,
                "input_to_frame": inputToFramePresent,
                "gpu_timestamps": gpuPresent,
                "presentation": false,
            ],
            "dropped_samples": health.droppedCount,
            "write_errors": health.errorCount,
            "incidents": incidentsCount,
            "incidents_suppressed": detector.suppressedCount,
            "incident_notifications_dropped": hookDroppedCount,
            "frames": frames,
        ]
        do {
            try Self.writeAtomicJSON(
                directory: config.directory,
                name: "perf.json",
                object: payload,
                limit: PerfFileRecorder.incidentBytesLimit
            )
        } catch {
            _ = health.incrementErrors()
        }
    }

    private func recordIncident(nowMs: UInt64, incident: Incident, frameSample: FrameSample?) {
        guard detector.admit(nowMs: nowMs, incident: incident) else { return }
        let slot = Int(incidentsCount % UInt64(PerfFileRecorder.incidentSlots))
        let name = String(format: "perf-incident-%02d.json", slot)
        incidentsCount += 1

        let before = pendingIncidents.count
        pendingIncidents.removeAll { $0.name == name }
        if pendingIncidents.count < before, (config.incidentHandler != nil || config.incidentChannel != nil) {
            hookDroppedCount += 1
        }

        let evidenceJSON = Self.structuredEvidence(for: incident, frameSample: frameSample)

        let payload: [String: Any] = [
            "schema": 1,
            "app": config.app,
            "build": config.build,
            "launch": launch,
            "pid": ProcessInfo.processInfo.processIdentifier,
            "created_at_ms": UInt64(Date().timeIntervalSince1970 * 1000.0),
            "rule": incident.kind.rawValue,
            "window": incident.window,
            "source": incident.source as Any? ?? NSNull(),
            "evidence": evidenceJSON,
            "history": stats.recentFrames.map(Self.sampleDictionary),
            "dropped_samples": health.droppedCount,
        ]
        pendingIncidents.append((name: name, payload: payload))
        flushDue = Date().addingTimeInterval(config.quietFlushDelaySeconds)
    }

    internal static func structuredEvidence(for incident: Incident, frameSample: FrameSample?) -> [String: Any] {
        switch incident.kind {
        case .longFrames, .stall:
            let frameObj: Any = frameSample.map(Self.sampleDictionary) ?? incident.evidence
            return [
                "frame": frameObj,
                "confidence": incident.evidence["confidence"] ?? "measured work; cause unknown",
                "next_measurement": incident.evidence["next_measurement"] ?? "capture update/compositor phases for this window and source",
            ]
        case .memoryGrowth, .fdGrowth:
            let floors: [UInt64] = (incident.evidence["minute_floors"] ?? "")
                .split(separator: ",")
                .compactMap { UInt64($0) }
            let growth = UInt64(incident.evidence["growth_bytes"] ?? incident.evidence["growth_fds"] ?? "") ?? 0
            return [
                "minute_floors": floors,
                "growth": growth,
                "confidence": incident.evidence["confidence"] ?? "suspected growth, not a proven leak",
                "next_measurement": incident.evidence["next_measurement"] ?? "repeat view open/close cycles; check whether footprint and descriptors plateau",
            ]
        }
    }

    private func notifyHook(url: URL) {
        if let channel = config.incidentChannel {
            if !channel.trySend(url) {
                hookDroppedCount += 1
            }
        }
        guard let handler = config.incidentHandler else { return }
        if let cap = config.incidentQueueCapacity {
            guard hookGate.tryEnter(capacity: cap) else {
                hookDroppedCount += 1
                return
            }
            let gate = hookGate
            hookQueue.async {
                defer { gate.leave() }
                handler(url)
            }
            return
        }
        handler(url)
    }

    private func statsDictionary() -> [String: Any] {
        func statJSON(_ s: PercentileStats?) -> Any {
            guard let s else { return NSNull() }
            return ["p50": s.p50, "p95": s.p95, "max": s.max, "count": s.count]
        }
        let recent = stats.frameWindow
        let metrics = recent.metrics()
        return [
            "total": stats.totalFrames,
            "anomalies": stats.anomalyCount,
            "log_suppressed": stats.logSuppressedCount,
            "lifetime_max_work_ms": stats.lifetimeMaxWorkMs as Any? ?? NSNull(),
            "lifetime_max_ui_allocated_bytes": stats.lifetimeMaxAllocatedBytes as Any? ?? NSNull(),
            "recent_count": recent.count,
            "timed_count": metrics.work?.count ?? 0,
            "window_ms": stats.windowMs,
            "capacity": stats.capacity,
            "work_ms": statJSON(metrics.work),
            "ui_allocated_bytes": statJSON(metrics.allocations),
            "input_to_frame_ms": statJSON(metrics.inputLatency),
            "gpu_ms": statJSON(metrics.gpu),
            "latest": recent.last.map(Self.sampleDictionary) as Any? ?? NSNull(),
            "recent_anomalies": recent.latestAnomalies.map(Self.sampleDictionary),
        ]
    }

    static func writeAtomicJSON(directory: URL, name: String, object: [String: Any], limit: Int) throws {
        let destination = directory.appendingPathComponent(name)
        let temporary = directory.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
        try Data().write(to: temporary, options: .withoutOverwriting)
        do {
            let file = try FileHandle(forWritingTo: temporary)
            do {
                var writer = BoundedJSONWriter(handle: file, limit: limit)
                try writer.write(object)
                try file.close()
            } catch {
                try? file.close()
                throw error
            }
            #if os(Windows)
            let moved = temporary.path.withCString(encodedAs: UTF16.self) { from in
                destination.path.withCString(encodedAs: UTF16.self) { to in
                    MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING))
                }
            }
            guard moved else { throw PerfRecorderError.io("MoveFileExW failed with Windows error \(GetLastError())") }
            #else
            guard rename(temporary.path, destination.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            #endif
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private static func sampleDictionary(_ s: FrameSample) -> [String: Any] {
        [
            "at_ms": s.timestampMs,
            "window": s.window,
            "seq": s.seq,
            "outcome": s.outcome.rawValue,
            "update_ms": s.updateMs as Any? ?? NSNull(),
            "render_ms": s.renderMs as Any? ?? NSNull(),
            "work_ms": s.workMs as Any? ?? NSNull(),
            "input_to_frame_ms": s.inputToFrameMs as Any? ?? NSNull(),
            "gpu_ms": s.gpuMs as Any? ?? NSNull(),
            "ui_allocated_bytes": s.allocatedBytes as Any? ?? NSNull(),
            "source": s.source as Any? ?? NSNull(),
        ]
    }

    private static func usageDictionary(_ u: ProcessUsage) -> [String: Any] {
        [
            "resident_bytes": u.residentBytes,
            "footprint_bytes": u.footprintBytes as Any? ?? NSNull(),
            "peak_footprint_bytes": u.footprintPeakBytes as Any? ?? NSNull(),
            "open_fds": u.openFDs as Any? ?? NSNull(),
        ]
    }

    private static func elapsedMs(since startNanos: UInt64) -> UInt64 {
        let now = DispatchTime.now().uptimeNanoseconds
        return now >= startNanos ? (now - startNanos) / 1_000_000 : 0
    }
}
#endif
