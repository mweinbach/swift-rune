import CRuneVoice
import Foundation
#if canImport(Dispatch) && !os(WASI)
import Dispatch
#endif

public struct WindowStreamConfig: Sendable {
    public var ringFrames: Int
    public var chunkFrames: Int
    public var prefetchBehindFrames: Int
    public var waker: Waker?

    public init(ringFrames: Int = 24_000, chunkFrames: Int = 2_048,
                prefetchBehindFrames: Int = 4_096, waker: Waker? = nil) {
        self.ringFrames = ringFrames
        self.chunkFrames = chunkFrames
        self.prefetchBehindFrames = prefetchBehindFrames
        self.waker = waker
    }
}

/// A seekable PCM source backed by one bounded cache. Audio callbacks only read ready samples.
/// A worker fills the cache starting at the cursor, prioritizing the direction of travel.
public final class PcmWindowStreamer: PcmWindowSource {
    private let core: WindowCore
    public var sampleRate: UInt32 { core.format.sampleRate }
    public var channels: UInt16 { core.format.channels }
    public var totalFrames: UInt64 { core.format.total }
    public var capacityFrames: Int { core.format.capacity }
    public var capacityBytes: Int { capacityFrames * Int(channels) * MemoryLayout<Float>.size }
    public var bufferedRange: Range<UInt64> { core.ready.withLock { core.buffered } }
    public var lastError: ScrubError? {
        core.ready.withLock {
            core.syncCursor()
            return core.error
        }
    }
    public var windowsLoaded: UInt64 { core.ready.withLock { core.loaded } }

    public init(source: any PcmWindowSource, config: WindowStreamConfig = .init()) throws {
        let core = try WindowCore(source: source, config: config)
        self.core = core
        #if os(WASI)
        _ = try? core.pump()
        #else
        let thread = Thread { core.run() }
        thread.name = "rune-pcm-window"
        thread.start()
        #endif
    }

    deinit { core.stop() }

    public func setWaker(_ waker: Waker?) {
        let old = core.ready.withLock { () -> Waker? in
            let old = core.waker
            core.waker = waker
            return old
        }
        withExtendedLifetime(old) {}
    }

    /// Publish without waiting for the worker, ring or decoder lock. The
    /// worker observes the newest generation even if several seeks coalesce.
    public func setCursor(_ frame: UInt64, reverse: Bool = false) {
        core.publish(min(totalFrames, frame), reverse: reverse)
    }

    public func readWindow(startFrame: UInt64, into buffer: UnsafeMutableBufferPointer<Float>) throws -> Int {
        guard buffer.count.isMultiple(of: Int(channels)) else {
            throw ScrubError.misaligned(buffer.count, channels: channels)
        }
        return readRange(startFrame: startFrame, into: buffer)
    }

    @discardableResult
    public func readRange(startFrame: UInt64, into out: inout [Float]) -> Int {
        out.withUnsafeMutableBufferPointer { readRange(startFrame: startFrame, into: $0) }
    }

    @discardableResult
    public func readRange(startFrame: UInt64, into out: UnsafeMutableBufferPointer<Float>) -> Int {
        guard core.samples.try() else {
            out.update(repeating: 0)
            return 0
        }
        defer { core.samples.unlock() }
        return core.ring.copyRange(startFrame: startFrame, into: out)
    }

    public func readFrame(_ frame: UInt64, into out: inout [Float]) -> Bool {
        guard core.samples.try() else {
            for i in 0..<min(Int(channels), out.count) { out[i] = 0 }
            return false
        }
        defer { core.samples.unlock() }
        return core.ring.readFrame(frame, into: &out)
    }

    public func readInterpolated(_ position: Double, into out: inout [Float]) -> Bool {
        guard core.samples.try() else {
            for i in 0..<min(Int(channels), out.count) { out[i] = 0 }
            return false
        }
        defer { core.samples.unlock() }
        return core.ring.readInterpolated(position, into: &out)
    }

    #if DEBUG
    func withWorkerLockedForTesting(_ operation: () -> Void) { core.ready.withLock(operation) }
    func withSamplesLockedForTesting(_ operation: () -> Void) { core.samples.withLock(operation) }
    #endif

    /// Decode a complete window on the calling thread for deterministic export or tests.
    @discardableResult
    public func fillSync(_ targetFrame: UInt64, reverse: Bool = false) throws -> Range<UInt64> {
        setCursor(targetFrame, reverse: reverse)
        for _ in 0..<(capacityFrames / core.format.chunk + 4) {
            if try !pumpOnce() { break }
        }
        return bufferedRange
    }

    @discardableResult
    public func pumpOnce() throws -> Bool { try core.pump() }

    public func waitUntilBuffered(_ range: Range<UInt64>, timeout: Duration) -> Bool {
        waitUntilBuffered(range, timeout: timeout / .seconds(1))
    }

    public func waitUntilBuffered(_ range: Range<UInt64>, timeout: TimeInterval) -> Bool {
        let end = min(range.upperBound, totalFrames)
        guard range.lowerBound < end else { return true }
        guard end - range.lowerBound <= UInt64(capacityFrames) else { return false }
        #if os(WASI)
        guard let current = try? fillSync(range.lowerBound) else { return false }
        return current.lowerBound <= range.lowerBound && current.upperBound >= end
        #else
        // Keep the timeout monotonic and the absolute wall-clock waits in
        // range even if a caller supplies the largest media duration.
        let started = ContinuousClock.now
        let limit = timeout.isFinite ? max(0, timeout) : 0
        core.ready.lock()
        defer { core.ready.unlock() }
        while true {
            core.syncCursor()
            if core.buffered.lowerBound <= range.lowerBound && core.buffered.upperBound >= end { return true }
            guard !core.stopped, core.error == nil else { return false }
            let elapsed = started.duration(to: .now) / .seconds(1)
            guard elapsed < limit else { return false }
            _ = core.ready.wait(until: Date(timeIntervalSinceNow: min(limit - elapsed, 60)))
        }
        #endif
    }
}

private struct WindowFormat {
    let sampleRate: UInt32
    let channels: UInt16
    let total: UInt64
    let capacity: Int
    let chunk: Int
    let lookBack: UInt64

    func desired(at position: UInt64, reverse: Bool) -> Range<UInt64> {
        guard total > 0 else { return 0..<0 }
        let count = min(total, UInt64(capacity))
        let behind = min(count - 1, lookBack)
        let start: UInt64
        if reverse {
            let end = position + min(behind, total - position)
            start = end - min(end, count)
        } else {
            start = min(position - min(position, behind), total - count)
        }
        return start..<(start + count)
    }
}

private struct WindowRead {
    enum Action { case reset, append, prepend }
    let action: Action
    let start: UInt64
    let count: Int
    let generation: UInt64
}

/// The worker owns the decoder. The condition protects generation checks and contiguous commits.
/// Taking the sample lock never stalls a cursor update, and reads use try-lock throughout.
private final class WindowCore: @unchecked Sendable {
    private let source: any PcmWindowSource
    let format: WindowFormat
    let ready = NSCondition()
    private let cursor: OpaquePointer
    #if canImport(Dispatch) && !os(WASI)
    private let work = DispatchSemaphore(value: 0)
    #endif
    var target: UInt64 = 0
    var reverse = false
    var generation: UInt64 = 1
    var loaded: UInt64 = 0
    var error: ScrubError?
    var waker: Waker?
    var stopped = false
    var buffered: Range<UInt64> = 0..<0
    let samples = NSLock()
    var ring: StreamingPcmRing
    private let decoder = NSLock()
    private var scratch: [Float]

    init(source: any PcmWindowSource, config: WindowStreamConfig) throws {
        guard config.chunkFrames > 0, config.prefetchBehindFrames >= 0 else {
            throw ScrubError.invalidConfig("Invalid chunk length or prefetch distance")
        }
        self.source = source
        ring = try StreamingPcmRing(sampleRate: source.sampleRate, channels: source.channels,
                                    capacityFrames: config.ringFrames)
        let chunk = min(config.chunkFrames, config.ringFrames)
        format = WindowFormat(sampleRate: ring.sampleRate, channels: ring.channels,
                              total: source.totalFrames, capacity: ring.capacityFrames, chunk: chunk,
                              lookBack: UInt64(min(config.prefetchBehindFrames, config.ringFrames - chunk)))
        scratch = Array(repeating: 0, count: Int(ring.channels) * chunk)
        waker = config.waker
        guard let cursor = rune_window_cursor_new() else {
            throw ScrubError.invalidConfig("Unable to allocate a PCM cursor")
        }
        self.cursor = cursor
    }

    deinit { rune_window_cursor_dispose(cursor) }

    func publish(_ frame: UInt64, reverse: Bool) {
        guard rune_window_cursor_publish(cursor, frame, reverse ? 1 : 0) != 0 else { return }
        #if os(WASI)
        defer { rune_window_cursor_acknowledge(cursor) }
        _ = try? pump()
        #elseif canImport(Dispatch)
        work.signal()
        #endif
    }

    /// Called only while holding the worker condition lock.
    func syncCursor() {
        let revision = rune_window_cursor_generation(cursor)
        let packed = rune_window_cursor_position(cursor)
        let frame = packed & UInt64(Int64.max)
        let backwards = packed >> 63 != 0
        guard revision != generation || frame != target || backwards != reverse else { return }
        generation = revision
        target = frame
        reverse = backwards
        error = nil
    }

    func stop() {
        ready.withLock {
            stopped = true
            ready.broadcast()
        }
        #if canImport(Dispatch) && !os(WASI)
        work.signal()
        #endif
    }

    /// Called with ready locked. Centering the initial chunk on the cursor brings the audible
    /// side online first. Only missing edges of a partially overlapping window get reloaded.
    private func plan() -> WindowRead? {
        guard !stopped, format.total > 0 else { return nil }
        let desired = format.desired(at: target, reverse: reverse)
        let chunk = UInt64(format.chunk)
        if buffered.isEmpty || !buffered.overlaps(desired) {
            var start: UInt64
            if reverse {
                let end = min(desired.upperBound, max(desired.lowerBound, target))
                start = max(desired.lowerBound, end - min(end, chunk))
            } else {
                start = min(desired.upperBound - 1, max(desired.lowerBound, target))
            }
            return WindowRead(action: .reset, start: start,
                              count: Int(min(chunk, desired.upperBound - start)), generation: generation)
        }
        let needFront = buffered.lowerBound > desired.lowerBound
        let needBack = buffered.upperBound < desired.upperBound
        if needFront && (reverse || !needBack) {
            let count = min(chunk, buffered.lowerBound - desired.lowerBound)
            return WindowRead(action: .prepend, start: buffered.lowerBound - count,
                              count: Int(count), generation: generation)
        }
        if needBack {
            return WindowRead(action: .append, start: buffered.upperBound,
                              count: Int(min(chunk, desired.upperBound - buffered.upperBound)), generation: generation)
        }
        return nil
    }

    func run() {
        while true {
            ready.lock()
            syncCursor()
            if stopped {
                ready.unlock()
                return
            }
            if error == nil, plan() != nil {
                ready.unlock()
                _ = try? pump()
                continue
            }
            #if canImport(Dispatch) && !os(WASI)
            ready.unlock()
            // A permit survives the gap between unlocking and waiting.
            work.wait()
            #else
            _ = ready.wait(until: Date(timeIntervalSinceNow: 0.005))
            ready.unlock()
            #endif
            rune_window_cursor_acknowledge(cursor)
        }
    }

    func pump() throws -> Bool {
        var notify: Waker?
        defer { notify?.wake() }
        return try decoder.withLock {
            guard let read = ready.withLock({
                syncCursor()
                return plan()
            }) else { return false }
            let ch = Int(format.channels)
            do {
                // A source may return fewer than the requested frames, even before EOF. In
                // particular, a partial prepend would create a gap if committed immediately.
                try scratch.withUnsafeMutableBufferPointer { buffer in
                    var frames = 0
                    while frames < read.count {
                        let dst = UnsafeMutableBufferPointer(rebasing: buffer[(frames * ch)..<(read.count * ch)])
                        let n = try source.readWindow(startFrame: read.start + UInt64(frames), into: dst)
                        guard n > 0, n <= read.count - frames else {
                            throw ScrubError.source("Invalid PCM read at frame \(read.start + UInt64(frames))")
                        }
                        frames += n
                    }
                }
            } catch {
                let failure = error as? ScrubError ?? .source(String(describing: error))
                let active = ready.withLock {
                    syncCursor()
                    guard generation == read.generation, !stopped else { return false }
                    self.error = failure
                    notify = waker
                    ready.broadcast()
                    return true
                }
                if active { throw failure }
                return false
            }

            return try samples.withLock {
                try ready.withLock {
                    syncCursor()
                    guard generation == read.generation, !stopped else { return false }
                    if read.action == .reset { ring.clear(at: read.start) }
                    _ = try scratch.withUnsafeBufferPointer {
                        try ring.push(.init(rebasing: $0.prefix(read.count * ch)), prepend: read.action == .prepend)
                    }
                    buffered = ring.bufferedRange
                    loaded &+= 1
                    error = nil
                    notify = waker
                    ready.broadcast()
                    return true
                }
            }
        }
    }
}

extension ShuttleTransport {
    @discardableResult
    public func renderFromStreamer(_ streamer: PcmWindowStreamer, into dst: inout [Float]) throws -> Int {
        try dst.withUnsafeMutableBufferPointer { try renderFromStreamer(streamer, into: $0) }
    }

    @discardableResult
    public func renderFromStreamer(
        _ streamer: PcmWindowStreamer, into dst: UnsafeMutableBufferPointer<Float>
    ) throws -> Int {
        let backwards = if case .frameBlip(_, _, _, _, let direction) = state { direction < 0 } else { rate.isReverse }
        let position = positionFrames
        let frame = position >= Double(UInt64.max) ? UInt64.max : UInt64(max(0, position))
        streamer.setCursor(frame, reverse: backwards)
        return try render(streamer, into: dst)
    }
}
